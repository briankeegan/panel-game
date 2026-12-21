// Scenario test for the queue: run `wrangler dev --port 8799` here with .dev.vars = BOT_KEY="testkey", ONLINE_CHECK="0", TURN_MS="3000", GRACE_MS="4000",
// BOT_LOST_MS="5000" (on a fresh .wrangler/), then `node test/queue.test.mjs`. Every line should say PASS.
const U = process.env.QUEUE_URL || 'http://127.0.0.1:8799', K = { 'content-type': 'application/json', 'x-key': 'testkey' };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let ipn = 0;
const post = async (p, b, h = { 'content-type': 'application/json', 'cf-connecting-ip': '10.0.0.' + (++ipn) }) => { const r = await fetch(U + p, { method: 'POST', headers: h, body: JSON.stringify(b) }); return [r.status, await r.json()]; };
const st = async () => (await fetch(U + '/api/state')).json();
let seq = { A: 0, B: 0 };
const hb = (inst, state, evs = []) => post('/bot/heartbeat', { inst, state, name: 'CPU_vs_x', lobby: ['Mako', 'Kai'], events: evs.map((e) => ({ ...e, seq: ++seq[inst === '100' ? 'A' : 'B'] })) }, K);
const ok = (c, m) => console.log((c ? 'PASS ' : 'FAIL ') + m);
let r, s;
// auth
r = await post('/bot/heartbeat', { inst: '100', state: 'staged' }); ok(r[0] === 403, 'bot call without key refused');
// validation
r = await post('/api/join', { name: 'bad name!', games: 3 }); ok(r[0] === 400, 'bad name refused: ' + r[1].error);
r = await post('/api/join', { name: 'Mako', games: 30 }); ok(r[0] === 400, 'games>20 refused: ' + r[1].error);
r = await post('/api/join', { name: 'Mako', games: 3, settings: { level: 12 } }); ok(r[0] === 400, 'level 12 refused: ' + r[1].error);
r = await post('/api/join', { name: 'Mako', games: 2, settings: { junk: 1, actions: 100 } }); const tM = r[1].tok; ok(r[0] === 200 && !('level' in r[1].queue[0].settings) && !('junk' in r[1].queue[0].settings), 'defaults not stored, unknown dropped');
r = await post('/api/join', { name: 'Fast1', games: 2, settings: { actions: 200 } }); ok(r[0] === 400, 'speed over 150 refused: ' + r[1].error);
r = await post('/api/join', { name: 'Fast2', games: 2, settings: { finish_aim_1: 'combo>=99' } }); ok(r[0] === 400, 'unknown attack refused: ' + r[1].error);
r = await fetch(U + '/api/settings').then((x) => x.json()); ok(r.settings.length > 100 && r.presets.some((p) => p.key === 'overkill') && r.presets.some((p) => p.key === 'reckless') && r.ui && r.version, 'settings: Gambit list + level, presets incl. Overkill, ui');
r = await fetch(U + '/api/state').then((x) => x.json()); ok(!r.schema && r.schemaVersion, 'state carries only the version');
r = await post('/api/join', { name: 'mako', games: 2 }); ok(r[0] === 400, 'same name (other case) refused');
r = await post('/api/join', { name: 'Ghost', games: 1, settings: { level: 5 } }); ok(r[0] === 200 && typeof r[1].tok === 'string' && !JSON.stringify(r[1].queue).includes(r[1].tok), 'join Ghost: a key for this browser, never shown to others'); const tG = r[1].tok;
r = await post('/api/edit', { name: 'Ghost', games: 4, settings: { level: 7 } }); ok(r[0] === 403, 'edit without the key refused');
r = await post('/api/remove', { name: 'Ghost' }); ok(r[0] === 403, 'nobody else can remove an entry');
r = await post('/api/edit', { name: 'Ghost', games: 4, settings: { level: 7 }, tok: tG }); ok(r[1].queue[1].games === 4 && r[1].queue[1].settings.level === 7, 'edit while waiting');
// bot staged: told to come online (queue non-empty); no turn while not in lobby
r = await hb('100', 'staged'); ok(r[1].online === true && r[1].serve === null, 'staged bot told to log in'); ok(r[1].next === 'Mako' && r[1].nextSettings && r[1].nextSettings.actions === 100, 'next player\'s settings sent ahead');
s = await st(); ok(!s.cur, 'no turn while the bot is not in the lobby');
r = await post('/api/edit', { name: 'Mako', games: 2, settings: { level: 9 }, tok: tM }); ok(r[0] === 400 && /locked/.test(r[1].error), 'next with the bot up: settings locked: ' + r[1].error);
r = await hb('100', 'lobby'); ok(r[1].serve && r[1].serve.name === 'Mako' && r[1].serve.phase === 'turn', 'turn starts once in lobby: Mako');
// accepted + games
r = await hb('100', 'room', [{ type: 'accepted', name: 'Mako' }]); ok(r[1].serve.phase === 'playing', 'accepted -> playing');
r = await hb('100', 'playing', [{ type: 'start', name: 'Mako' }]);
r = await hb('100', 'room', [{ type: 'game', name: 'Mako', res: 'W' }]); s = await st(); ok(s.cur.played === 1 && s.cur.bw === 1, 'game 1 counted (bot won)');
// duplicate resend of same seq
r = await post('/bot/heartbeat', { inst: '100', state: 'room', lobby: [], events: [{ seq: seq.A, type: 'game', name: 'Mako', res: 'W' }] }, K); s = await st(); ok(s.cur.played === 1, 'resent event not counted twice');
r = await hb('100', 'room', [{ type: 'game', name: 'Mako', res: 'U' }]); s = await st(); ok(s.cur.played === 1, 'cut-short game not counted');
// a newer instance appears mid-set: the serving one keeps it
r = await hb('200', 'staged'); ok(r[1].retire === false && r[1].online === false, 'newer bot waits, staged, while a set is on (not told to retire)');
r = await hb('100', 'room', [{ type: 'game', name: 'Mako', res: 'L' }]); s = await st(); ok(s.cur && s.cur.pw === 1 && s.cur.bw === 1, 'first to 2 at 1-1: not over');
r = await hb('100', 'room', [{ type: 'game', name: 'Mako', res: 'D' }]); s = await st(); ok(s.cur && s.cur.played === 3, 'a draw counts for nobody');
r = await hb('100', 'room', [{ type: 'game', name: 'Mako', res: 'L' }]); s = await st(); ok(!s.cur && s.recent[0].kind === 'done' && /won a first to 2, 2-1/.test(s.recent[0].text), 'set finished: ' + s.recent[0].text);
// now the newer instance takes over
r = await hb('100', 'lobby'); ok(r[1].retire === true, 'old bot told to retire after the set');
r = await hb('200', 'staged'); ok(r[1].online === true, 'new bot told to log in');
s = await st(); ok(!s.cur, 'Ghost turn waits until new bot is in lobby');
r = await hb('200', 'lobby'); ok(r[1].serve && r[1].serve.name === 'Ghost' && r[1].serve.settings.level === 7, 'Ghost turn, level 7');
// no-show
await sleep(3500); r = await hb('200', 'lobby'); s = await st(); ok(!s.cur && s.recent[0].kind === 'noshow', 'no-show: ' + s.recent[0].text);
// grace then offline
ok(r[1].online === true, 'still online during grace'); await sleep(4300); r = await hb('200', 'lobby'); ok(r[1].online === false, 'after grace: log out');
// bot lost mid-set
const tK = (await post('/api/join', { name: 'Kai', games: 3 }))[1].tok; await hb('200', 'lobby'); await hb('200', 'room', [{ type: 'accepted', name: 'Kai' }]); await hb('200', 'room', [{ type: 'game', name: 'Kai', res: 'L' }]);
await sleep(5500); s = await st(); ok(!s.cur && s.queue[0] && s.queue[0].name === 'Kai' && s.queue[0].games === 3 && s.queue[0].pw === 1 && s.queue[0].bw === 0, 'bot lost: Kai keeps front at 1-0 of a first to 3');
r = await post('/api/edit', { name: 'Kai', games: 1, tok: tK }); ok(r[0] === 400, 'cannot shorten below the score: ' + r[1].error);
r = await hb('200', 'lobby'); ok(r[1].serve && r[1].serve.pw === 1 && r[1].serve.bw === 0, 'resumed set serves the score 1-0');
// left early
await hb('200', 'lobby'); await hb('200', 'room', [{ type: 'accepted', name: 'Kai' }]); r = await hb('200', 'lobby', [{ type: 'left', name: 'Kai' }]); s = await st(); ok(!s.cur && s.recent[0].kind === 'left', 'left early: ' + s.recent[0].text);
// remove
const tZ = (await post('/api/join', { name: 'Zed', games: 1 }))[1].tok; const tY = (await post('/api/join', { name: 'Yan', games: 1 }))[1].tok; r = await post('/api/remove', { name: 'Yan', tok: tY }); ok(!r[1].queue.some((e) => e.name === 'Yan') && r[1].recent[0].kind === 'removed', 'remove waiting entry');
// event from a non-current name ignored
await hb('200', 'lobby'); r = await hb('200', 'room', [{ type: 'accepted', name: 'Intruder' }]); s = await st(); ok(s.cur && s.cur.name === 'Zed' && s.cur.phase === 'turn', 'challenge from someone else ignored');
// rate limit
let codes = []; for (let i = 0; i < 8; i++) codes.push((await post('/api/join', { name: 'R' + i, games: 1 }, { 'content-type': 'application/json', 'cf-connecting-ip': '9.9.9.9' }))[0]); ok(codes.includes(429), 'join rate limit: ' + codes.join(','));
// queue cap
r = await post('/api/join', { name: 'FuCk_y0u', games: 1 }); ok(r[0] === 400, 'rude name refused: ' + r[1].error);
r = await post('/api/join', { name: 'Hancock_spicy', games: 1 }); ok(r[0] === 200, 'ordinary name allowed');
s = await st(); let n = s.queue.length + 1; for (let i = 0; n < 21; i++, n++) await post('/api/join', { name: 'Q' + i, games: 1 });
r = await post('/api/join', { name: 'Overflow', games: 1 }); ok(r[0] === 400 && /full/.test(r[1].error), 'queue cap 20: ' + r[1].error);
r = await post('/api/remove', { name: 'Zed', tok: 'wrong' }); ok(r[0] === 403, 'wrong key refused');
r = await post('/api/remove', { name: 'Zed', tok: tZ }); ok(r[0] === 200 && !r[1].cur, 'remove the player whose minute is running');
r = await post('/api/edit', { name: 'NotThere', games: 1 }); ok(r[0] === 400, 'edit unknown refused');
r = await fetch(U + '/nope'); ok(r.status === 404, '404 for unknown path');
// who's around: CPU_BRAMP_GM sends the lobby straight here
r = await post('/bot/lobby', { state: 'lobby', others: { players: [['Mako', 'lobby'], ['CPU_JB_Gold', 'lobby']], rooms: [{ names: ['Serra', 'Kai'], wins: [2, 1], state: 'playing', start: 1 }] } }); ok(r[0] === 403, 'lobby without key refused');
r = await post('/bot/lobby', { state: 'lobby', others: { players: [['Mako', 'lobby']], rooms: [{ names: ['Serra', 'Kai'], wins: [2, 1], state: 'playing', start: 1 }] } }, K); ok(r[0] === 200, 'lobby taken');
s = await st(); ok(s.around && s.around.players[0][0] === 'Mako' && s.around.rooms[0].wins[0] === 2, 'state shows who is around');
// when people are online (.dev.vars ONLINE_STEP_MS="1": every call is a sample): people only (no CPUs, no bots), names only with ?names=1
{ const day = () => new Date().toISOString().slice(0, 10), slot = () => { const d = new Date(); return d.getUTCHours() * 2 + (d.getUTCMinutes() >= 30 ? 1 : 0); };
  const before = ((await fetch(U + '/api/online').then((x) => x.json())).days[day()] || [])[slot()] || [0, 0, 0, 0];
  await sleep(5);
  r = await post('/bot/lobby', { state: 'playing', opp: 'Zed', others: { players: [['Mako', 'lobby'], ['Kai', 'playing'], ['CPU_JB_Gold', 'lobby'], ['lobby_bot', 'lobby'], ['Ranmaru_p3_CPU', 'lobby']], rooms: [] } }, K);
  r = await fetch(U + '/api/online').then((x) => x.json());
  const c = r.days[day()][slot()];
  ok(c[0] - before[0] === 1 && c[1] - before[1] === 3 && c[2] >= 3 && c[3] - before[3] === 2, 'online: one sample, 3 people (GM\'s opponent Zed added), 2 playing, CPUs and bots left out: ' + JSON.stringify([before, c]));
  ok(!JSON.stringify(r).includes('Mako') && !r.names, 'online: no names on the plain page');
  r = await fetch(U + '/api/online?names=1').then((x) => x.json());
  const n = r.names[day()][slot()];
  ok(n && n.Mako >= 1 && n.Zed >= 1 && !n.CPU_JB_Gold && !n.lobby_bot && !n.Ranmaru_p3_CPU, 'online ?names=1: people by name, never CPUs or bots: ' + JSON.stringify(n)); }
