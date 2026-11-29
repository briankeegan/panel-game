#!/bin/bash
# One game of the run (the workflow's "Play" step, one copy here): the game's plan entry is $G (JSON, the plan job's games[i]); its
# settings exported as the client reads them, the runner's cpu line copied into out/, bench/play.sh played into out/.
set -u
eval "$(python3 - <<'PY'
import json, os, shlex
g = json.loads(os.environ["G"])
env = {"CHAOSBOT_LEVEL": g["level"], "CHAOSBOT_GAMEMODE": g["mode"], "CHAOSBOT_MARGIN": g["margin"], "CHAOSBOT_CHAOSMODE": g["chaosmode"],
       "CHAOSBOT_COLORS": g["colors"], "CHAOSBOT_CHALLENGE": g["challenge"], "CHAOSBOT_QLIMIT": g["qlimit"], "CHAOSBOT_PROFILE": g["profile"]}
for k, v in env.items(): print("export %s=%s" % (k, shlex.quote(str(v))))
print("GARGS=%s" % shlex.quote(" ".join(str(g[k]) for k in ("pattern", "seed", "glevel", "gspeed", "queue", "frames"))))
print("GN=%s" % g["n"])
PY
)"
export LOVE=/home/runner/love2d/love.AppImage CHAOSBOT_ZIP_CACHE=/tmp/chaosbot-zip
mkdir -p out && cp "$RUNNER_TEMP/cpu.txt" out/cpu.txt
bash chaos-bot/bench/play.sh $GARGS out
echo "::notice title=game $GN::$(cat out/result.txt)"
