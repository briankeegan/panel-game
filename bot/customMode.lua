-- THE CUSTOM BOT (CPU_BRAMP_CUSTOM; docs/CUSTOM_BOT_PLAN.md on bramp/multi-player). On only when PA_CUSTOM_DIR is set.
--
-- It plays whoever is at the front of the custom queue (a Cloudflare Worker), with their settings, for their number of games,
-- and is not in the lobby at all while nobody is queued. It never talks to the queue itself: bot/custom_link.sh does, every 2 s,
-- through three small files in PA_CUSTOM_DIR:
--   cmd.json     (the link writes, the bot reads)  {"online":bool, "retire":bool, "serve":{name, settings, games (first to), played, pw, bw, phase}|null}
--   state        (the bot writes, the link reads)  one line: staged | lobby | room | playing, then the lobby's names as JSON
--   events.jsonl (the bot appends, the link sends) {"seq":n, "type":"accepted"|"start"|"game"|"left", "name":..., "res":...}
--     seq goes on across restarts of this process (PA_CUSTOM_DIR/seq), so the queue can drop an event it already has.
--
-- The settings are applied when the player's set starts (their challenge accepted) and kept for the whole set. Every setting
-- reaches the bot: written to PA_CUSTOM_DIR/settings.json BEFORE the process logs in (Gambit reads it once, at its first match),
-- for a brain that reads more. A setting the bot does not know yet is kept and ignored, never an error.
local socket = require("socket")
local json = require("common.lib.dkjson")

local M = {}
local DIR = os.getenv("PA_CUSTOM_DIR")
M.on = DIR ~= nil and DIR ~= ""
if not M.on then return M end

local function readAll(p) local f = io.open(p); if not f then return nil end; local t = f:read("*a"); f:close(); return t end
local function writeAtomic(p, t) local tmp = p .. ".tmp"; local f = io.open(tmp, "w"); if not f then return end; f:write(t); f:close(); os.rename(tmp, p) end

local seq = tonumber(readAll(DIR .. "/seq") or "") or 0
local function event(ev)
  seq = seq + 1; ev.seq = seq
  writeAtomic(DIR .. "/seq", tostring(seq))
  local f = io.open(DIR .. "/events.jsonl", "a"); if f then f:write(json.encode(ev) .. "\n"); f:close() end
  print("custom: " .. json.encode(ev))
end

local cmd, cmdAt = { online = false, retire = false }, 0
local function readCmd()
  local t = readAll(DIR .. "/cmd.json")
  local ok, c = pcall(json.decode, t or "")
  if ok and type(c) == "table" then cmd = c end
  return cmd
end

local function writeState(st, bot)
  local names = {}
  for _, p in pairs(bot and bot.lobbyPlayers or {}) do if type(p) == "table" and p.name and p.name ~= (bot and bot.name) then names[#names + 1] = tostring(p.name) end end
  writeAtomic(DIR .. "/state", json.encode({ state = st, name = bot and bot.name or json.null, lobby = names }) .. "\n")
end

-- THE BOT'S NAME WHILE IT PLAYS SOMEONE: CPU_vs_ and their name, 16 characters at most (the server's limit), so 9 letters of it.
-- (the queue and the page use the same rule: worker/custom-queue botName). One account: it is renamed at each login.
-- (an unchanged built-in preset: the queue names the bot for it, CPU_<preset> -- CPU_Turtle, CPU_Overkill -- and nothing after it)
function M.loginName(entry, named)
  if type(named) == "string" and named:match("^CPU_[%w_]+$") and #named <= 16 then return named end
  return "CPU_vs_" .. tostring(entry or ""):gsub("[^%w_]", ""):sub(1, 9)
end

-- the workflow's watchdog restarts a bot whose status file goes stale while idle: a staged bot says idle too
local STATUS_FILE = os.getenv("PA_STATUS_FILE")
local function statusIdle()
  if STATUS_FILE and STATUS_FILE ~= "" then writeAtomic(STATUS_FILE, string.format("%.0f idle\n", socket.gettime())) end
end

-- BEFORE LOGGING IN: wait, logged out, until the queue wants the bot online for someone. Returns the name to log in under
-- (CPU_vs_<them>), or false when this bot is retired (a newer one serves the queue now): the caller exits for good.
local written, writtenT   -- the settings this process wrote for its player (Gambit plays these), as text and as a table
-- (two settings lists the same: every key in both with the same value -- not their text, whose key order Lua does not keep)
local function sameSettings(a, b)
  a = type(a) == "table" and a or {}; b = type(b) == "table" and b or {}
  for k, v in pairs(a) do if b[k] ~= v then return false end end
  for k, v in pairs(b) do if a[k] ~= v then return false end end
  return true
end
function M.waitOnline()
  print("custom: staged (logged out) until someone is in the queue")
  local last = 0
  while true do
    writeState("staged", nil)
    if socket.gettime() - last > 2 then statusIdle(); last = socket.gettime() end
    local c = readCmd()
    if c.retire and not c.online then print("custom: a newer bot serves the queue: retiring"); return false end
    if c.online and type(c.next) == "string" and c.next ~= "" then
      local n = M.loginName(c.next, c.nextName)
      -- THEIR SETTINGS, before anything else: Gambit reads settings.json once, when this process plays its first match, so the
      -- whole set plays exactly these (a set never runs in a process begun for someone else: M.tick ends it after each set)
      writtenT = type(c.nextSettings) == "table" and c.nextSettings or {}
      written = json.encode(writtenT)
      writeAtomic(DIR .. "/settings.json", written)
      print("custom: " .. c.next .. " is queued: their settings " .. written .. "; logging in as " .. n); return n
    end
    socket.sleep(1)
  end
end

-- the settings the bot knows how to apply (the rest are in settings.json for whatever reads them)
-- (the set begins: the settings it plays, for the stats page -- "custom settings:" is read into each game -- and the level, the
-- player's choice for the whole set (10 unless they picked another). settings.json is not touched: Gambit has read it already.)
local function apply(bot, settings)
  if written and not sameSettings(settings, writtenT) then print("custom: the settings changed after this process began (" .. written .. " -> " .. json.encode(settings or {}) .. "): playing the ones it began with") end
  print("custom settings: " .. (written or json.encode(settings or {})))
  local lv = tonumber(settings and settings.level) or 10
  bot:setLevel(math.floor(lv), "the custom queue's setting")
end

-- WHICH IN-GAME NAMES A QUEUED NAME MEANS: the same name in any case, or -- 3 letters or more -- any name holding it
-- ("Mako" is MakoGold, Mako_2, ...). Nothing is proved anyway: the queue only says whose turn it is.
function M.matches(entry, name)
  if type(entry) ~= "string" or type(name) ~= "string" or entry == "" then return false end
  local e, n = entry:lower(), name:lower()
  if n == e then return true end
  -- (a CPU is never a person's partial match: "bramp" once matched CPU_BRAMP_GM, and the bot played GM in bramp's set. A CPU
  -- is served only when the queue names it, on the ?bots=true page)
  if n:find("^cpu_") or n:find("_cpu$") then return false end
  return #e >= 3 and n:find(e, 1, true) ~= nil
end
local wasInRoom, wasMatch, serving = false, false, nil
local setDone = false   -- a set was played in this process: the next one gets a fresh process
-- the set is FIRST TO `target` wins (FT5, FT10): its score is counted here too (from the queue's at the start, so a set resumed
-- after a restart carries on), so the bot never readies for a game past the end. A draw counts for nobody.
local target, pw, bw = 0, 0, 0
local leaveAt = nil   -- after the last game: the bot stays this long (not readying), so the player sees the result, then leaves
local LINGER = tonumber(os.getenv("PA_CUSTOM_LINGER") or "") or 10
local CHALLENGE_EVERY = tonumber(os.getenv("PA_CUSTOM_CHALLENGE_EVERY") or "") or 15
local lastChallenge = -1e9

-- EVERY LOOP, logged in. Returns "exit" (retired), "offline" (back to staged), or nil.
function M.tick(bot)
  local now = socket.gettime()
  if now - cmdAt >= 1 then
    cmdAt = now; readCmd()
    writeState(bot.match and "playing" or (bot.inRoom and "room" or "lobby"), bot)
  end
  local s = type(cmd.serve) == "table" and cmd.serve or nil
  local want = s and (s.phase == "turn" or s.phase == "playing") and s.name or nil

  -- whose challenge is answered: only the player at the front (during their minute; during their set nobody can challenge anyway)
  if not bot.inRoom then bot.acceptMatch = function(name) return want ~= nil and M.matches(want, name) end end

  -- THEIR TURN: the bot challenges them (they only have to accept), again every CHALLENGE_EVERY s while it is unanswered and they
  -- are free in the lobby. They can still challenge it themselves.
  if want and s.phase == "turn" and not bot.inRoom and not bot.match and bot.challenge and now - lastChallenge >= CHALLENGE_EVERY then
    -- (the exact name first; a partial match only when nobody has the exact name)
    local exact = false
    for _, p in pairs(bot.lobbyPlayers or {}) do if type(p) == "table" and type(p.name) == "string" and p.name:lower() == want:lower() then exact = true end end
    for _, p in pairs(bot.lobbyPlayers or {}) do
      if type(p) == "table" and p.name ~= bot.name and p.state == "lobby" and M.matches(want, p.name) and (not exact or p.name:lower() == want:lower()) then
        lastChallenge = now; print("custom: challenging " .. p.name)
        local ok, ids = pcall(require, "common.data.GameModes")
        bot:challenge(p.publicId, ok and ids and ids.IDs and ids.IDs.TWO_PLAYER_VS, p.name)
        break
      end
    end
  end
  -- their set starts: the challenge was accepted (we are in a room with them)
  if bot.inRoom and not wasInRoom then
    local inIt = nil
    for _, p in pairs(bot.players or {}) do if type(p) == "table" and p.name ~= bot.name and M.matches(want, p.name) then inIt = p.name end end
    if inIt then
      if inIt ~= want then print("custom: " .. want .. " is " .. inIt .. " in the game") end
      serving = want; target = math.max(1, tonumber(s.games) or 1); pw = tonumber(s.pw) or 0; bw = tonumber(s.bw) or 0
      apply(bot, s.settings); print(string.format("custom set: first to %d, at %d-%d", target, pw, bw)); event({ type = "accepted", name = serving })
    else print("custom: in a room with someone not at the front of the queue: leaving"); bot:leaveRoom() end
  end
  -- they left the room (or the idle limit sent the bot out) before their games were played
  if not bot.inRoom and wasInRoom and serving then
    if s and s.name and s.name:lower() == serving:lower() then event({ type = "left", name = serving }) end
    serving = nil
  end
  if bot.match and not wasMatch and serving then event({ type = "start", name = serving }) end
  if leaveAt and (now >= leaveAt or not bot.inRoom) then
    if bot.inRoom then print("custom: leaving the room"); bot:leaveRoom() end
    leaveAt = nil; wasInRoom = false
  end
  wasInRoom, wasMatch = bot.inRoom, bot.match ~= nil

  -- STOPPED from the page (a bot's set): no more games; between games, leave now
  if serving and s and s.stop and bot.inRoom and not bot.match and not bot.matchStart and not leaveAt then
    print("custom: " .. serving .. "'s set was stopped: leaving the room"); setDone = true; serving = nil; leaveAt = now
  end
  -- ENDED from the page (a bot's set, "End the game now"): the queue moved on while a game of the set is running -- leave now.
  -- (A set that ends on its own sets serving to nil at its last game first, so this never cuts a finished set's game.)
  if bot.inRoom and serving and bot.match and not (s and s.name and s.name:lower() == serving:lower()) then
    print("custom: " .. serving .. "'s set was ended from the page: leaving the room mid-game"); bot:leaveRoom()
    setDone = true; serving = nil; leaveAt = nil; wasInRoom = false
  end
  -- the set is over (the queue moved on): leave the room once no game is running
  if bot.inRoom and serving and not leaveAt and not bot.match and not bot.matchStart and not (s and s.name and s.name:lower() == serving:lower()) then
    print("custom: " .. serving .. "'s games are played: leaving the room"); bot:leaveRoom(); serving = nil; wasInRoom = false
  end
  if not bot.inRoom and not bot.match and not leaveAt then
    if cmd.retire then return "exit" end
    if not cmd.online then return "offline" end
    -- one process per set: after a set, log out; the next player's settings go in before the next login
    if setDone then print("custom: the set is over: a fresh process for the next one"); return "offline" end
    -- the next player's settings are not the ones this process began with (they changed, or it is someone else): start again
    if written and type(cmd.next) == "string" and cmd.next ~= "" and not serving and not sameSettings(cmd.nextSettings, writtenT) then
      print("custom: the next player's settings are not this process's: a fresh process"); return "offline"
    end
    -- the next player is someone else: log in again under their name (CPU_vs_<them>); their minute waits until the bot is back
    if type(cmd.next) == "string" and cmd.next ~= "" and M.loginName(cmd.next, cmd.nextName) ~= bot.name then
      print("custom: next is " .. cmd.next .. ": logging in again as " .. M.loginName(cmd.next, cmd.nextName)); return "offline"
    end
  end
end

-- after each game (playBot's "match over"): its result counts toward the score (a game cut short does not); once either side has
-- `target` wins the bot stays LINGER seconds (so the player sees the result), then leaves
function M.gameOver(bot)
  if not serving then return end
  local o = bot.outcome
  local res = o == "won" and "W" or o == "lost" and "L" or o == "draw" and "D" or "U"
  event({ type = "game", name = serving, res = res })
  if res == "W" then bw = bw + 1 elseif res == "L" then pw = pw + 1 end
  if pw >= target or bw >= target or (type(cmd.serve) == "table" and cmd.serve.stop) then
    print(string.format("custom: %s's first to %d is over, %d-%d: leaving the room in %d s", serving, target, pw, bw, LINGER)); setDone = true
    serving = nil; leaveAt = socket.gettime() + LINGER
  end
end

-- playBot readies for the next game only when this says so (never past the player's last game)
function M.mayReady() return serving ~= nil and pw < target and bw < target and not (type(cmd.serve) == "table" and cmd.serve.stop) end

return M
