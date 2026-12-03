#!/usr/bin/env bash
# ONE GAME of the chaos bot in the real chaos v3 client, headless (GitHub Actions only: plans/chaos-goal.md §1.2).
#   chaos-bot/bench/play.sh PATTERN SEED GLEVEL GSPEED QUEUE FRAMES OUT_DIR
# Needs: LOVE (a LÖVE 12 AppImage), xvfb-run, clang. Builds libgambit.so on this machine, fetches the pinned v3 build, lays the
# launcher (client/chaosbot) into the extracted game -- never into the repo -- and plays until FRAMES frames of play or the loss.
# Writes OUT_DIR/result.txt (one RESULT line of data), OUT_DIR/gambit.log (Gambit's own log), OUT_DIR/client.log.
set -euo pipefail
pattern=$1 seed=$2 glevel=$3 gspeed=$4 queue=$5 frames=$6 out=$7
here="$(cd "$(dirname "$0")/.." && pwd)"
[ -n "${GITHUB_ACTIONS:-}" ] || { echo "play.sh: games run on GitHub Actions only"; exit 2; }
mkdir -p "$out"
work="$(mktemp -d)"

# the bot, built on this machine (its CPU), on the chaos engine
gd="$work/gambit"
mkdir -p "$gd/lua"
# (run 627: BUILT ON A PROFILE MADE HERE -- the runners' speed shows in the rate: AMD EPYC 19/26 lived against ~47% on the Xeons, runs
# 604-626 -- and gambit/build.sh's profile-guided build gives the same answers on fixed work 1.2x as fast. The profile is made on this
# runner by this clang: a counting build answers 8-colour boards from recent games (gambit/test/pgo8.txt.gz, 48 boards) at x1, x2 and x4
# a decision's work; any step failing falls back to the plain build. Logged on the cpu line as pgo=1 (boards answered/asked) or pgo=0)
pgo=0 pgoNote=""
if [ "${CHAOSBOT_PGO:-1}" = 1 ]; then
  pp="$work/pgo"; mkdir -p "$pp/dir"
  cp "$here/profiles/${CHAOSBOT_PROFILE:-chaos}.words" "$pp/dir/rules.words"
  gunzip -c "$here/gambit/test/pgo8.txt.gz" > "$pp/boards.log"
  PD="$(command -v llvm-profdata || command -v llvm-profdata-18 || true)"
  if [ -n "$PD" ] &&
     (cd "$here/gambit" && clang -O3 -march=native -pthread -DPA_HEAP -DGB_TEST -w -fprofile-generate="$pp" native.c host.c test/main.c -lm -lz -o "$pp/gen") &&
     GC_GAMBIT_WORKERS=0 GC_REPLAY_FROM=1 timeout 600 "$pp/gen" "$pp/dir" replay "$pp/boards.log" 1 > "$pp/replay.txt" 2>&1 &&
     "$PD" merge -o "$pp/gambit.profdata" "$pp"/*.profraw &&
     (cd "$here/gambit" && clang -O3 -march=native -pthread -fPIC -shared -Wl,-z,nodelete -DPA_HEAP -w -fprofile-use="$pp/gambit.profdata" \
        -Wno-profile-instr-out-of-date -Wno-profile-instr-unprofiled -Wno-backend-plugin native.c host.c -lm -o "$gd/libgambit.so"); then
    pgo=1; pgoNote=" ($(grep -c ' x[0-9.]*: ' "$pp/replay.txt" || true) replies, $(grep -c 'does not load' "$pp/replay.txt" || true) not loaded)"
  fi
fi
[ "$pgo" = 1 ] || (cd "$here/gambit" && clang -O3 -march=native -pthread -fPIC -shared -Wl,-z,nodelete -DPA_HEAP -w native.c host.c -lm -o "$gd/libgambit.so")
# (run 662: the library kept beside the log -- a STALL line's offsets are read against its symbols, nm)
cp "$gd/libgambit.so" "$out/" 2>/dev/null || true
[ -f "$out/cpu.txt" ] && printf '%s | pgo=%s%s\n' "$(head -1 "$out/cpu.txt")" "$pgo" "$pgoNote" > "$out/cpu.txt.new" && mv "$out/cpu.txt.new" "$out/cpu.txt" || true
cp "$here/gambit/lua/GambitNative.lua" "$here/gambit/lua/board.lua" "$gd/lua/"
cp "$here/profiles/${CHAOSBOT_PROFILE:-chaos}.words" "$gd/gambit.words"   # (profiles/<name>.words: chaos by default)

# the game, pinned, with the launcher laid in
"$here/game/fetch.sh" "$work/build" > /dev/null
game="$work/build/game"
cp -r "$here/client/chaosbot" "$game/chaosbot"
cp "$here/client/chaosbot/InputBudget.lua" "$here/client/chaosbot/ThinkBudget.lua" "$game/chaosbot/"
printf '\nrequire("chaosbot.boot")\n' >> "$game/main.lua"
# GambitNative finds the budgets as bot.<name> when the engine has none of its own
mkdir -p "$game/bot" && cp "$here/client/chaosbot/InputBudget.lua" "$here/client/chaosbot/ThinkBudget.lua" "$game/bot/"

export GC_GAMBIT_DIR="$gd" GC_GAMBIT_WORDS="$gd/gambit.words" GC_GAMBIT_LOG="$out/gambit.log"
# (run 295: TWO SEARCH WORKERS -- Gambit's searches run on its own thread alone unless GC_GAMBIT_WORKERS names workers (host.c
# hostWorkers), and no run set it: the runners have 4 cpus, the game's thread and Gambit's take two. Each decision gets the same wall-clock
# time, so the workers are more search in it -- the owner's runner data: a slower model searches less and loses more)
# (run 602: run 227's set-up -- its bot (3188633) and no workers, as it ran: 8 colours 7/8 then, 6/8 held out)
# (run 623: two workers on the current bot (run 227's line + additions) -- not tried on this line since run 602; the 8-colour losses
# are the search finding no line in the stop left, and a runner's speed shows in the rate (>=3850 MHz 53% vs 45%))
# (run 623: 5/8 -- off, none again)
# (run 667: two again, on the clock run on work -- no jobs there (core/clock.h jobsOff): they play the decision's own batches of steps,
# charged as taken, so the search is the one a lone thread makes, sooner. Run 666: the 8370C ran 1110-1330 units a ms, 2 of 3 answers
# after the frame they were held for, the 9V74 1590-1880; the 6975P-C 2300-2750)
# (run 668: none again -- run 667 with two: the 6975P-C did 1900-2035 units a ms (2750 alone, run 666), 13-19% of answers after their
# held frame; three threads of Gambit's beside the game's on four cpus wait on each other)
export GC_GAMBIT_WORKERS="${GC_GAMBIT_WORKERS:-0}"
# (run 661: THE CLOCK RUN ON WORK -- a decision's time counted in its own work, 2000 units a ms (native.c answerOne, core/clock.h): the
# same board given the same frames plays the same line on every runner. Run 660's runners did 1900-2700 a ms (Xeon 6975P-C, median 2200))
# (run 663: 1700 -- an answer is taken on the frame its work says (native.c takeAnswer), so the runner must have it by then: run 660's
# slowest tenth of decisions ran 1900 a ms, the 8573C 1400-2000)
# (run 668: 2300 -- the 6975P-C's slowest tenth (run 666): at 1700 the search had 38% less than the usual runner gives, 8 colours
# 6,4,4,4,3 of 8 on the work clock (runs 663-667) against 8 and 6 on the wall (659-660); a slower runner's late answers shift only
# their own decisions' frames)
# (run 669: 0, THE WALL CLOCK AGAIN -- on the work clock 8 colours was 6,4,4,4,3,3 of 8 (runs 663-668) against 8 and 6 on the wall
# (659-660); at 2300 still 4-14% of answers after their held frame on the 6975P-C itself, the twins parting early. The runners differ
# 2x in speed: one game run alike on all of them is a bot held to the slowest's search. Kept, being free: the pause's seed, the
# question's lead, the design's seed, the stall watch)
export GC_GAMBIT_WORK_RATE="${GC_GAMBIT_WORK_RATE:-0}"
# THE MATCH'S TIME LIMIT in frames, as the game has it (Match.lua timeLimit: 120 s in a Challenge stage), for the bot to read as the
# game's clock (decide.c gameTimeLimit, run 382); none in a game without one
# (run 385: 7250 -- the stage ends at frame 7243-7252 on the frame count the bot reads (run 383's results), not 7200)
[ -n "${CHAOSBOT_CHALLENGE:-}" ] && export GC_GAMBIT_TIME_LIMIT=7250
# (run 338: the same workers in every game -- run 331 had none in a Challenge stage: a mode)
export CHAOSBOT_SEED="$seed" CHAOSBOT_PATTERN="$pattern" CHAOSBOT_GLEVEL="$glevel" CHAOSBOT_GSPEED="$gspeed" CHAOSBOT_QUEUE="$queue"
export CHAOSBOT_FRAMES="$frames" CHAOSBOT_OUT="$out/result.txt" CHAOSBOT_LEVEL="${CHAOSBOT_LEVEL:-9}"
# a game of FRAMES frames at 60 a second, plus the client's boot, plus room for frames the runner falls behind on
limit=$(( frames / 60 + 240 ))
set +e
APPIMAGE_EXTRACT_AND_RUN=1 timeout "$limit" xvfb-run -a -s "-screen 0 1280x720x24" "$LOVE" "$game" > "$out/client.log" 2>&1
code=$?
set -e
grep '^CHAOSBOT ' "$out/client.log" || true
if [ ! -s "$out/result.txt" ]; then
  echo "RESULT seed $seed pattern $pattern glevel $glevel gspeed $gspeed queue $queue survived 0 frames -1 reason crash exit $code" > "$out/result.txt"
  tail -40 "$out/client.log"
fi
cat "$out/result.txt"
