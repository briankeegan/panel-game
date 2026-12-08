-- THE CHAOS STACK AS THE C ENGINE'S BOARD (engine/ca.h, through gambit/native/pa.c's HEAD), as the player sees it: every field by pa.c's own name, every panel's fields
-- in pa.h's order, the garbage queued, the stall log. Nothing the player cannot see goes in: the rows not dealt yet, and the colours
-- garbage breaks into until the screen draws each one (shown), are left to the engine's unseen colours, which match nothing.
local M = {}
M.NUL = -2147483648
local NUL = M.NUL
local function b01(v) return v and 1 or 0 end
local function nbool(v) if v == nil then return NUL end return v and 1 or 0 end
local function nint(v) if v == nil then return NUL end return v end

local DIRS = { up = 0, down = 1, left = 2, right = 3 }
-- The board's scalars, by pa.c's HEAD names, each handed to put(name, value) (nil: the Lua's nil, not handed). Nothing is made: a frame
-- that builds no table leaves the collector nothing to do inside it.
-- (FORK: the same bot plays the fork's stack (bramp/multi-player, the Bramp server), which has none of the chaos settings: there each
-- one is the plain versus game's -- normal mode, margin off, no chaos drops, the queue chains first then the widest (queue type 1),
-- the stop base the level's chain constant -- and the fork's own names stand in for the chaos ones: stopWatch for game_stopwatch,
-- levelData.colors for color_count, the top row read off the panels. Chaos is told by game_stopwatch, which only its stack has.)
function M.isChaos(a) return a.game_stopwatch ~= nil end
local function topRowTaken(a)
  local row = a.panels and a.panels[a.height or 12]
  if not row then return false end
  for c = 1, a.width or 6 do local p = row[c]; if p and p.color and p.color ~= 0 then return true end end
  return false
end
function M.head(a, put)
  -- the chaos v3 stack's own fields (reference/chaos-v3/common/engine/Stack.lua), under the names gambit/native/pa.c's HEAD reads
  local ld, fc, bh, q = a.levelData, a.levelData.frameConstants, a.behaviours, a.incomingGarbage or {}
  local st, chaos = ld.stop or {}, M.isChaos(a)
  -- (the fork's stand-in, used only off chaos: on chaos every field goes in as it was, nil and all)
  local function f(v, x) if chaos or v ~= nil then return v end return x end
  put("riseTimer", a.rise_timer)
  put("levelData.maxHealth", ld.maxHealth); put("levelData.shockFrequency", ld.shockFrequency); put("levelData.shockCap", ld.shockCap)
  put("frames.HOVER", fc.HOVER); put("frames.GARBAGE_HOVER", fc.GARBAGE_HOVER); put("frames.FLASH", fc.FLASH)
  put("frames.FACE", fc.FACE); put("frames.POP", fc.POP); put("frames.GARBAGE_POP", f(fc.GARBAGE_POP, fc.POP))
  put("levelData.stop.BaseConstant", f(st.BaseConstant, st.chainConstant or st.comboConstant))
  put("game_mode", f(a.game_mode, 1)); put("margin_time", f(a.margin_time, 1)); put("chaos_mode", f(a.chaos_mode, 0))
  put("incoming.GarbageQueueType", f(q.GarbageQueueType, 1)); put("incoming.ChaosMode", f(q.ChaosMode, 0))
  put("incoming.illegalStuffIsAllowed", f(q.illegalStuffIsAllowed, false))
  put("behaviours.passiveRaise", bh.passiveRaise); put("behaviours.allowManualRaise", bh.allowManualRaise)
  put("behaviours.swapStallingMode", bh.swapStallingMode); put("behaviours.swapStallingPunish", bh.swapStallingPunish)
  put("behaviours.startTimersWithSwapCount", bh.startTimersWithSwapCount or 0)
  put("height", a.height); put("panelsCreatedCount", a.panelsCreatedCount); put("speed", a.speed)
  put("nextSpeedIncreaseClock", a.nextSpeedIncreaseClock); put("clock", a.clock)
  put("game_stopwatch", chaos and a.game_stopwatch or a.stopWatch)
  put("displacement", a.displacement); put("rise_lock", a.rise_lock); put("has_risen", a.has_risen)
  put("manual_raise", a.manual_raise); put("manual_raise_yet", a.manual_raise_yet); put("prevent_manual_raise", a.prevent_manual_raise)
  put("swapThisFrame", a.swapThisFrame); put("stop_time", a.stop_time); put("pre_stop_time", a.pre_stop_time)
  put("shake_time", a.shake_time); put("prev_shake_time", a.prev_shake_time); put("shake_time_on_frame", a.shake_time_on_frame)
  put("peak_shake_time", a.peak_shake_time or 0); put("health", a.health)
  if chaos then put("panels_in_top_row", a.panels_in_top_row) else put("panels_in_top_row", topRowTaken(a)) end
  put("chain_counter", a.chain_counter); put("clear_counter", f(a.clear_counter, 0)); put("has_all_clear", f(a.has_all_clear, false))
  put("n_active_panels", a.n_active_panels); put("n_prev_active_panels", a.n_prev_active_panels)
  put("n_active_garbage", f(a.n_active_garbage, 0)); put("n_prev_active_garbage", f(a.n_prev_active_garbage, 0))
  put("garbage_landed_this_frame", f(a.garbage_landed_this_frame, false)); put("garbage_landed_last_frame", f(a.garbage_landed_last_frame, false))
  put("garbage_matched_this_frame", f(a.garbage_matched_this_frame, false)); put("swappingPanelCount", a.swappingPanelCount)
  put("panels_cleared", a.panels_cleared); put("metalPanelsQueued", a.metalPanelsQueued)
  put("garbage_panels_cleared", f(a.garbage_panels_cleared, 0)); put("cur_row", a.cur_row); put("cur_col", a.cur_col)
  put("top_cur_row", a.top_cur_row); put("queuedSwapRow", a.queuedSwapRow); put("queuedSwapColumn", a.queuedSwapColumn)
  put("swapCount", a.swapCount); put("cur_timer", a.cur_timer); put("cur_wait_time", a.cur_wait_time or 20)
  put("cursorDirection", a.cursorDirection == nil and -1 or DIRS[a.cursorDirection])
  put("garbageCreatedCount", a.garbageCreatedCount); put("highestGarbageIdMatched", a.highestGarbageIdMatched)
  put("game_over_clock", a.game_over_clock or 0); put("margin_time_counter", f(a.margin_time_counter, 0))
  put("shake_margin", f(a.shake_margin, 200)); put("color_count", f(a.color_count, ld.colors or 6))
end

local STATES = { normal = 0, dimmed = 1, swapping = 2, matched = 3, popping = 4, popped = 5, hovering = 6, falling = 7,
                 landing = 8, dead = 9 }
-- A panel's colour as the screen shows it. A garbage panel a break converts is drawn with its colour only once its flash is over and its
-- pop has come (client/src/graphics/PanelCellRender.lua: flash_time >= FLASH and timer <= pop_time); before that the player sees the
-- garbage's face, so it is one of the engine's unseen break colours (pa.c UNSEEN_COLOUR, 130..219: distinct beside each other, matching
-- nothing).
local function shown(p, width, flash)
  if p.isGarbage and p.state == "matched" and p.y_offset == -1 and
     not (flash and p.initial_time and p.pop_time and p.initial_time - p.timer >= flash and p.timer <= p.pop_time) then
    return 130 + (width * p.row + p.column - 1) % 90
  end
  return p.color
end
-- A panel's fields, in pa.h's order (width, flash: the stack's, for the colour shown).
function M.panel(p, v, width, flash)
  v = v or {}
  v[1], v[2], v[3], v[4], v[5], v[6], v[7] = p.row, p.column, p.id, shown(p, width or 6, flash), nbool(p.chaining), nbool(p.matching), p.timer
  v[8], v[9], v[10], v[11], v[12] = nint(p.initial_time), nint(p.pop_time), nint(p.pop_index), nint(p.x_offset), nint(p.y_offset)
  v[13], v[14], v[15], v[16], v[17] = nint(p.width), nint(p.height), nint(p.shake_time), b01(p.isGarbage), STATES[p.state]
  v[18], v[19], v[20], v[21] = nint(p.combo_index), nint(p.combo_size), nbool(p.isSwappingFromLeft), nbool(p.dont_swap)
  v[22], v[23], v[24], v[25] = nbool(p.queuedHover), nint(p.fell_from_garbage), b01(p.stateChanged), b01(p.propagatesChaining)
  v[26], v[27], v[28], v[29] = b01(p.matchAnyway), nbool(p.propagatesFalling), nint(p.garbageId), nbool(p.metal)
  return v
end
M.NF = 29

-- The garbage queued (the next to drop last), the stall log, the garbage landed this frame and the drop columns, as the game holds them.
local EMPTY = {}
function M.staged(a) return a.incomingGarbage.stagedGarbage end
-- a queued piece's fields, width height chain metal earned finalized, into the io from x; the index after them
-- (off: chaos times a piece on the match's clock, ahead of the stack's stopwatch by the countdown; the bot tells every piece on the
-- stopwatch -- the telegraph's too, GambitNative piece -- so the queue it predicts and the queue the game has carry the same numbers)
function M.putIncoming(g, Bd, x, off)
  Bd[x], Bd[x + 1], Bd[x + 2], Bd[x + 3], Bd[x + 4] = g.width, g.height, b01(g.isChain), b01(g.isMetal), g.frameEarned - (off or 0)
  Bd[x + 5] = g.finalized == nil and NUL or b01(g.finalized)
  return x + 6
end
function M.stall(a) return a.swapStallingBackLog or EMPTY end
function M.putStall(s, Bd, x)
  Bd[x], Bd[x + 1], Bd[x + 2], Bd[x + 3], Bd[x + 4] = s.leftId, s.rightId, s.row, s.col, s.clock
  return x + 5
end
function M.landed(a) return a.garbageLandedThisFrame or EMPTY end
function M.drop(a) return a.currentGarbageDropColumnIndexes or EMPTY end

return M
