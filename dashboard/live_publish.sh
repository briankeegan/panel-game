#!/usr/bin/env bash
# Called while a bot run is still going: puts the games it has finished so far on the stats page, with their replays (only the games
# finished since the last call are made; the final "Update the Gambit stats page" step makes them all again). Never fails the run.
set -u
cd "$GITHUB_WORKSPACE" || { echo "no workspace"; exit 0; }
log=bot-prod-smoke.log
echo "publishing the games so far ($(grep -c "match over —" "$log" 2>/dev/null || echo 0) finished)"
[ -s "$log" ] || { echo "no log yet"; exit 0; }
grep -q "match over —" "$log" || { echo "no finished game yet"; exit 0; }
. dashboard/site_git.sh
# ONE PUBLISH AT A TIME. Two calls share live-work/: on Nov 25 the after-game publish was still running when the bot left, the
# workflow killed that script (but not its python, which went on deleting its files in live-work/) and the last publish wiped and
# reused the same folder -- update_data.py died on a missing r####_in.json and the game that ended the run never reached the page.
# The lock is held on fd 9, which update_data.py and git inherit, so it stays held until everything the earlier call started has
# exited, even when the script itself was killed; the next call waits for it, then makes all the games again.
exec 9>"$RUNNER_TEMP/live-publish.lock"
flock -w 600 9 || echo "waited 10 min for the previous publish: going ahead anyway"
d="$RUNNER_TEMP/live-stats"; w="$RUNNER_TEMP/live-work"
rm -rf "$d" "$w"; mkdir -p "$d" "$w"
cp "$log" "$d/"
for f in gambit-*.log; do [ -e "$f" ] && cp "$f" "$d/"; done      # the decision log and the commit it was built from, for each replay's decisions
eng=${BOT_DIR:-}; [ -f "$eng/replayFrames.lua" ] || [ -d "$eng/common" ] || eng=""      # the engine the bot plays on: replays are made here too
sha=$(cat gambit-commit.txt 2>/dev/null || true)
info=$(gh api "repos/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID" --jq '[.display_title, .run_started_at] | @tsv' 2>/dev/null || true)
title=${info%%$'\t'*}; started=${info#*$'\t'}
[ -n "$title" ] && [ -n "$started" ] || { echo "could not read the run's title"; exit 0; }
now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
# the set: the chaos bot's games go to data/chaos/ (the page's #set=chaos), every other bot's to data/ (Ranmaru's)
sub=""; [ "${BOT_HOST:-}:${BOT_PORT:-}" != "${CHAOS_SERVER:-none}" ] || sub=/chaos
[ "${CUSTOM:-}" != 1 ] || sub=/custom      # the custom bot's games: data/custom/ (its own page, /custom/), never in the main stats
for attempt in 1 2 3; do
  site_open "$w/site" || { echo "no gh-pages branch"; exit 0; }
  mkdir -p "$w/site/data$sub"
  python3 dashboard/update_data.py --run-id "$GITHUB_RUN_ID" --dir "$d" --data "$w/site/data$sub" --title "$title" --started "$started" --partial --sha "$sha" --now "$now" ${eng:+--engine "$eng"} || { echo "update_data.py failed"; exit 0; }
  # (the page itself is NOT rebuilt here: this checkout is the one the bot started on, and may be older than the page on the site; the update step rebuilds it)
  site_push "$w/site" "Gambit stats: games so far from the run in progress" && { echo "published (attempt $attempt)"; exit 0; }
  echo "push failed (attempt $attempt)"
  sleep $((attempt * 7))
done
echo "could not publish after 3 attempts"; exit 0
