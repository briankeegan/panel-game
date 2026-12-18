#!/usr/bin/env bash
# WHAT THE BOT IS DOING NOW, for the stats page's line under the green dot (usage: live_now.sh BOT_STEP_PID).
# Runs beside a lobby bot and writes status/live-<set>.json on the bot-status branch:
#   {"state":"playing"|"lobby","opp":"Serra"|null,"since":<epoch>,"at":<epoch>,"others":{"players":[["Mako","lobby"]],"rooms":[{"names":["Serra","Kai"],"wins":[2,1],"state":"playing"}]}}
# - written when the state or the opponent changes (a game starts or ends), and every REFRESH seconds so the page can tell a bot that
#   is gone (an "at" older than ~10 minutes) from one that is waiting;
# - the opponent's name only where the stats page already shows that player by name (a row of the published games.json with that
#   name and pv 1, privacy.py's word): anyone else is null, and the page says "a player";
# - nothing once this bot has been asked to leave (a handover or a restart): the new bot writes the file then, not two at once.
# - "others": everyone else on the server and their state, from the bot's newest "lobby now:" line (bot/BotClient.lua noteLobby); a
#   change of that alone is written at most once a LOBBY_EVERY seconds (the server's lobby churns), a game starting or ending at once.
# The page reads the file through GitHub's API: an unchanged file is a 304, which costs no rate limit.
parent=${1:?usage: live_now.sh PID}
log="${LOG:-$GITHUB_WORKSPACE/bot-prod-smoke.log}"
set_key="${LIVE_SET:-ranmaru}"; path="status/live-$set_key.json"; repo="${GITHUB_REPOSITORY:?}"
POLL=${POLL:-3}; REFRESH=${REFRESH:-300}; LOBBY_EVERY=${LOBBY_EVERY:-60}; SHOWN_EVERY=${SHOWN_EVERY:-600}
games_url="${GAMES_URL:-https://ranmaru-stats-data.pages.dev/data/games.json}"
shown="$RUNNER_TEMP/live-shown.txt"; : > "$shown"; shownAt=0
count() { local n; n=$(grep -c "$1" "$log" 2>/dev/null); echo "${n:-0}"; }
# the names the page shows (pv 1), one a line
refreshShown() {
  curl -fsS --max-time 20 "$games_url" 2>/dev/null | python3 -c '
import json, sys
g = json.load(sys.stdin); g = g if isinstance(g, list) else g.get("games", [])
print("\n".join(sorted({x["opp"] for x in g if x.get("pv") == 1 and x.get("opp")})))' > "$shown.new" 2>/dev/null && mv "$shown.new" "$shown"
  shownAt=$(date +%s)
}
sha=""; last=""; lastLob=""; wroteAt=0; since=$(date +%s)
# THE CUSTOM BOT'S QUEUE hears who is around from here too, straight (POST /bot/lobby, worker/custom-queue): its page shows it live
# and its name list follows it, every few seconds instead of this file's once a minute. Its key is derived from the Cloudflare token
# (as .github/scripts/custom_bot.sh does); no token, no sending.
QKEY=""; [ -n "${CUSTOM_CF_TOKEN:-}" ] && QKEY=$(printf 'custom-queue:%s' "$CUSTOM_CF_TOKEN" | sha256sum | cut -c1-48)
QURL="${QUEUE_URL:-https://bramp-custom-queue.bramp-games.workers.dev}"; lastSent=""; sentAt=0
put() {   # $1 the JSON body
  local b64 new cur; b64=$(printf '%s' "$1" | base64 -w0)
  new=$(gh api -X PUT "repos/$repo/contents/$path" -f message="live: $set_key" -f content="$b64" -f branch=bot-status ${sha:+-f sha="$sha"} --jq .content.sha 2>/dev/null) && { sha=$new; return 0; }
  cur=$(gh api "repos/$repo/contents/$path?ref=bot-status" --jq .sha 2>/dev/null || true)
  new=$(gh api -X PUT "repos/$repo/contents/$path" -f message="live: $set_key" -f content="$b64" -f branch=bot-status ${cur:+-f sha="$cur"} --jq .content.sha 2>/dev/null) && { sha=$new; return 0; }
  return 1
}
while kill -0 "$parent" 2>/dev/null; do
  # (asked to leave: the bot finishes its game, and the new one reports from here on)
  if [ -e "$RUNNER_TEMP/stop-after-the-game" ]; then echo "live: this bot is leaving; the next one reports"; exit 0; fi
  now=$(date +%s)
  [ $((now - shownAt)) -ge "$SHOWN_EVERY" ] && refreshShown
  # (in a game: the newest of "match opponent:" -- which the bot says as a game starts, bot/BotClient.lua startMatch -- and "match
  # over" is a "match opponent:". The offline pre-flight game has nobody in it and says none. "match against:" is no use here: the
  # bot writes it when the game ENDS)
  lastLine=$(grep -E "match opponent:|match over —" "$log" 2>/dev/null | tail -n 1)
  if [ "${lastLine#*match opponent:}" != "$lastLine" ]; then
    state=playing
    name=$(printf '%s' "$lastLine" | sed 's/.*match opponent: *//; s/[[:space:]]*$//')
    if [ -n "$name" ] && grep -qxF -- "$name" "$shown"; then opp=$(printf '%s' "$name" | python3 -c 'import json,sys; print(json.dumps(sys.stdin.read()))'); else opp=null; fi
  else state=lobby; opp=null; fi
  # (the newest list of the others on the server, checked as JSON; null when the bot has not said one)
  lob=$(grep "lobby now: " "$log" 2>/dev/null | tail -n 1 | sed 's/.*lobby now: //' | python3 -c 'import json,sys
try:
    d = json.loads(sys.stdin.read())
    if isinstance(d, list): d = {"players": d}          # (the first bots with this said the players alone)
    pl = [[str(a), str(b)] for a, b in (d.get("players") or [])][:80]
    rm = d.get("rooms") or []; rm = rm if isinstance(rm, list) else []
    rm = [{k: v for k, v in (("names", [str(n) for n in r.get("names", [])][:4]), ("wins", r.get("wins")), ("state", r.get("state")), ("start", r.get("start"))) if v is not None}
          for r in rm if isinstance(r, dict) and r.get("names")][:30]
    print(json.dumps({"players": pl, "rooms": rm}, separators=(",", ":")))
except Exception: print("null")' 2>/dev/null); lob=${lob:-null}
  # (to the queue: on a change, and every 20 s so it knows the list is still current)
  if [ -n "$QKEY" ] && [ "$lob" != null ] && { [ "$lob" != "$lastSent" ] || [ $((now - sentAt)) -ge 20 ]; }; then
    printf '{"state":"%s","others":%s}' "$state" "$lob" | curl -fsS --max-time 5 -X POST -H 'content-type: application/json' -H "x-key: $QKEY" \
      --data-binary @- "$QURL/bot/lobby" > /dev/null 2>&1 && { lastSent=$lob; sentAt=$now; }
  fi
  key="$state $opp"
  if [ "$key" != "$last" ]; then since=$now; fi
  if [ "$key" != "$last" ] || [ $((now - wroteAt)) -ge "$REFRESH" ] || { [ "$lob" != "$lastLob" ] && [ $((now - wroteAt)) -ge "$LOBBY_EVERY" ]; }; then
    body=$(printf '{"state":"%s","opp":%s,"since":%s,"at":%s,"others":%s}' "$state" "$opp" "$since" "$now" "$lob")
    # (only a change is printed: the 5-minute refreshes would push the [publish] lines out of the heartbeat's last-30-lines window)
    if put "$body"; then [ "$key" != "$last" ] && echo "live: $body"; last=$key; lastLob=$lob; wroteAt=$now; fi
  fi
  sleep "$POLL"
done
