-- Per-game stats for a bot's own stack in a fight on the fork's server.
-- Loaded before bot/playBot.lua (luajit -e "dofile(...)"). It changes nothing
-- in play: it wraps Signal.emitSignal when common.lib.signal is first required
-- and counts what the local stack (is_local) does. One JSON line per game is
-- appended to $FIGHT_STATS; the game in progress is rewritten to
-- $FIGHT_STATS.cur every 10 seconds, since the fight ends on a timeout.
local out = os.getenv("FIGHT_STATS")
if not out then return end

local function enc(v)
  local t = type(v)
  if t == "table" then
    local keys, arr = {}, #v > 0
    if arr then
      local p = {}
      for i = 1, #v do p[i] = enc(v[i]) end
      return "[" .. table.concat(p, ",") .. "]"
    end
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    local p = {}
    for _, k in ipairs(keys) do p[#p + 1] = string.format("%q:%s", tostring(k), enc(v[k])) end
    return "{" .. table.concat(p, ",") .. "}"
  elseif t == "string" then return string.format("%q", v)
  elseif t == "number" then return v ~= v and "null" or tostring(v)
  elseif t == "boolean" then return tostring(v) end
  return "null"
end

local game, n, owner = nil, 0, setmetatable({}, { __mode = "k" })

local function write(path, mode, g)
  local f = io.open(path, mode)
  if f then f:write(enc(g), "\n"); f:close() end
end

local function finish(how)
  if not game or game.done then return end
  game.done, game.ended = true, how
  write(out, "a", game)
  os.remove(out .. ".cur")
end

local function start(s)
  finish("next match")
  n = n + 1
  game = { game = n, started = os.time(), frames = 0, score = 0, combos = {}, chains = {},
           comboCount = 0, chainCount = 0, longestChain = 0, biggestCombo = 0,
           toppedFrames = 0, longestTop = 0, topSpells = 0, minHealth = s.health,
           maxHealth = s.health, sentCombo = {}, sentChain = {}, garbageCleared = 0,
           metalMatched = 0, swaps = 0, raisedRows = 0, done = false }
  game.stack, game.lastClock, game.seen, game.chainNow, game.topRun = s, -1, {}, 0, 0
end

local function bump(t, k) k = tostring(k); t[k] = (t[k] or 0) + 1 end

local function onStack(s, name, ...)
  if game == nil or game.stack ~= s then
    if name ~= "finishedRun" then return end
    start(s)
  end
  local g = game
  if g.done then return end
  if name == "matched" then
    local _, _, isChainLink, comboSize, metalCount = ...
    local key = s.clock .. ":" .. tostring(comboSize) .. ":" .. tostring(isChainLink)
    if g.seen[key] then return end
    g.seen[key] = true
    if comboSize and comboSize > 3 then
      bump(g.combos, comboSize); g.comboCount = g.comboCount + 1
      if comboSize > g.biggestCombo then g.biggestCombo = comboSize end
    end
    if metalCount and metalCount > 0 then g.metalMatched = g.metalMatched + 1 end
  elseif name == "garbageMatched" then
    local count = ...
    g.garbageCleared = g.garbageCleared + (count or 0)
  elseif name == "finishedRun" then
    owner[s.outgoingGarbage or {}] = s
    if s.clock <= g.lastClock then return end
    g.lastClock = s.clock
    g.frames, g.score = s.clock, s.score or g.score
    local c = s.chain_counter or 0
    if c >= 2 then g.chainNow = math.max(g.chainNow, c)
    elseif g.chainNow >= 2 then
      bump(g.chains, g.chainNow); g.chainCount = g.chainCount + 1
      if g.chainNow > g.longestChain then g.longestChain = g.chainNow end
      g.chainNow = 0
    end
    if s.health then g.minHealth = math.min(g.minHealth or s.health, s.health) end
    local ok, top = pcall(s.isToppedOut, s)
    if ok and top then
      g.toppedFrames = g.toppedFrames + 1
      if g.topRun == 0 then g.topSpells = g.topSpells + 1 end
      g.topRun = g.topRun + 1
      if g.topRun > g.longestTop then g.longestTop = g.topRun end
    else g.topRun = 0 end
    if s.clock % 600 == 0 then
      local st, seen = g.stack, g.seen
      g.stack, g.seen = nil, nil
      write(out .. ".cur", "w", g)
      g.stack, g.seen = st, seen
    end
  elseif name == "panelsSwapped" then g.swaps = g.swaps + 1
  elseif name == "newRow" then g.raisedRows = g.raisedRows + 1
  elseif name == "gameOver" then
    g.frames, g.score, g.endHealth = s.clock, s.score or g.score, s.health
    local st, seen = g.stack, g.seen
    g.stack, g.seen = nil, nil
    finish("topped out")
    g.stack, g.seen = st, seen
  end
end

local function onQueue(q, name, x)
  local s = owner[q]
  if not s or not game or game.stack ~= s or game.done then return end
  if name == "garbagePushed" and type(x) == "table" then
    bump(game.sentCombo, (x.isMetal and "metal" or (x.width or 0) .. "x" .. (x.height or 1)))
  elseif name == "chainEnded" and type(x) == "table" then
    bump(game.sentChain, #(x.linkTimes or {}) + 1)
  end
end

local function wrap(Signal)
  local emit = Signal.emitSignal
  Signal.emitSignal = function(emitter, name, ...)
    if emitter.is_local and emitter.panels then pcall(onStack, emitter, name, ...)
    elseif owner[emitter] then pcall(onQueue, emitter, name, ...) end
    return emit(emitter, name, ...)
  end
end

local req = require
require = function(m, ...)
  local r = req(m, ...)
  if m == "common.lib.signal" and type(r) == "table" and not r.__fightStats then
    r.__fightStats = true
    wrap(r)
  end
  return r
end

-- finish() strips the stack refs before writing
local fin = finish
finish = function(how)
  if game then game.stack, game.seen = nil, nil end
  fin(how)
end
