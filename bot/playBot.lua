-- Playtest launcher for UPSTREAM Panel Attack: one bot that idles in the lobby
-- and AUTO-ACCEPTS any challenge -- a human just challenges it in the lobby to
-- play. Rematches until killed.
--
-- Usage: luajit bot/playBot.lua [ip] [port] [name] [cursorInterval] [reactionFrames]
--   defaults: betaserver.panelattack.com 59569 PanelBot, full speed
--   PA_SEARCH_PROFILE=bot/profiles/<file>.json names the weight set.
io.stdout:setvbuf("no")
require("bot.headlessBoot")

local logger = require("common.lib.logger")
require("bot.quietLogger")(logger, "WARN") -- quiet; we print our own status

local socket = require("socket")
local BotClient = require("bot.BotClient")

local ip = arg[1] or "betaserver.panelattack.com"
local port = tonumber(arg[2]) or 59569
local name = arg[3] or "PanelBot"
local cursorInterval = tonumber(arg[4]) -- frames between cursor moves/swaps; nil = full speed
local reactionFrames = tonumber(arg[5]) -- reaction-cap frames; nil = full speed
local cursorSpeed = (cursorInterval or reactionFrames)
  and { cursorMoveInterval = cursorInterval or 8, reactionFrames = reactionFrames or 3 } or nil

local bot = BotClient({
  ip = ip, port = port, name = name, cursorSpeed = cursorSpeed,
  brain = arg[6] or "weighted", searchProfile = os.getenv("PA_SEARCH_PROFILE"),   -- arg 6: weighted | survival | bitbot | gambit
  level = tonumber(os.getenv("PA_LEVEL")),   -- (the modern level it plays; 10 when unset)
  -- (a lobby bot with no level set plays a whole set on 11 once the other player takes level 11)
  followUp = os.getenv("PA_LEVEL") == nil and os.getenv("PA_LEVEL_MIRROR") == nil,
  mirrorFrom = os.getenv("PA_LEVEL_MIRROR"),   -- (the chaos bot: the other player's level, from this one up)
})

-- THE CUSTOM BOT (PA_CUSTOM_DIR, bot/customMode.lua): logged out until someone is in its queue; retired (exit 0) when a newer
-- one serves the queue
local Custom = require("bot.customMode")
if Custom.on then
  local as = Custom.waitOnline()
  if not as then os.exit(0) end
  -- (one account whatever the name: its id stays in the file of the run's own name, CPU_BRAMP_CUSTOM)
  bot.identityKey = bot.identityKey or name; bot.name = as; name = as
end

local ok, err = bot:login()
-- THE SAME NAME, A HANDOVER: a deploy's new bot logs in under the old one's name (CPU_BRAMP_GM: one name, one account), and the
-- server refuses a name that is still connected ("Cannot login with the same name twice") until the old bot has gone -- a few
-- seconds after its last game. Try again every 3 s, for up to 3 minutes.
for _ = 1, 60 do
  if ok or not tostring(err):find("same name twice") then break end
  print("login: the name is still connected (the old bot is leaving): trying again in 3 s")
  local sk = bot.gameplay and (bot.gameplay.socket or (bot.gameplay.tcpClient and bot.gameplay.tcpClient.socket))
  if sk then pcall(function() sk:close() end) end      -- (the refused connection: a fresh one is made for the next try)
  require("socket").sleep(3)
  ok, err = bot:login()
end
if not ok then
  print("login failed: " .. tostring(err))
  if tostring(err):find("version") or tostring(err):find("update your game") then
    print("  -> the server runs a different Panel Attack build than the upstream code this bot was started on.\n" ..
          "     Run the workflow again with upstream_ref set to the server's build (a commit, tag or branch).")
  end
  os.exit(1)
end

-- shed any stale room from a prior run so we sit idle in the lobby (challengeable)
bot:leaveRoom()
local t = socket.gettime()
while socket.gettime() < t + 0.6 do bot:pump(); socket.sleep(0.01) end

local speedDesc = cursorSpeed and string.format("cursor %d/%d", cursorSpeed.cursorMoveInterval, cursorSpeed.reactionFrames) or "full speed"
print(string.format(
  "\n=== Bot '%s' (%s, L%d, %s, %s) is idle in the lobby on %s:%d ===\n    Open your client, CHALLENGE '%s' in the lobby, and play — it auto-accepts.\n    Ctrl+C to stop.\n",
  name, bot.brainKind, bot.level, speedDesc, bot.ranked and "RANKED" or "unranked", ip, port, name))

-- PA_CHALLENGE=<name>: also CHALLENGE that player whenever both sides are in the lobby (it
-- auto-accepts if it is a bot like this one; a person accepts in the lobby), and keep rematching.
-- Unset: the bot only waits to be challenged, as always.
bot.acceptOnly = os.getenv("PA_ACCEPT_ONLY")
local challengeName = os.getenv("PA_CHALLENGE")
if challengeName == "" then challengeName = nil end
-- PA_CHALLENGE_GAMES=<n>: stop challenging after n finished games against that player, leave the room, and go on
-- sitting in the lobby, accepting whoever challenges. Unset: keeps rematching until the run ends.
local challengeGames = tonumber(os.getenv("PA_CHALLENGE_GAMES"))
local challengeTarget, gamesWithTarget = challengeName, 0
-- PA_CHALLENGE_FIRST_TO=<n>: a series against that player, first to n wins (decided games only); then it stops
-- challenging, leaves the room and goes back to accepting whoever challenges.
local firstTo = tonumber(os.getenv("PA_CHALLENGE_FIRST_TO"))
local seriesWon, seriesLost = 0, 0
local lastChallengeAt, challengeTurn = 0, 0
-- (a target with a * is everyone whose name holds the rest of it -- BotClient.nameMatches -- challenged in turn, one every 3 s, so a
-- player who leaves a challenge unanswered does not keep the others from theirs; never the bot itself)
local function challengeIfFree()
  if not challengeName or bot.inRoom or bot.match or not bot.lobbyPlayers then return end
  local now = socket.gettime()
  if now - lastChallengeAt < 3 then return end
  local free = {}
  for _, p in pairs(bot.lobbyPlayers) do
    if p.name ~= name and p.state == "lobby" and BotClient.nameMatches(challengeName, p.name) then free[#free + 1] = p end
  end
  if #free == 0 then return end
  table.sort(free, function(a, b) return tostring(a.name) < tostring(b.name) end)
  challengeTurn = challengeTurn + 1
  local p = free[(challengeTurn - 1) % #free + 1]
  lastChallengeAt = now
  local ids = require("common.data.GameModes").IDs   -- (none on network 005, the chaos build: challenges there are by name)
  bot:challenge(p.publicId, ids and ids.TWO_PLAYER_VS, p.name)
end
if challengeName then print("    and challenging '" .. challengeName .. "' whenever both are in the lobby.\n") end

local function playerCount()
  local n = 0
  if bot.players then for _ in pairs(bot.players) do n = n + 1 end end
  return n
end

-- 60Hz fixed timestep: one engine frame of OUR stack per tick, like a real
-- client's frame loop. The opponent's stack catches up inside Match:run.
local FRAME = 1 / 60
local nextFrame = nil
local lastReadyAt = 0
-- PA_IDLE_LIMIT seconds (0 = off): a player in the room who does not start a game -- from the challenge being accepted, or
-- from the last game ending -- is left alone in it. For the last 10 s the bot warns: ready off 1 s, on 1 s, ... up to the
-- last 3 s, which it holds ready; then it leaves the room, back to the lobby (a player can challenge again)
local IDLE_LIMIT = tonumber(os.getenv("PA_IDLE_LIMIT") or "") or 0
-- PA_GAME_GAP seconds (default 0): after a game ends, the bot waits this long before it readies for the next one
local GAME_GAP = tonumber(os.getenv("PA_GAME_GAP") or "") or 0   -- 0: ready for the rematch as soon as the game ends
local lastMatchEndAt = nil
local idleSince, readyNow = nil, nil
-- PA_STOP_FILE: a file some other process creates to say "stop once no game is running" (a deploy or stop waits on the bot)
local STOP_FILE = os.getenv("PA_STOP_FILE")
-- once a stop is asked for and no game is running, the bot sits in the room this many seconds WITHOUT readying (so no next game
-- starts), then leaves; with nobody in the room it leaves at once
local STOP_GRACE = tonumber(os.getenv("PA_STOP_GRACE") or "") or 8
local lastStopCheck = 0
local stopAt = nil
-- Pace check: how far the loop ever got from the 60Hz schedule this match, in
-- frames. Every frame's input is owed on time; this should stay under 1.
local worstOffSchedule = 0

-- PA_STATUS_FILE: the bot writes "<unix time> <state>" there about every 2 s. The state is idle (no game),
-- starting (both players are ready, a game is about to begin) or playing. The workflow's watchdog restarts
-- the bot only when this file has gone stale while it is idle, never during a game or the moment before one.
local STATUS_FILE = os.getenv("PA_STATUS_FILE")
if STATUS_FILE == "" then STATUS_FILE = nil end
local lastStatusAt, lastStatusState = 0, nil
local function writeStatus()
  if not STATUS_FILE then return end
  local now = socket.gettime()
  local state
  if bot.match then state = "playing"
  elseif bot.matchStart or (bot.inRoom and playerCount() >= 2 and readyNow) then state = "starting"
  else state = "idle" end
  if state == "starting" and lastStatusState ~= "starting" then print("game about to start: both players are ready") end
  if state == lastStatusState and now - lastStatusAt < 2 then return end
  lastStatusState, lastStatusAt = state, now
  pcall(function()
    local tmp = STATUS_FILE .. ".tmp"
    local f = io.open(tmp, "w")
    if f then f:write(string.format("%.0f %s\n", now, state)); f:close(); os.rename(tmp, STATUS_FILE) end
  end)
end

while true do
  bot:pump()
  challengeIfFree()
  writeStatus()
  if bot.disconnected then print("disconnected from the server"); os.exit(75) end   -- 75: the workflow logs the bot back in (any other exit ends the run)
  if Custom.on then
    local r = Custom.tick(bot)
    -- (76: the queue is empty -- logged out, the workflow starts this again, staged; 0: retired, the run ends)
    if r == "exit" then print("custom: retiring"); pcall(function() bot:disconnect() end); os.exit(0) end
    if r == "offline" then print("custom: the queue is empty: logging out"); pcall(function() bot:disconnect() end); os.exit(76) end
  end

  -- Stop once no game is running: the file says a stop or a deploy is waiting on this bot
  if STOP_FILE and (bot.match or bot.matchStart) then stopAt = nil end
  if STOP_FILE and not bot.match and not bot.matchStart then
    local t = socket.gettime()
    if not stopAt and t - lastStopCheck > 1 then
      lastStopCheck = t
      local f = io.open(STOP_FILE)
      if f then
        f:close()
        stopAt = t
        print(string.format("stop requested and no game is running: sitting out %d s without readying, then leaving", STOP_GRACE))
        -- tells the workflow's watcher: the next bot can come in now (it arrives before this one leaves)
        local g = io.open(STOP_FILE .. ".grace", "w"); if g then g:write("1"); g:close() end
        if bot.inRoom then pcall(function() bot:sendReady(false) end) end
      end
    end
    if stopAt and (not (bot.inRoom and playerCount() >= 2) or t - stopAt >= STOP_GRACE) then
      print("leaving")
      pcall(function() bot:leaveRoom() end)
      pcall(function() bot:disconnect() end)
      os.exit(0)
    end
  end

  -- (Re)ready every 1.5s while in a room with an opponent and no match running;
  -- retrying survives the post-match reset back to character select.
  local gapOver = not lastMatchEndAt or socket.gettime() - lastMatchEndAt >= GAME_GAP
  if not stopAt and not bot.match and not bot.matchStart and bot.inRoom and playerCount() >= 2 and gapOver and (not Custom.on or Custom.mayReady()) then
    local now = socket.gettime()
    idleSince = idleSince or now
    local idle = now - idleSince
    if IDLE_LIMIT > 0 and idle >= IDLE_LIMIT then
      print(string.format("nobody started a game in %d s: leaving the room, back to the lobby", IDLE_LIMIT))
      bot:leaveRoom()
      idleSince, readyNow = nil, nil
    else
      local wants = true
      local warnAt = IDLE_LIMIT - 10
      if IDLE_LIMIT > 0 and idle >= warnAt and idle < IDLE_LIMIT - 3 then
        wants = math.floor(idle - warnAt) % 2 == 1   -- off for the first second, on the next, ...
      end
      if wants ~= readyNow or (wants and now - lastReadyAt > 1.5) then
        bot:sendReady(wants)
        readyNow, lastReadyAt = wants, now
      end
    end
  else
    idleSince, readyNow = nil, nil
  end

  if bot.matchStart and not bot.match then
    bot:startMatch()
    nextFrame = socket.gettime()
    print("both ready — match starting")
  end

  if bot.match and nextFrame then
    local now = socket.gettime()
    -- only while inputs are owed: after the result is reported the bot is
    -- just waiting for the server's gameResult, which is not a frame
    if not bot._resultReported then
      worstOffSchedule = math.max(worstOffSchedule, (now - nextFrame) / FRAME)
    end
    while now >= nextFrame and not bot._resultReported do
      bot:tickMatch()
      nextFrame = nextFrame + FRAME
      now = socket.gettime()
    end
  end

  -- The room says the match is over once BOTH sides have reported (gameResult),
  -- or it was aborted; then back to character select for the rematch.
  if bot.match and bot.matchEnded then
    -- who it played: the other players' names in the room (the lobby ids are all the rest of the log has)
    local others = {}
    -- (a room the server closed mid-game is gone by now: its players are the ones it had)
    local inRoom = bot.players or bot.lastPlayers or {}
    for _, p in pairs(inRoom) do if p.name ~= name then others[#others + 1] = tostring(p.name) end end
    table.sort(others)
    print("match against: " .. (#others > 0 and table.concat(others, ", ") or "?"))
    -- and their account ids (the server's publicId: public, the same for an account whatever name it goes by), so the stats count
    -- one player per account when someone changes their name
    local ids = {}
    for _, p in pairs(inRoom) do if p.name ~= name and p.publicId then ids[#ids + 1] = tostring(p.publicId) end end
    -- a game cut short (no winner from the engine) still leaves its replay so far: the stats keep it, and it can be watched
    if bot.outcome ~= "won" and bot.outcome ~= "lost" and bot.outcome ~= "draw" and bot.match and bot.match.stacks and bot.match.stacks[1] then
      local ms = bot.matchStart or bot.lastMatchStart
      local ok, enc = pcall(require("common.lib.dkjson").encode, { settings = ms and ms.replay, mine = bot.localPlayerNumber, partial = true,
        inputs = { bot.match.stacks[1].confirmedInput, bot.match.stacks[2] and bot.match.stacks[2].confirmedInput } })
      if ok then print("REPLAY " .. enc) end
    end
    table.sort(ids)
    if #ids > 0 then print("match against id: " .. table.concat(ids, ", ")) end
    print(string.format("match over — bot %s (pace: worst %.2f frames off schedule); waiting for a rematch",
      tostring(bot.outcome), worstOffSchedule))
    lastMatchEndAt = socket.gettime()
    if Custom.on then Custom.gameOver(bot) end
    -- memory and threads of this process, after every match (Linux): a steady climb here is what runs out before a crash
    do
      local f = io.open("/proc/self/status")
      if f then
        local txt = f:read("*a"); f:close()
        local rss = txt:match("VmRSS:%s*(%d+)") or "?"
        local thr = txt:match("Threads:%s*(%d+)") or "?"
        print(string.format("memory after match: rss %s kB, threads %s, lua %d kB", rss, thr, math.floor(collectgarbage("count"))))
      end
    end
    local vsTarget = false
    if challengeTarget and bot.players then
      for _, p in pairs(bot.players) do if p.name ~= name and BotClient.nameMatches(challengeTarget, p.name) then vsTarget = true end end
    end
    bot:resetMatch()
    nextFrame, lastReadyAt, worstOffSchedule = nil, 0, 0
    if vsTarget and firstTo and challengeName and (bot.outcome == "won" or bot.outcome == "lost") then
      if bot.outcome == "won" then seriesWon = seriesWon + 1 else seriesLost = seriesLost + 1 end
      print(string.format("series against '%s': %s %d - %d %s (first to %d)", challengeTarget, name, seriesWon, seriesLost, challengeTarget, firstTo))
      if seriesWon >= firstTo or seriesLost >= firstTo then
        challengeName = nil
        bot.acceptOnly = nil
        bot:leaveRoom()
        print(string.format("series over: %s %d - %d %s; back in the lobby, accepting whoever challenges", name, seriesWon, seriesLost, challengeTarget))
      end
    end
    if vsTarget and challengeGames and challengeName then
      gamesWithTarget = gamesWithTarget + 1
      print(string.format("game %d of %d against '%s' finished", gamesWithTarget, challengeGames, challengeTarget))
      if gamesWithTarget >= challengeGames then
        challengeName = nil
        bot:leaveRoom()
        print("done with '" .. challengeTarget .. "': back in the lobby, accepting whoever challenges")
      end
    end
  end

  socket.sleep(0.002)
end
