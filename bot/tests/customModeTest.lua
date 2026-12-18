-- bot/customMode.lua against a pretend bot and pretend queue answers. Run from the repo root:
--   rm -rf /tmp/cdir; mkdir /tmp/cdir; PA_CUSTOM_DIR=/tmp/cdir luajit bot/tests/customModeTest.lua   (every line PASS)
package.path = "./?.lua;./common/lib/?.lua;" .. package.path
local json = require("common.lib.dkjson")
local D = os.getenv("PA_CUSTOM_DIR")
local function cmd(t) local f = io.open(D .. "/cmd.json", "w"); f:write(json.encode(t)); f:close() end
local function events() local out = {}; for l in io.lines(D .. "/events.jsonl") do out[#out+1] = json.decode(l) end; return out end
local C = require("bot.customMode")
assert(C.on)
local bot = { name = "CPU_BRAMP_CUSTOM", lobbyPlayers = { { name = "Mako", state = "lobby" }, { name = "Kai", state = "lobby" } },
  level = 10, setLevel = function(self, l) self.level = l end, leaveRoom = function(self) self.inRoom = false; self.players = nil; self.left = (self.left or 0) + 1 end }
local function tick() package.loaded["socket"].gettime = package.loaded["socket"].gettime; return C.tick(bot) end
local socket = require("socket"); local t0 = 1e9; socket.gettime = function() t0 = t0 + 2; return t0 end
local function ok(c, m) print((c and "PASS " or "FAIL ") .. m) end
ok(C.loginName("Spyda1221") == "CPU_vs_Spyda1221" and C.loginName("Azyyyyyyyyyyy") == "CPU_vs_Azyyyyyyy" and #C.loginName("abcdefghijklmn") == 16, "login name CPU_vs_ + 9 letters")
ok(C.loginName("Spyda1221", "CPU_Turtle") == "CPU_Turtle" and C.loginName("Spyda1221", "CPU_TooLongName_xx") == "CPU_vs_Spyda1221" and C.loginName("Spyda1221", "Bad Name") == "CPU_vs_Spyda1221", "an unchanged preset names the bot CPU_<preset>")
cmd({ online = true, retire = false, next = "mako", nextSettings = { actions = 100, level = 7 }, serve = nil })
ok(C.waitOnline() == "CPU_vs_mako" and io.open(D .. "/settings.json"):read("*a"):find('"actions":100'), "the next player's settings written before login")
bot.name = "CPU_vs_mako"
cmd({ online = true, retire = false, next = "mako", serve = { name = "mako", settings = { level = 7, future = "x" }, games = 2, played = 0, phase = "turn" } })
bot.challenged = {}; bot.challenge = function(self, id, mode, nm) self.challenged[#self.challenged + 1] = nm end
bot.lobbyPlayers[1].publicId = 7
tick(); ok(bot.acceptMatch("Mako") and bot.acceptMatch("MAKO") and bot.acceptMatch("MakoGold") and not bot.acceptMatch("Kai") and not bot.acceptMatch(nil), "accepts the front player: Mako, MAKO, MakoGold; not Kai")
ok(#bot.challenged == 1 and bot.challenged[1] == "Mako", "its turn: the bot challenges Mako"); tick(); ok(#bot.challenged == 1, "not again within 15 s"); for i = 1, 8 do tick() end; ok(#bot.challenged == 2, "again after 15 s unanswered")
ok(C.matches("Mako", "Mako_2") and not C.matches("Ma", "Mako") and C.matches("Ma", "ma") and not C.matches("", "x"), "partial match needs 3+ letters")
-- someone else got in a room somehow
bot.inRoom = true; bot.players = { { name = "CPU_BRAMP_CUSTOM" }, { name = "Kai" } }; tick(); ok(not bot.inRoom and bot.left == 1, "room with someone else: left")
-- Mako's challenge accepted
bot.inRoom = true; bot.players = { { name = "CPU_BRAMP_CUSTOM" }, { name = "MakoGold" } }; tick()
ok(bot.level == 7, "level applied: " .. bot.level); ok(C.mayReady(), "may ready")
cmd({ online = true, next = "mako", serve = { name = "Mako", settings = { level = 7 }, games = 2, played = 0, phase = "playing" } })
bot.match = {}; tick(); bot.outcome = "won"; C.gameOver(bot); bot.match = nil; tick()
ok(bot.inRoom and C.mayReady(), "after game 1 of 2: stays, may ready")
bot.match = {}; tick(); bot.outcome = "aborted"; C.gameOver(bot); bot.match = nil; tick(); ok(bot.inRoom and C.mayReady(), "cut short game does not count")
bot.match = {}; tick(); bot.outcome = "lost"; C.gameOver(bot); bot.match = nil; tick(); ok(bot.inRoom and C.mayReady(), "first to 2 at 1-1: plays on")
bot.match = {}; tick(); bot.outcome = "draw"; C.gameOver(bot); bot.match = nil; tick(); ok(bot.inRoom and C.mayReady(), "a draw counts for nobody")
bot.match = {}; tick(); bot.outcome = "won"; C.gameOver(bot); bot.match = nil
ok(bot.inRoom and not C.mayReady(), "after the deciding game: stays (linger), no ready"); for i = 1, 6 do tick() end; ok(not bot.inRoom, "left after the linger")
tick()
local ev = events(); local types = {}; for _, e in ipairs(ev) do types[#types+1] = e.type .. (e.res or "") end
ok(table.concat(types, ",") == "accepted,start,gameW,start,gameU,start,gameL,start,gameD,start,gameW", "events: " .. table.concat(types, ","))
ok(ev[#ev].seq == #ev, "seq numbered 1.." .. #ev)
ok(tick() == "offline", "after a set: a fresh process for the next one")
package.loaded["bot.customMode"] = nil; C = require("bot.customMode")   -- (as the workflow starts it again)
-- next: Kai's turn; Kai leaves early
cmd({ online = true, next = "Kai", serve = { name = "Kai", settings = {}, games = 5, played = 0, phase = "turn" } }); ok(tick() == "offline", "next is Kai: log in again as CPU_vs_Kai"); bot.name = "CPU_vs_Kai"; tick(); ok(bot.acceptMatch("Kai") and not bot.acceptMatch("MakoGold"), "next player Kai")
bot.inRoom = true; bot.players = { { name = "CPU_BRAMP_CUSTOM" }, { name = "Kai" } }; tick(); ok(bot.level == 10, "no level setting: level 10")
cmd({ online = true, next = "Kai", serve = { name = "Kai", settings = {}, games = 5, played = 0, phase = "playing" } }); tick()
bot.inRoom = false; tick(); ev = events(); ok(ev[#ev].type == "left" and ev[#ev].name == "Kai", "Kai left the room: left event")
-- a set resumed after a restart carries on from its score: Kai at 2-1 in a first to 3
cmd({ online = true, next = "Kai", serve = { name = "Kai", settings = {}, games = 3, played = 3, pw = 2, bw = 1, phase = "turn" } }); tick()
bot.inRoom = true; bot.players = { { name = "CPU_vs_Kai" }, { name = "Kai" } }; tick(); ok(C.mayReady(), "resumed at 2-1: may ready")
bot.match = {}; tick(); bot.outcome = "won"; C.gameOver(bot); bot.match = nil; tick(); ok(C.mayReady(), "2-2: plays on")
bot.match = {}; tick(); bot.outcome = "lost"; C.gameOver(bot); bot.match = nil; ok(not C.mayReady(), "3-2: Kai won the first to 3")
for i = 1, 12 do tick() end; ok(not bot.inRoom, "left after the linger")
cmd({ online = false, serve = nil }); ok(tick() == "offline", "queue empty: offline")
cmd({ online = false, retire = true }); ok(tick() == "exit", "retired: exit")
package.loaded["bot.customMode"] = nil; C = require("bot.customMode"); cmd({ online = true, serve = nil }); ok(tick() == nil and not bot.acceptMatch("Kai") and not bot.acceptMatch("MakoGold"), "online, nobody at front: accept nobody")
