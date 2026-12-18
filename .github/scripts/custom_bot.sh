# THE CUSTOM BOT'S RUN (mode custom-live; docs/CUSTOM_BOT_PLAN.md). Sourced by bot-prod-smoke-test.yml's lobby step.
#   custom_start         set up PA_CUSTOM_DIR, start the link to the queue (bot/custom_link.sh) and the successor timer
#   custom_next WHY      start the next custom-live run (a fresh runner; it waits staged and takes over between sets)
# Every custom run keeps the next one coming: on a runner that is not a Xeon 6975P-C (it starts the next and stops), and before its
# own hours run out (the next one waits logged out; the queue hands over between sets, so no set is cut). Nothing else starts one.
# Needs: GH_TOKEN, GITHUB_REPOSITORY, GITHUB_REF_NAME, GITHUB_RUN_ID, RUNNER_TEMP, HOURS, CUSTOM_CF_TOKEN (the queue's key is derived
# from it, the same way the custom-worker deploy derives it).

custom_next() {
  echo "custom: starting the next custom run ($1)"
  gh workflow run bot-prod-smoke-test.yml --repo "$GITHUB_REPOSITORY" --ref "${GITHUB_REF_NAME:-bramp/multi-player}" \
    -f mode=custom-live -f server=panelattack.com:49569 -f bot=gambit -f name=CPU_BRAMP_CUSTOM -f hours="${HOURS:-5}" \
    || echo "::warning::custom: the next custom run could not be started"
}

custom_start() {
  export PA_CUSTOM_DIR="$RUNNER_TEMP/custom"; mkdir -p "$PA_CUSTOM_DIR"
  export QUEUE_KEY; QUEUE_KEY=$(printf 'custom-queue:%s' "${CUSTOM_CF_TOKEN:?the custom bot needs CLOUDFLARE_API_TOKEN}" | sha256sum | cut -c1-48)
  export QUEUE_URL; QUEUE_URL=$(gh api "repos/$GITHUB_REPOSITORY/contents/status/custom-queue-url.txt?ref=bot-status" --jq .content 2>/dev/null | base64 -d 2>/dev/null | head -n 1 | tr -d '[:space:]')
  [ -n "$QUEUE_URL" ] || QUEUE_URL=https://bramp-custom-queue.bramp-games.workers.dev
  export INST="$GITHUB_RUN_ID"
  # (the level the bot sits at between sets; each set plays the player's own)
  export PA_LEVEL="${PA_LEVEL:-10}"
  echo "custom: queue $QUEUE_URL, run $INST"
  # (run from the bot's directory: bot/ there is the bot branch's, dropped on the upstream checkout)
  nohup bash bot/custom_link.sh > "$RUNNER_TEMP/custom-link.log" 2>&1 &
  # the successor: 30 minutes before this run's hours are up (it takes a while to find a 6975P-C and build)
  ( sleep $(( ${HOURS:-5} * 3600 - 1800 )) && custom_next "this run's hours are nearly up" ) > /dev/null 2>&1 &
}
