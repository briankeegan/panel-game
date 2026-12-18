#!/usr/bin/env bash
# THE CUSTOM BOT'S LINK TO ITS QUEUE (bot/customMode.lua; the queue: worker/custom-queue on bramp/multi-player).
# Every 2 s: send the bot's state, the lobby's names and the events the queue has not taken yet; write the answer to cmd.json.
# The bot never waits on the network: it reads and writes files in PA_CUSTOM_DIR, this does the talking.
#   usage: custom_link.sh   (env: PA_CUSTOM_DIR, QUEUE_URL, QUEUE_KEY, INST = this run's id; runs until killed)
# An answer that does not come leaves cmd.json as it was (the bot carries on with what it last knew); after 60 s without one,
# cmd.json says offline unless a set is being played, so a bot cut off from its queue does not sit in the lobby with nobody served.
set -u
dir=${PA_CUSTOM_DIR:?}; url=${QUEUE_URL:?}; key=${QUEUE_KEY:?}; inst=${INST:?}
: > "$dir/events.jsonl"; [ -f "$dir/cmd.json" ] || printf '{"online":false,"retire":false,"serve":null}\n' > "$dir/cmd.json"
seen=0; lastOk=$(date +%s)
while :; do
  body=$(SEEN="$seen" INST="$inst" DIR="$dir" python3 -c '
import json, os
d = os.environ["DIR"]; seen = int(os.environ["SEEN"])
try: st = open(d + "/state").read().strip()
except Exception: st = "staged []"
state, _, names = st.partition(" ")
try: lobby = json.loads(names or "[]")
except Exception: lobby = []
evs = []
try:
    for l in open(d + "/events.jsonl"):
        try:
            e = json.loads(l)
            if int(e.get("seq", 0)) > seen: evs.append(e)
        except Exception: pass
except Exception: pass
print(json.dumps({"inst": os.environ["INST"], "state": state or "staged", "lobby": lobby, "events": evs[:50]}))')
  ans=$(curl -sS -m 10 -X POST "$url/bot/heartbeat" -H 'content-type: application/json' -H "x-key: $key" --data "$body" 2>/dev/null) || ans=""
  if printf '%s' "$ans" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert "online" in d' 2>/dev/null; then
    lastOk=$(date +%s)
    seen=$(printf '%s' "$ans" | python3 -c 'import json,sys; print(int(json.load(sys.stdin).get("seen") or 0))' 2>/dev/null || echo "$seen")
    printf '%s\n' "$ans" > "$dir/cmd.json.tmp" && mv "$dir/cmd.json.tmp" "$dir/cmd.json"
  elif [ $(( $(date +%s) - lastOk )) -gt 60 ]; then
    # cut off from the queue: stay for a set being played, otherwise go offline (the bot logs out once no set is on)
    python3 -c 'import json,sys
p=sys.argv[1]
try: c=json.load(open(p))
except Exception: c={}
playing = (c.get("serve") or {}).get("phase") == "playing"
c["online"] = bool(playing); json.dump(c, open(p+".tmp","w"))' "$dir/cmd.json" && mv "$dir/cmd.json.tmp" "$dir/cmd.json"
    [ $(( ( $(date +%s) - lastOk ) % 60 )) -lt 2 ] && echo "custom link: no answer from the queue for $(( $(date +%s) - lastOk )) s"
  fi
  sleep 2
done
