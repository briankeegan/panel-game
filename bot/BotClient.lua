-- Headless bot client for UPSTREAM Panel Attack (panel-attack/panel-game).
--
-- Plays the role NetClient plays for a human, minus the UI: connect ->
-- version-check -> login -> sit in the lobby -> accept a challenge -> ready ->
-- play -> rematch. Reuses the client's own net pieces (TcpClient, which also
-- answers the server's pings, ClientProtocol, ServerMessages) so the wire is
-- exactly a real client's.
--
-- HOW A MATCH WORKS HERE -- LOCKSTEP, NOT THE FORK'S LOOSE SYNC. Upstream has
-- no garbage, death or display messages. Every client simulates BOTH stacks
-- from the players' inputs: ours from the bot's own inputs, the opponent's from
-- the inputs the server relays ("I" messages). Garbage, rollback and game over
-- all come out of the engine's own Match:run, exactly as in a real client
-- (ClientMatch:run + PlayerStack:send_controls), and the result is reported as
-- the winner's player number, as NetClient:reportLocalGameResult does.
--
-- This file lives only in bot/ and is dropped onto a fresh checkout of
-- upstream beta at run time, so it must not depend on anything the fork adds
-- to the engine.

local class = require("common.lib.class")
local logger = require("common.lib.logger")
local socket = require("socket")
local lfs = require("lfs")
local TcpClient = require("client.src.network.TcpClient")
local ClientProtocol = require("common.network.ClientProtocol")
local NetworkProtocol = require("common.network.NetworkProtocol")
local KeyDataEncoding = require("common.data.KeyDataEncoding")
local consts = require("common.engine.consts")
local ServerMessages = require("client.src.network.ServerMessages") -- toServerMenuState (the canonical ready builder)
local LevelPresets = require("common.data.LevelPresets")
local GameModes = require("common.data.GameModes")

local IDENTITY_DIR = "bot/identities"

local I_PREFIX = NetworkProtocol.clientMessageTypes.playerInput.prefix     -- "I" (our input)
local OPP_PREFIX = NetworkProtocol.serverMessageTypes.opponentInput.prefix -- "I" (relayed opponent input)
local IDLE = KeyDataEncoding.base64encode[1]

---@class BotClient
local BotClient = class(function(self, opts)
  opts = opts or {}
  self.ip = opts.ip or "127.0.0.1"
  self.port = opts.port or 49569
  self.name = opts.name or "BotBella"
  -- Only the evaluator brain ships to upstream: EnvelopeBrain and its chip
  -- catalog stay on the fork.
  -- "weighted" is the evaluator brain; "survival" (GameCreator's WasmSurvivor, a Node process the link
  -- talks to), "bitbot" (GameCreator's BitBot, native, in this process) and "gambit" (GameCreator's Gambit, native)
  -- answer with a key every frame.
  self.brainKind = opts.brain or "weighted"
  assert(self.brainKind == "weighted" or self.brainKind == "survival" or self.brainKind == "bitbot" or self.brainKind == "gambit",
    "upstream bot supports brains 'weighted', 'survival', 'bitbot' and 'gambit', got " .. tostring(opts.brain))
  self.searchProfile = opts.searchProfile       -- weight-set path (bot/profiles/*.json)
  self.cursorSpeed = opts.cursorSpeed           -- { cursorMoveInterval, reactionFrames }; nil = full speed
  self.gameplay = TcpClient()
  -- Persisted server identity so re-runs reuse the same account instead of
  -- re-registering (and tripping the server's name-already-taken guard).
  self.userId = self:readIdentity() or "need a new user id"
  self.newUserId = nil -- set when THIS login registered the account (the runner saves it back)
  self.publicId = nil
  self.roomNumber = nil
  self.localPlayerNumber = nil
  self.players = nil
  self.inRoom = false
  self.matchStart = nil
  self.oppInputs = {} -- relayed opponent inputs, held until the match exists to take them
  self.level = opts.level or 10
  -- The level this bot plays at when a set starts. With followUp, a person who takes level 11 in the room makes the bot play 11 for the
  -- rest of that set (even if they go back down); it returns to baseLevel when the set is closed.
  self.baseLevel = self.level
  self.followUp = opts.followUp == true
  -- mirrorFrom (PA_LEVEL_MIRROR=<lowest>, the chaos bot): the bot plays whatever level the other player picks, up or down, every time
  -- they change it -- never below mirrorFrom (a pick below it plays mirrorFrom) and never above the build's highest level.
  -- Replaces followUp; the change is sent to the server at once, so the room shows the level the bot will play.
  self.mirrorFrom = tonumber(opts.mirrorFrom)
  -- Ranked is a login setting like level and character, and the bot sets it
  -- EXPLICITLY every time: at login and again on every ready. Off unless a
  -- caller opts in -- a bot's games must never move anyone's rating.
  self.ranked = opts.ranked == true
  local level = self.level
  -- Player-settings stub shaped like a fresh client's localPlayer.settings so
  -- ServerMessages.toServerMenuState builds a normal menu_state.
  self.playerStub = {
    hasLoaded = false,
    settings = {
      level = level, difficulty = level, speed = 1,
      levelData = LevelPresets.getModern(level),
      style = GameModes.Styles.MODERN,
      -- Concrete ids from the stock bundle: a human client that receives nil
      -- ids indexes characters[nil] while loading and crashes (BattleRoom
      -- updateLoadingState). The bot has no assets of its own to pick from.
      selectedCharacterId = consts.RANDOM_CHARACTER_SPECIAL_VALUE, characterId = "pa_characters_dragon",
      selectedStageId = consts.RANDOM_STAGE_SPECIAL_VALUE, stageId = "pa_stages_wind",
      panelId = "panelhd_basic_mizunoketsuban",
      wantsReady = false, wantsRanked = self.ranked,
      inputMethod = "controller",
      -- the chaos build's own settings, at its client's defaults (client/src/config.lua): 5 colours, game mode 1, queue 1,
      -- chaos mode off, margin 1 -- the rules Gambit was tuned on. Upstream's menu state does not read them.
      color_count = 5, game_mode = 1, queue_type = 1, chaos_mode = false, margin_time = 1,
    },
  }
end)

function BotClient:identityPath()
  -- (identityKey: a bot whose name changes keeps one account -- the custom bot, CPU_vs_<player>, in CPU_BRAMP_CUSTOM's file)
  return IDENTITY_DIR .. "/" .. (self.identityKey or self.name) .. "_" .. self.ip .. ".txt"
end

function BotClient:readIdentity()
  local f = io.open(self:identityPath(), "r")
  if not f then return nil end
  local id = f:read("*a")
  f:close()
  id = id and id:gsub("%s+$", "")
  if id and #id > 0 then return id end
  return nil
end

function BotClient:writeIdentity(userId)
  lfs.mkdir("bot")
  lfs.mkdir(IDENTITY_DIR)
  local f = io.open(self:identityPath(), "w")
  if not f then
    logger.warn("bot: could not persist identity to " .. self:identityPath())
    return
  end
  f:write(tostring(userId))
  f:close()
end

-- Pump the socket and drive a Response to completion.
function BotClient:await(response, label, timeoutSec)
  if not response then return "expired", nil end
  -- Upstream's Response reads replies off GAME.netClient.tcpClient, a global,
  -- so point it at THIS bot's socket for as long as the wait lasts.
  GAME.netClient = GAME.netClient or {}
  GAME.netClient.tcpClient = self.gameplay
  local deadline = socket.gettime() + (timeoutSec or 8)
  while socket.gettime() < deadline do
    self.gameplay:processIncomingMessages()
    local status, value = response:tryGetValue()
    if status ~= "waiting" then
      return status, value
    end
    socket.sleep(0.005)
  end
  logger.warn("bot: timed out awaiting " .. tostring(label))
  return "timeout", nil
end

---@return boolean ok, string? err
function BotClient:login()
  logger.info("bot: connecting to " .. self.ip .. ":" .. self.port)
  if not self.gameplay:connectToServer(self.ip, self.port) then
    return false, "could not connect to " .. self.ip .. ":" .. self.port
  end

  local status, value = self:await(
    self.gameplay:sendRequest(ClientProtocol.requestVersionCompatibilityCheck()), "version-check")
  if status ~= "received" then return false, "version check " .. status end
  if not value.versionCompatible then
    return false, "version incompatible (network protocol " .. NetworkProtocol.NETWORK_VERSION .. ")"
  end

  status, value = self:await(
    self.gameplay:sendRequest(ClientProtocol.requestLogin(
      self.userId, self.name,
      self.level,   -- level
      "controller", -- inputMethod
      "panelhd_basic_mizunoketsuban", -- panels_dir
      -- Random bundle PLUS a concrete id. With the id nil, a stable client builds this
      -- player with characterId "" and crashes in BattleRoom:updateLoadingState
      -- (characters[""] is nil). A client without these mods falls back to the random bundle.
      consts.RANDOM_CHARACTER_SPECIAL_VALUE, "pa_characters_dragon",
      consts.RANDOM_STAGE_SPECIAL_VALUE, "pa_stages_wind",
      self.ranked,  -- ranked (off by default; see the constructor)
      false)),      -- save replays publicly
    "login")
  if status ~= "received" then return false, "login " .. status end
  if not value.login_successful then
    return false, "login denied: " .. tostring(value.reason)
  end

  self.publicId = value.publicId
  if value.new_user_id then
    self.userId = value.new_user_id
    self.newUserId = value.new_user_id
    self:writeIdentity(self.userId)
    logger.info("bot: registered new account, persisted user_id")
  end
  logger.info(string.format("bot: logged in as '%s' (publicId=%s)", self.name, tostring(self.publicId)))
  return true
end

local function findLocalNumber(players, publicId)
  for playerNumber, p in pairs(players) do
    if p.publicId == publicId then return playerNumber end
  end
end

-- Change the level this bot plays at. The next ready it sends (playBot sends one every second or so while it waits) carries it.
function BotClient:setLevel(level, why)
  if level == self.level then return end
  self.level = level
  local st = self.playerStub.settings
  st.level = level; st.difficulty = level; st.levelData = LevelPresets.getModern(level)
  logger.info(string.format("bot[%s]: playing level %d (%s)", self.name, level, why))
  print(string.format("level: %s plays level %d (%s)", self.name, level, why))
end

local FOLLOW_LEVEL = 11
-- The other player chose a level: if it is 11, this set is played on 11, whatever they pick next.
function BotClient:noteOpponentLevel(level)
  if self.mirrorFrom and tonumber(level) then
    local top = LevelPresets.modernPresetCount or 11
    local want = math.max(self.mirrorFrom, math.min(top, math.floor(tonumber(level))))
    if want ~= self.level then
      self:setLevel(want, "the other player chose level " .. tostring(level))
      if self.inRoom then self:sendReady(self.playerStub.settings.wantsReady) end   -- the room sees it now, not at the next ready
    end
    return
  end
  if self.followUp and tonumber(level) == FOLLOW_LEVEL and self.level ~= FOLLOW_LEVEL then
    self:setLevel(FOLLOW_LEVEL, "the other player chose it: the rest of this set")
  end
end

-- WHO ELSE IS ON THE SERVER, said whenever it changes, as JSON for the stats page's live line (dashboard/live_now.sh reads the newest):
--   lobby now: {"players":[["Mako","lobby"],["Serra","playing"]],"rooms":[{"names":["Serra","Kai"],"wins":[2,1],"state":"playing"}]}
-- players: everyone else and their state; rooms: each room without us in it, its players, their wins this set and when the game on now
-- started (start, epoch seconds), when the server says.
-- The server re-sends the lobby on every settings change, so only a change is printed.
function BotClient:noteLobby()
  local list, byId, rooms = {}, {}, {}
  for id, p in pairs(self.lobbyPlayers or {}) do
    if type(p) == "table" and p.name then
      byId[tostring(p.publicId or id)] = tostring(p.name)
      if p.name ~= self.name then list[#list + 1] = { tostring(p.name), tostring(p.state or "?") } end
    end
  end
  table.sort(list, function(x, y) return x[1] < y[1] end)
  for _, r in pairs(self.lobbyRooms or {}) do
    if type(r) == "table" and type(r.players) == "table" then
      local names, wins, mine = {}, {}, false
      for i, id in ipairs(r.players) do
        local n = byId[tostring(id)] or (type(id) == "string" and id) or "?"   -- (NETWORK 005 rooms name their players)
        if n == self.name then mine = true end
        names[i] = n; wins[i] = type(r.wins) == "table" and tonumber(r.wins[i]) or nil
      end
      if #names > 0 and not mine then
        -- (start: when the game being played began, as epoch seconds; the server sends it as a UTC date table, only while a game is on)
        local t, start = r.gameStartTime, nil
        if type(t) == "table" and tonumber(t.year) and tonumber(t.month) and tonumber(t.day) then
          local y, m = tonumber(t.year), tonumber(t.month); if m <= 2 then y = y - 1 end
          local era = math.floor(y / 400); local yoe = y - era * 400
          local doy = math.floor((153 * (m + (m > 2 and -3 or 9)) + 2) / 5) + tonumber(t.day) - 1
          local days = era * 146097 + yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy - 719468
          start = days * 86400 + (tonumber(t.hour) or 0) * 3600 + (tonumber(t.min) or 0) * 60 + (tonumber(t.sec) or 0)
        end
        rooms[#rooms + 1] = { names = names, wins = (#wins == #names) and wins or nil, state = r.state and tostring(r.state) or nil, start = start }
      end
    end
  end
  table.sort(rooms, function(x, y) return x.names[1] < y.names[1] end)
  local ok, enc = pcall(require("common.lib.dkjson").encode, { players = list, rooms = rooms },
    { keyorder = { "players", "rooms", "names", "wins", "state", "start" } })
  if ok and enc and enc ~= self.lastLobbyLine then
    self.lastLobbyLine = enc
    print("lobby now: " .. enc)
  end
end

-- The set is closed (the room is gone): back to the usual level.
function BotClient:endSet()
  -- (logged once per set: the stats page is published when the bot is back in the lobby; the room-closed message and our own leaving both land here)
  if self.inRoom then print("set over: the room is closed, back in the lobby") end
  if self.level ~= self.baseLevel then self:setLevel(self.baseLevel, "the set is over") end
end

-- Apply one sanitized server-pushed message to our local state.
function BotClient:dispatch(msg)
  if msg[OPP_PREFIX] then
    -- A relayed opponent input. Held rather than applied: a batch can carry
    -- match_start AND the first inputs, and the match is built after the batch.
    self.oppInputs[#self.oppInputs + 1] = msg[OPP_PREFIX]
  elseif msg.lobbyStateV2 then
    self.lobbyPlayers = msg.content and msg.content.players
    self.lobbyRooms = msg.content and msg.content.rooms
    self:noteLobby()
  elseif msg.create_room then
    self.roomNumber = msg.roomNumber
    self.players = msg.players
    self.inRoom = true
    self.localPlayerNumber = findLocalNumber(msg.players, self.publicId) or self.localPlayerNumber
    logger.info(string.format("bot[%s]: in room %s as slot %s", self.name, tostring(self.roomNumber),
      tostring(self.localPlayerNumber)))
    for pn, pl in pairs(msg.players or {}) do   -- someone already in the room with level 11 chosen
      if pn ~= self.localPlayerNumber and type(pl) == "table" and type(pl.settings) == "table" then self:noteOpponentLevel(pl.settings.level) end
    end
  elseif msg.match_start then
    -- inputs still queued belong to the previous match (NetClient drops them here too)
    self.oppInputs = {}
    self.matchStart = { replay = msg.replay }
    logger.info("bot[" .. self.name .. "]: MATCH START")
  elseif msg.gameResult then
    -- both sides reported; no more inputs are coming for this match
    self.oppInputs = {}
    self.matchEnded = true
    logger.info("bot[" .. self.name .. "]: gameResult received")
  elseif msg.gameAbort then
    self.oppInputs = {}
    if self.match and not self.matchEnded then
      -- said out loud (print reaches the run's log): who ended it and how far the game had got, so a cut-off game is explained
      -- (the server sends gameAbort as a table with a reason, or as a bare true)
      print(string.format("the server aborted the game mid-game (%s) at our clock %s, the opponent's %s",
        tostring(type(msg.gameAbort) == "table" and msg.gameAbort.reason or msg.reason), tostring(self.myStack and self.myStack.clock), tostring(self.oppStack and self.oppStack.clock)))
      self.outcome = self.outcome or "unfinished"
    end
    self.matchEnded = true
    self.outcome = self.outcome or "aborted"
  elseif msg.unpaired then
    -- NETWORK 005 (the chaos build): the lobby comes as names (unpaired = in the lobby; spectatable rooms hold the rest),
    -- with public ids only for players on the leaderboard. Kept in the 006 shape the rest of the bot reads.
    local ids, list = msg.players or {}, {}
    for _, n in ipairs(msg.unpaired) do list[#list + 1] = { name = n, state = "lobby", publicId = ids[n] and ids[n].publicId } end
    local rooms = {}
    for _, r in ipairs(msg.spectatable or {}) do
      for _, n in ipairs({ r.a, r.b }) do list[#list + 1] = { name = n, state = "playing", publicId = ids[n] and ids[n].publicId } end
      rooms[#rooms + 1] = { players = { r.a, r.b }, state = r.state }
    end
    self.lobbyPlayers = list
    self.lobbyRooms = rooms
    self:noteLobby()
  elseif msg.game_request then
    -- NETWORK 005: a challenge names its sender and receiver; answering is challenging the sender back (no game modes: always VS)
    local gr = msg.game_request
    if gr.receiver == self.name and not self.inRoom then
      local only = self.acceptOnly
      if only and only ~= "" and not BotClient.nameMatches(only, gr.sender) then
        logger.info(string.format("bot[%s]: ignoring a challenge from %s", self.name, tostring(gr.sender)))
      else
        logger.info(string.format("bot[%s]: accepting challenge from %s", self.name, tostring(gr.sender)))
        self.gameplay:sendRequest(ClientProtocol.challengePlayer(self.name, gr.sender))
      end
    end
  elseif msg.challengeUpdate then
    -- someone challenged us in the lobby: always accept (reciprocate), which
    -- makes the server create the room and we fall into the normal match flow.
    local ch = msg.challengeUpdate
    if ch.challengeActive and ch.receiverId == self.publicId and not self.inRoom then
      -- PA_ACCEPT_ONLY=<name>: only that player's challenges are answered; everyone else's are left alone
      -- (a name with a * in it is the part every name must hold: *PDR* answers PDRLava and PDRPoop -- nameMatches)
      local declined = false
      local only = self.acceptOnly   -- set by playBot from PA_ACCEPT_ONLY; cleared when a series against that player ends
      local who
      for _, p in pairs(self.lobbyPlayers or {}) do if p.publicId == ch.senderId then who = p.name end end
      if only and only ~= "" then
        if not BotClient.nameMatches(only, who) then declined = true end
      end
      -- acceptMatch: a function a mode sets to choose whose challenges are answered (the custom bot: the front of its queue)
      if self.acceptMatch and not self.acceptMatch(who) then declined = true end
      -- PA_DECLINE_MODES="MODE_ID,MODE_ID": game modes this bot leaves unanswered
      for mode in (os.getenv("PA_DECLINE_MODES") or ""):gmatch("[^,%s]+") do
        if mode == ch.gameModeId then declined = true end
      end
      if declined then
        logger.info(string.format("bot[%s]: ignoring %s challenge from %s", self.name, tostring(ch.gameModeId), tostring(ch.senderId)))
      else
        self:acceptChallenge(ch.senderId, ch.gameModeId)
      end
    end
  elseif msg.menu_state then
    local ms = msg.menu_state     -- another player's settings changed (their level, character, ready ...)
    if type(ms) == "table" and ms.playerNumber and ms.playerNumber ~= self.localPlayerNumber and ms.level then self:noteOpponentLevel(ms.level) end
  elseif msg.leave_room then
    if self.match and not self.matchEnded then
      print(string.format("the server closed the room mid-game (%s) at our clock %s, the opponent's %s",
        tostring(msg.reason), tostring(self.myStack and self.myStack.clock), tostring(self.oppStack and self.oppStack.clock)))
    end
    self:endSet()
    self.inRoom = false
    -- who was in the room stays known for the game it cut short (the "match against" line is written after this)
    self.lastPlayers = self.players or self.lastPlayers
    self.players = nil
    self.roomNumber = nil
    if self.match and not self.matchEnded then
      self.matchEnded = true
      self.outcome = self.outcome or "unfinished"
    end
    logger.info("bot[" .. self.name .. "]: left room (" .. tostring(msg.reason) .. ")")
  end
end

function BotClient:pump()
  if not self.gameplay:processIncomingMessages() then
    self.disconnected = true
  end
  local q = self.gameplay.receivedMessageQueue
  local msg = q:pop()
  while msg do
    self:dispatch(msg)
    msg = q:pop()
  end
end

function BotClient:acceptChallenge(senderId, gameModeId)
  logger.info(string.format("bot[%s]: accepting challenge from %s (mode %s)",
    self.name, tostring(senderId), tostring(gameModeId)))
  self.gameplay:sendRequest(ClientProtocol.updateChallengeStatus(self.publicId, senderId, gameModeId, true))
end

-- A lobby name against a target: the name itself, or, where the target holds a *, any name holding what is left of it
function BotClient.nameMatches(target, name)
  if type(name) ~= "string" or type(target) ~= "string" then return false end
  if not target:find("*", 1, true) then return name == target end
  local part = target:gsub("%*", "")
  return part ~= "" and name:find(part, 1, true) ~= nil
end

-- receiverName: network 005 (the chaos build) challenges by name, and has no game modes
function BotClient:challenge(receiverId, gameModeId, receiverName)
  if ClientProtocol.updateChallengeStatus then
    self.gameplay:sendRequest(ClientProtocol.updateChallengeStatus(self.publicId, receiverId, gameModeId, true))
  else
    self.gameplay:sendRequest(ClientProtocol.challengePlayer(self.name, receiverName))
  end
end

-- Declare loaded + ready in one settings update. A bot has no assets, so it
-- just asserts loaded. Server gate: wants_ready and loaded and ready.
function BotClient:sendReady(wants)
  self.playerStub.hasLoaded = true
  self.playerStub.settings.wantsReady = wants ~= false
  self.playerStub.settings.wantsRanked = self.ranked -- re-asserted on every ready, not just at login
  local menuState = ServerMessages.toServerMenuState(self.playerStub)
  self.gameplay:sendRequest(ClientProtocol.sendPlayerSettings(menuState))
end

-- Build the engine match from the match_start replay -- the same engine a real
-- client runs -- with our stack local and the opponent's fed by relayed inputs.
function BotClient:startMatch()
  local Match = require("common.engine.Match")
  -- WHO THIS GAME IS AGAINST, said as it starts (the "match against" line comes only when it ends): the stats page's "playing now"
  -- line reads it (dashboard/live_now.sh). Only a game with someone in the room says it -- the offline pre-flight game has nobody.
  do
    local others = {}
    for _, p in pairs(self.players or {}) do if p.name and p.name ~= self.name then others[#others + 1] = tostring(p.name) end end
    table.sort(others)
    if #others > 0 then print("match opponent: " .. table.concat(others, ", ")) end
  end
  print(string.format("match start: building the match (seed %s, stage %s, opponent %s)",
    tostring(self.matchStart.replay and self.matchStart.replay.settings and self.matchStart.replay.settings.panelSource and self.matchStart.replay.settings.panelSource.seed),
    tostring(self.matchStart.replay and self.matchStart.replay.settings and self.matchStart.replay.settings.metadata and self.matchStart.replay.settings.metadata.stageId),
    tostring(self.oppName or "?")))
  self.match = Match.createFromReplay(self.matchStart.replay)
  print("match start: the match is built")
  self.myStack = self.match.stacks[self.localPlayerNumber]
  if not self.myStack then
    error("bot[" .. self.name .. "]: no stack at slot " .. tostring(self.localPlayerNumber))
  end
  self.myStack.is_local = true
  -- An opponent that goes silent is the server's to call, not ours: the engine would end the match as "irrecoverably
  -- desynced" once the opponent's copy is MAX_LAG behind. The bot just keeps playing; if it times out, that is on them.
  self.match.isIrrecoverablyDesynced = function() return false end
  -- count how often the engine rewinds our stack for a late garbage transit (logged when the match ends)
  self.rollbacks = 0
  local rollbackTo = self.match.rollbackToStopWatch
  self.match.rollbackToStopWatch = function(match, stack, stopWatch)
    if stack == self.myStack then self.rollbacks = self.rollbacks + 1 end
    return rollbackTo(match, stack, stopWatch)
  end
  for i, stack in ipairs(self.match.stacks) do
    if stack ~= self.myStack then self.oppStack, self.oppNumber = stack, i end
  end
  self.match:start()
  print("match start: the match is started")
  if self.brainKind == "weighted" then
    self.brain = require("bot.WeightedBrain").new({ profile = self.searchProfile })
    self.controller = require("bot.CursorController").new(self.cursorSpeed)
    self.boardState = require("bot.BoardState")
  else
    -- a link of its own for each match, so nothing one match left in flight is read as the next's
    if self.brainKind == "gambit" then
      -- GameCreator's Gambit (C, libgambit.so) in this process, its gambit/lua/GambitNative.lua beside GC_EVAL_DIR.
      -- Fed exactly as GambitNative reads a lockstep match: the stack and its garbage sources (the opponent's stack, played
      -- here from the relayed inputs), no shipped view. GambitNative itself reads an opponent whose garbage does not come
      -- over the wire (no LOOSE_SYNC_GARBAGE upstream) off that stack: its garbage on the way, its top row, its stop and shake.
      package.loaded["gambit.native"] = package.loaded["gambit.native"]
        or dofile(assert(os.getenv("GC_EVAL_DIR"), "gambit needs GC_EVAL_DIR") .. "/../gambit/lua/GambitNative.lua")
      print("match start: gambit: creating the link")
      self.link = package.loaded["gambit.native"].new({})
      print("match start: gambit: the link is created")
    elseif self.brainKind == "bitbot" then
      self.link = require("bot.BitBotNative").new({})
    else
      self.link = require("bot.SurvivalLink").new({})
    end
    -- THE CHAOS BUILD'S STACK under the fork's names Gambit's Lua side reads (as the chaos launcher, chaos-bot/client/chaosbot/
    -- boot.lua, gives them): upstream's stack has a stopWatch from the start, the chaos build's (an older engine) never does
    if self.myStack.stopWatch == nil then
      local stack, sources = self.myStack, (self.match.garbageSources and self.match.garbageSources[self.myStack]) or {}
      self.chaosRefresh = function()
        stack.stopWatch = stack.game_stopwatch or stack.clock
        stack.stopWatchIsRunning = stack.game_stopwatch_running and not stack.do_countdown
        stack.isToppedOut = stack.hasPanelsInTopRow
        for _, src in ipairs(sources) do src.stopWatch = stack.stopWatch end
      end
      self.chaosRefresh()
      print("match start: chaos build: the stack is given the names Gambit reads")
    else
      self.chaosRefresh = nil
    end
    print("match start: gambit: the link is starting the match")
    self.link:startMatch(self.myStack, self.match)
    print("match start: gambit: the link has started the match")
  end
  self.matchEnded, self.outcome, self._resultReported = false, nil, false
  logger.info(string.format("bot[%s]: match built; my stack = slot %d", self.name, self.localPlayerNumber))
end

local WAIT_DECISION = { type = "WAIT" }
-- Brain time allowed per frame. A 60Hz frame is 16.7ms and the engine needs
-- some of it for both stacks, so thinking gets about half.
local THINK_BUDGET = 0.008

-- Our input for this frame, exactly when a real client would send one
-- (PlayerStack:send_controls): never while an input is still buffered, and --
-- after the very first -- not until the opponent's first input has arrived, so
-- the side that got match_start earlier waits once instead of running ahead.
--
-- KEEPING PACE IS A RULE. In lockstep an input is owed every frame; a client
-- whose inputs trail by MAX_LAG frames (~3s) gets the match aborted. A
-- decision on a tall board costs up to a few hundred ms, so the brain never
-- runs to completion inside one frame: it runs as a coroutine, pauses between
-- candidates once THINK_BUDGET is spent, and resumes next frame. Meanwhile the
-- controller keeps executing (or idles) and the input goes out on time. A slow
-- decision just lands a few frames later, like a longer reaction; the decision
-- itself is identical to an uninterrupted one.
function BotClient:_sendInput()
  local stack = self.myStack
  if stack:game_ended() then return end
  if #stack.confirmedInput > 0 and self.oppStack and #self.oppStack.confirmedInput == 0 then return end
  if #stack.confirmedInput - stack.clock > 0 then return end

  if self.link then
    -- WasmSurvivor / BitBot: the key for this frame, from the bot itself; nothing is decided here
    if self.chaosRefresh then self.chaosRefresh() end
    local char = self.link:input(stack, self.match.garbageSources and self.match.garbageSources[stack]) or IDLE
    self.gameplay:send(NetworkProtocol.markedMessageForTypeAndBody(I_PREFIX, char))
    stack:receiveConfirmedInput(char)
    return
  end

  local st = self.boardState.extract(stack)
  local decision = WAIT_DECISION
  if not self.controller:isBusy() then
    if not self.thinking then
      local brain, match = self.brain, self.match
      self.thinking = coroutine.create(function() return brain:decide(st, stack, match) end)
      self.thinkRises, self.thinkDisp = 0, st.displacement
    elseif st.displacement and self.thinkDisp and st.displacement > self.thinkDisp + 6 then
      -- a row committed while we thought (displacement runs 16 -> 0, then resets
      -- to 16): the whole board, and the cell we will pick, moved up one row
      self.thinkRises = self.thinkRises + 1
    end
    self.thinkDisp = st.displacement
    local deadline = socket.gettime() + THINK_BUDGET
    self.brain.pause = function() if socket.gettime() > deadline then coroutine.yield() end end
    local ok, result = coroutine.resume(self.thinking)
    if not ok then error(debug.traceback(self.thinking, result)) end
    if coroutine.status(self.thinking) == "dead" then
      self.thinking = nil
      decision = result or WAIT_DECISION
      if decision.type == "SWAP" and self.thinkRises > 0 then
        local row = decision.pos[1] + self.thinkRises
        decision = (row <= (st.rows or 12)) and { type = "SWAP", pos = { row, decision.pos[2] } } or WAIT_DECISION
      end
    end
  end
  local char = self.controller:nextInput(st, decision) or IDLE
  self.gameplay:send(NetworkProtocol.markedMessageForTypeAndBody(I_PREFIX, char))
  stack:receiveConfirmedInput(char)
end

-- One tick of a real client's ClientMatch:run at 60Hz: take the opponent's
-- relayed inputs, send ours, let the engine run both stacks (it catches the
-- opponent up and rolls back for late garbage), and report once it has ended.
function BotClient:tickMatch()
  if not self.match or self._resultReported then return end

  if self.oppStack then
    for i = 1, #self.oppInputs do self.oppStack:receiveConfirmedInput(self.oppInputs[i]) end
  end
  self.oppInputs = {}

  -- A headless bot has no display to keep smooth, so the opponent's copy is run all the way up to
  -- its relayed inputs before Gambit reads the garbage transits (Stack:shouldRun's 1-3 steps per
  -- tick would leave its transits appearing after their time, forcing rollbacks of our stack).
  if self.oppStack then
    local guard = 0
    while guard < 60 and not self.oppStack:game_ended() and #self.oppStack.confirmedInput > self.oppStack.clock do
      self.match:run()
      guard = guard + 1
    end
  end

  self:_sendInput()
  local me = self.myStack
  local swBefore, madeBefore, transits = me.stopWatch, me.garbageCreatedCount, nil
  for _, src in ipairs(self.match.garbageSources and self.match.garbageSources[me] or {}) do
    local q = src.outgoingGarbage and src.outgoingGarbage.transitTimers
    if q then
      transits = transits or {}
      for k = q.first, q.last do if q[k] then transits[#transits + 1] = q[k] end end
    end
  end
  self.match:run()
  -- every block the engine drops on our stack: the stopWatch of the frame it dropped on against the
  -- transit times in flight just before it (a gap of 0 = landed on its time; the lag is the opponent copy's frames behind)
  local opp = self.oppStack
  if opp and opp.panels and not opp:game_ended() and opp.clock % 30 == 0 and pcall(opp.isToppedOut, opp) and opp:isToppedOut() then
    local rows = {}
    for r = opp.height, math.max(1, opp.height - 2), -1 do
      local cells = {}
      for c = 1, opp.width do
        local pn = opp.panels[r][c]
        cells[c] = pn.isGarbage and ("g" .. (pn.state == "falling" and "f" or "")) or tostring(pn.color)
      end
      rows[#rows + 1] = "r" .. r .. "=" .. table.concat(cells, "")
    end
    print(string.format("opponent topped out: clock %d stopWatch %s stop %d pre-stop %d shake %d health %d, top rows %s",
      opp.clock, tostring(opp.stopWatch), opp.stop_time or 0, opp.pre_stop_time or 0, opp.shake_time or 0, opp.health or -1, table.concat(rows, " ")))
  end
  if me.garbageCreatedCount ~= madeBefore then
    print(string.format("garbage landed: our stopWatch %s clock %d, transits in flight before this frame {%s}, opponent copy %d frames behind, rollbacks so far %d",
      tostring(swBefore), me.clock - 1, table.concat(transits or {}, ","), me.clock - self.oppStack.clock, self.rollbacks or 0))
  end

  if self.match:hasEnded() then
    self._resultReported = true
    self.match:handleMatchEnd()
    if self.match.aborted then
      self.outcome = "aborted"
      logger.warn(string.format("bot[%s]: match aborted%s -- my clock %d (%d inputs), opponent clock %d (%d inputs)",
        self.name, self.match.desyncError and " as irrecoverably desynced" or "",
        self.myStack.clock, #self.myStack.confirmedInput, self.oppStack.clock, #self.oppStack.confirmedInput))
      if self.match.desyncError then
        logger.warn("  if this repeats, the server may run a different engine build than the upstream code the bot" ..
          " was started on: pin it with the workflow's upstream_ref input")
      end
      pcall(function() self.gameplay:sendRequest(ClientProtocol.sendMatchAbort(self.roomNumber)) end)
    else
      do
        local ok, enc = pcall(require("common.lib.dkjson").encode, { settings = self.matchStart and self.matchStart.replay,
          mine = self.localPlayerNumber, inputs = { self.match.stacks[1].confirmedInput, self.match.stacks[2] and self.match.stacks[2].confirmedInput } })
        print("REPLAY " .. (ok and enc or ("unencodable: " .. tostring(enc))))
      end
      print(string.format("engine rolled our stack back %d times for late garbage this match", self.rollbacks or 0))
      local winners = self.match:getWinners()
      local report
      if #winners == 1 then
        local winnerNumber
        for i, stack in ipairs(self.match.stacks) do if stack == winners[1] then winnerNumber = i end end
        report = winnerNumber
        self.outcome = (winnerNumber == self.localPlayerNumber) and "won" or "lost"
      else
        report = 0 -- two winners is a draw, which the server calls 0
        self.outcome = "draw"
      end
      self.gameplay:sendRequest(ClientProtocol.reportLocalGameResult(report))
    end
    logger.info(string.format("bot[%s]: match over -> %s", self.name, self.outcome))
  end
end

-- Forget the finished match; the room stays open for a rematch.
function BotClient:resetMatch()
  self.match, self.matchStart, self.myStack, self.oppStack = nil, nil, nil, nil
  self.matchEnded, self._resultReported = false, false
  self.brain, self.controller, self.thinking = nil, nil, nil
  if self.link then
    pcall(function() self.link:endMatch() end)
    if self.link.sock then pcall(function() self.link.sock:close() end) end
    self.link = nil
  end
end

function BotClient:leaveRoom()
  -- (leaving mid-game -- a custom set ended from the page: the game is still logged, with its replay so far and whom it played, so
  -- what the room knew is kept for that last log)
  self.lastMatchStart = self.matchStart or self.lastMatchStart
  self.lastPlayers = self.players or self.lastPlayers
  pcall(function() self.gameplay:sendRequest(ClientProtocol.leaveRoom()) end)
  self:endSet()
  self.inRoom = false
  self.roomNumber = nil
  self.players = nil
  self.matchStart = nil
end

function BotClient:disconnect()
  pcall(function() self.gameplay:sendRequest(ClientProtocol.leaveRoom()) end)
  self.gameplay:resetNetwork()
end

return BotClient
