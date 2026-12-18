// THE CUSTOM BOT'S QUEUE (docs/CUSTOM_BOT_PLAN.md). One Durable Object holds everything: the queue, the set being played,
// the recent endings (no-shows, early stops), and the custom bot's last word. The page reads and writes it through /api/*;
// the bot (through bot/custom_link.sh) through /bot/*, with the shared key (the Worker secret BOT_KEY).
//
// A player joins with their in-game name, their settings (settings.json) and a number of games. At the front, the bot (logged in) gives them a
// minute to challenge; it answers only that name. Each finished game counts; when the number is played, the next player is up.
// Nothing here proves who anyone is: a fake entry costs the queue at most a minute.

import SCHEMA from '../settings.json';

// (the times can be shortened for a test: the Worker variables TURN_MS, GRACE_MS, BOT_LOST_MS)
let TURN_MS = 60_000;            // a player's minute to challenge
let GRACE_MS = 120_000;          // the bot stays in the lobby this long after the queue empties
let BOT_LOST_MS = 90_000;        // no word from the bot this long: it is gone
const RECENT_MS = 3_600_000;     // "Recent" endings are shown for an hour
const MAX_QUEUE = 20, MAX_GAMES = 20;

// A player's settings, checked against settings.json: every option there gets a value (its default when not given, an
// error when out of range), anything not there is dropped. Nothing below knows what an option means.
function settingsOf(given) {
  const out = {}, g = given && typeof given === 'object' ? given : {};
  for (const o of SCHEMA.settings) {
    let v = g[o.key];
    if (v === undefined || v === null || v === '') { out[o.key] = o.default; continue; }
    if (o.type === 'int') {
      v = Number(v);
      if (!Number.isFinite(v)) throw new Error(o.label + ': a number.');
      v = Math.round(v);
      if ((o.min != null && v < o.min) || (o.max != null && v > o.max)) throw new Error(o.label + ': ' + o.min + ' to ' + o.max + '.');
    } else if (o.type === 'bool') v = v === true || v === 'true' || v === 1 || v === '1';
    else if (o.type === 'choice') { if (!o.options.some((x) => String(x.value) === String(v))) throw new Error(o.label + ': not one of the choices.'); v = o.options.find((x) => String(x.value) === String(v)).value; }
    out[o.key] = v;
  }
  return out;
}
// (an entry made before settings.json changed: what still fits is kept, the rest takes its default, never an error)
function settingsSafe(given) {
  const g = { ...(given || {}) };
  for (const o of SCHEMA.settings) { try { settingsOf({ [o.key]: g[o.key] }); } catch (e) { delete g[o.key]; } }
  return settingsOf(g);
}
const NAME = /^[A-Za-z0-9_]{1,16}$/;
// a queued name means an in-game name that is the same in any case, or (3 letters or more) holds it: "Mako" is MakoGold too
// (the bot answers challenges by the same rule: bot/customMode.lua M.matches)
const matches = (entry, name) => { const e = String(entry || '').toLowerCase(), n = String(name || '').toLowerCase(); return !!e && (n === e || (e.length >= 3 && n.includes(e))); };

const json = (o, status = 200) => new Response(JSON.stringify(o), {
  status, headers: { 'content-type': 'application/json', 'access-control-allow-origin': '*', 'cache-control': 'no-store' } });

export default {
  async fetch(req, env) {
    if (req.method === 'OPTIONS') return new Response(null, { headers: {
      'access-control-allow-origin': '*', 'access-control-allow-methods': 'GET, POST', 'access-control-allow-headers': 'content-type, x-key' } });
    try {
      const id = env.QUEUE.idFromName('custom');
      return await env.QUEUE.get(id).fetch(req);
    } catch (e) { return json({ error: 'queue: ' + String(e && e.stack || e).slice(0, 500) }, 500); }
  },
};

export class Queue {
  constructor(ctx, env) {
    this.ctx = ctx; this.env = env; this.s = null; this.rl = new Map();
    TURN_MS = Number(env.TURN_MS) || TURN_MS; GRACE_MS = Number(env.GRACE_MS) || GRACE_MS; BOT_LOST_MS = Number(env.BOT_LOST_MS) || BOT_LOST_MS;
  }

  async load() {
    // (idleSince: when the queue last went empty; 1 = long ago, so a new, empty queue never calls the bot online for its grace)
    if (!this.s) this.s = (await this.ctx.storage.get('s')) || { queue: [], cur: null, recent: [], bot: null, insts: {}, idleSince: 1 };
    return this.s;
  }
  async save() { await this.ctx.storage.put('s', this.s); }
  note(kind, name, text) {
    const s = this.s; s.recent.unshift({ t: Date.now(), kind, name, text });
    s.recent = s.recent.filter((r) => Date.now() - r.t < RECENT_MS).slice(0, 30);
  }
  // THE BOT THAT SERVES THE QUEUE: the one playing a set keeps it until the set is over (a newer one waits, so a restart never
  // cuts a set); otherwise the newest instance heard from lately. Instances are runs (their run id: newer is bigger).
  activeInst() {
    const now = Date.now(), live = (i) => i && this.s.insts[i] && now - this.s.insts[i].at < BOT_LOST_MS;
    if (this.s.cur && this.s.cur.inst && live(this.s.cur.inst)) return this.s.cur.inst;
    const all = Object.keys(this.s.insts).filter(live);
    return all.sort((a, b) => (b.length - a.length) || (b > a ? 1 : b < a ? -1 : 0))[0] || null;
  }
  botUp() { const b = this.s.bot; return !!(b && Date.now() - b.at < BOT_LOST_MS); }

  // Moves everything on that time alone moves: a minute run out, the bot gone mid-set, the next turn.
  tick() {
    const s = this.s, now = Date.now();
    for (const [i, v] of Object.entries(s.insts)) if (now - v.at > 10 * 60_000) delete s.insts[i];
    // (a player's minute runs only while the bot is in the lobby to be challenged: a bot logging in or handing over pauses it)
    if (s.cur && s.cur.phase === 'turn' && !(this.botUp() && s.bot.state === 'lobby')) s.cur.turnEnds = now + TURN_MS;
    if (s.cur && s.cur.phase === 'turn' && s.cur.turnEnds && now > s.cur.turnEnds) {
      this.note('noshow', s.cur.name, s.cur.name + ' did not challenge in time');
      s.cur = null;
    }
    if (s.cur && s.cur.phase === 'playing' && !this.botUp()) {
      // the bot went down mid-set: the player keeps the front of the queue with the games they had left
      this.note('restart', s.cur.name, 'the bot is restarting: ' + s.cur.name + ' keeps the front of the queue');
      const left = s.cur.games - s.cur.played;
      if (left > 0) s.queue.unshift({ name: s.cur.name, settings: s.cur.settings, games: left, joined: s.cur.joined });
      s.cur = null;
    }
    // the next turn starts only with the bot in the lobby: a minute never runs while it is logging in
    if (!s.cur && s.queue.length && this.botUp() && s.bot.state === 'lobby') {
      const e = s.queue.shift();
      s.cur = { ...e, settings: settingsSafe(e.settings), played: 0, pw: 0, bw: 0, phase: 'turn', turnEnds: now + TURN_MS };
    }
    if (s.cur || s.queue.length) s.idleSince = 0; else if (!s.idleSince) s.idleSince = now;
  }
  async arm() {   // wake up for the next thing time alone will change
    const s = this.s, next = s.cur && s.cur.phase === 'turn' && s.cur.turnEnds ? s.cur.turnEnds + 200 : Date.now() + 30_000;
    await this.ctx.storage.setAlarm(next);
  }
  async alarm() { await this.load(); this.tick(); await this.save(); if (this.s.cur || this.s.queue.length) await this.arm(); }

  view() {   // what the page sees
    const s = this.s, now = Date.now();
    return {
      now, schema: SCHEMA, queue: s.queue.map((e) => ({ name: e.name, settings: e.settings, games: e.games })),
      cur: s.cur && { name: s.cur.name, settings: s.cur.settings, games: s.cur.games, played: s.cur.played, pw: s.cur.pw, bw: s.cur.bw,
        phase: s.cur.phase, turnLeft: s.cur.phase === 'turn' ? Math.max(0, s.cur.turnEnds - now) : null, gameStart: s.cur.gameStart || null },
      recent: s.recent.filter((r) => now - r.t < RECENT_MS),
      bot: !this.botUp() ? 'offline' : s.bot.state,   // offline (staged or down) | starting | lobby | room | playing
      ready: Object.keys(s.insts).length > 0 && !!this.activeInst(),
      lobby: this.botUp() ? (s.bot.lobby || []) : [],
    };
  }

  limited(ip) {   // joins and edits: 6 a minute from one address
    const now = Date.now(), l = (this.rl.get(ip) || []).filter((t) => now - t < 60_000);
    l.push(now); this.rl.set(ip, l); return l.length > 6;
  }

  async fetch(req) {
    const url = new URL(req.url), p = url.pathname;
    try { await this.load(); this.tick(); } catch (e) { return json({ error: 'state: ' + String(e && e.stack || e).slice(0, 500) }, 500); }
    let out;
    try {
      if (p === '/api/state' && req.method === 'GET') out = json(this.view());
      else if (p === '/api/settings' && req.method === 'GET') out = json(SCHEMA);
      else if (p.startsWith('/api/') && req.method === 'POST') out = await this.page(p, req);
      else if (p.startsWith('/bot/') && req.method === 'POST') out = await this.botCall(p, req);
      else out = json({ error: 'not found' }, 404);
    } catch (e) { out = json({ error: String(e && e.message || e) }, 400); }
    this.tick(); await this.save(); await this.arm();
    return out;
  }

  async page(p, req) {
    const s = this.s, b = await req.json().catch(() => ({}));
    const name = String(b.name || '').trim(), has = (n) => n.toLowerCase() === name.toLowerCase();
    if (!NAME.test(name)) return json({ error: 'A name is letters, digits and _ (16 at most).' }, 400);
    if (p === '/api/remove') {
      const i = s.queue.findIndex((e) => has(e.name));
      if (i >= 0) { s.queue.splice(i, 1); this.note('removed', name, name + "'s entry was removed by a visitor"); return json(this.view()); }
      if (s.cur && has(s.cur.name) && s.cur.phase === 'turn') { this.note('removed', name, name + "'s entry was removed by a visitor"); s.cur = null; return json(this.view()); }
      return json({ error: name + ' is not waiting in the queue.' }, 400);
    }
    if (this.limited(req.headers.get('cf-connecting-ip') || '?')) return json({ error: 'Too many tries: wait a minute.' }, 429);
    const games = Math.round(Number(b.games));
    if (!(games >= 1 && games <= MAX_GAMES)) return json({ error: '1 to ' + MAX_GAMES + ' games.' }, 400);
    const settings = settingsOf(b.settings);
    if (p === '/api/join') {
      if ((s.cur && has(s.cur.name)) || s.queue.some((e) => has(e.name))) return json({ error: name + ' is already in the queue.' }, 400);
      if (s.queue.length >= MAX_QUEUE) return json({ error: 'The queue is full (' + MAX_QUEUE + '). Try again soon.' }, 400);
      s.queue.push({ name, settings, games, joined: Date.now() });
      const lobby = this.botUp() ? (s.bot.lobby || []) : null;
      const seen = lobby && lobby.filter((n) => matches(name, n));
      const warn = lobby && !seen.length ? name + ' is not in the lobby right now.' : null;
      return json({ ...this.view(), warn });
    }
    if (p === '/api/edit') {
      const e = s.queue.find((x) => has(x.name));
      if (!e) return json({ error: name + ' is not waiting in the queue (an entry can be changed until its turn).' }, 400);
      e.settings = settings; e.games = games; return json(this.view());
    }
    return json({ error: 'not found' }, 404);
  }

  // The bot's side. Every couple of seconds: who it is (inst: its run), where it is (staged / lobby / room / playing), the
  // lobby's names, and what happened since last time (events). The answer: be online or not, retire or not, whom to serve.
  async botCall(p, req) {
    if (!this.env.BOT_KEY || req.headers.get('x-key') !== this.env.BOT_KEY) return json({ error: 'no' }, 403);
    if (p !== '/bot/heartbeat') return json({ error: 'not found' }, 404);
    const s = this.s, b = await req.json().catch(() => ({})), now = Date.now(), inst = String(b.inst || '0');
    const me = s.insts[inst] = { ...(s.insts[inst] || { seen: 0 }), at: now };
    const active = this.activeInst() === inst;
    // events carry a number per instance (seq): one sent again (its answer was lost) is skipped, never counted twice.
    // An instance that is not serving has nothing to report; its events are dropped, its number still moves on.
    const evs = (Array.isArray(b.events) ? b.events : []).filter((ev) => Number(ev.seq) > me.seen).sort((x, y) => x.seq - y.seq);
    if (evs.length) me.seen = Number(evs[evs.length - 1].seq);
    if (active) {
      s.bot = { state: String(b.state || 'offline'), at: now, lobby: Array.isArray(b.lobby) ? b.lobby.slice(0, 80).map(String) : [] };
      for (const ev of evs) this.event(ev, inst);
      this.tick();
    }
    const busy = !!(s.cur || s.queue.length);
    return json({
      online: active && (busy || !!(s.idleSince && now - s.idleSince < GRACE_MS)),
      seen: me.seen,                         // the last event taken: the bot drops everything up to it
      retire: !active,                       // an older instance: finish what it is doing and leave
      serve: active && s.cur ? { name: s.cur.name, settings: s.cur.settings, games: s.cur.games, played: s.cur.played, phase: s.cur.phase } : null,
    });
  }

  event(ev, inst) {
    const s = this.s, c = s.cur, same = c && String(ev.name || '').toLowerCase() === c.name.toLowerCase();
    if (!same) return;
    if (ev.type === 'accepted' && c.phase === 'turn') { c.phase = 'playing'; c.turnEnds = null; c.inst = inst; }
    else if (ev.type === 'start') c.gameStart = Date.now();
    else if (ev.type === 'game') {
      c.gameStart = null;
      if (ev.res === 'W') c.bw++; else if (ev.res === 'L') c.pw++;
      if (ev.res === 'W' || ev.res === 'L' || ev.res === 'D') c.played++;   // (a game cut short does not count)
      if (c.played >= c.games) { this.note('done', c.name, c.name + ' finished ' + c.games + (c.games === 1 ? ' game' : ' games') + ': ' + c.pw + '-' + c.bw); s.cur = null; }
    } else if (ev.type === 'left' && c.phase === 'playing') {
      this.note('left', c.name, c.name + ' stopped after ' + c.played + ' of ' + c.games + ' (' + c.pw + '-' + c.bw + ')'); s.cur = null;
    }
  }
}
