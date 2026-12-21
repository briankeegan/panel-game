// THE CUSTOM BOT'S QUEUE (docs/CUSTOM_BOT_PLAN.md). One Durable Object holds everything: the queue, the set being played,
// the recent endings (no-shows, early stops), and the custom bot's last word. The page reads and writes it through /api/*;
// the bot (through bot/custom_link.sh) through /bot/*, with the shared key (the Worker secret BOT_KEY).
//
// A player joins with their in-game name, their settings (settings.json) and a set length N: first to N wins (FT5, FT10; the field is
// still called games). At the front, the bot (logged in) gives them a minute to challenge; it answers only that name. When either side
// reaches N wins the set is over and the next player is up. A draw counts for nobody.
// Nothing here proves who anyone is: a fake entry costs the queue at most a minute.

import GAMBIT from '../gambit/settings.json';     // Gambit's settings: copied from GameCreator main at each deploy (the truth)
import GPRESETS from '../presets.json';     // the presets (ours: GameCreator no longer keeps them)
import UI from '../ui.json';                        // the page's words and layout for them, and the queue's own additions (level, presets)

// THE SETTINGS: the queue's own Level (the bot sets it; Gambit has none) and every one of Gambit's. A player's settings are kept as
// only what differs from Ranmaru's (the defaults): a short list, and what Gambit itself wants (custom_words.js fills the rest).
const LIST = [UI.level, ...GAMBIT.settings];
const BYKEY = Object.fromEntries(LIST.map((o) => [o.key, o]));
let PRESETS = GPRESETS.presets.map((q) => ({ ...q, settings: settingsSafe(q.settings) }));   // (the copy built in, until GitHub's is read)
// THE BOT'S NAME FOR AN UNCHANGED BUILT-IN PRESET: CPU_ and the preset's name (CPU_Turtle, CPU_ComboSpammer), nothing after it -- it
// challenges only the player whose turn it is anyway. Any change (or a player's own preset): CPU_vs_<player>, as before.
const plain = (st) => { const o = {}; for (const [k, v] of Object.entries(st || {})) { const d = BYKEY[k]; if (k !== 'level' && d && v !== d.default) o[k] = v; } return o; };
const sameSet = (a, b) => { const x = plain(a), y = plain(b), kx = Object.keys(x); return kx.length === Object.keys(y).length && kx.every((k) => x[k] === y[k]); };
const presetName = (st) => { const p = PRESETS.find((q) => sameSet(q.settings, st)); return p ? ('CPU_' + p.label.split(/\s+/).map((w) => w.charAt(0).toUpperCase() + w.slice(1)).join('').replace(/[^A-Za-z0-9_]/g, '')).slice(0, 16) : null; };
// (the page asks for the whole description only when this changes: the state it reads every 3 s carries just this)
let VERSION, SCHEMA, SCHEMA_BODY;
function useSchema() {
  const t = JSON.stringify([LIST, PRESETS, UI]); let h = 5381; for (let i = 0; i < t.length; i++) h = ((h * 33) ^ t.charCodeAt(i)) >>> 0;
  VERSION = h.toString(36); SCHEMA = { version: VERSION, settings: LIST, presets: PRESETS, ui: UI }; SCHEMA_BODY = JSON.stringify(SCHEMA);
}
useSchema();
// THE PRESETS LIVE IN GITHUB: worker/custom-queue/presets.json on bramp/multi-player. Only the queue (the one Durable Object) reads
// it, once a minute, and keeps the last good read in its storage, so every request gets the same presets (Cloudflare runs many
// copies of the stateless part; some could not read GitHub and served the presets built in at deploy). A preset that does not fit
// the settings keeps only what fits. /api/settings says where its presets came from (presetsFrom).
const PRESETS_URL = 'https://raw.githubusercontent.com/briankeegan/panel-game/bramp/multi-player/worker/custom-queue/presets.json';
let presetsAt = 0, presetsP = null, presetsFrom = 'built in at deploy', presetsLoaded = false;
const usePresets = (list) => { if (JSON.stringify(list) !== JSON.stringify(PRESETS)) { PRESETS = list; useSchema(); } };
async function freshPresets(storage) {
  if (!presetsLoaded) { presetsLoaded = true; try { const k = await storage.get('presets'); if (k && Array.isArray(k.list) && k.list.length) { usePresets(k.list); presetsFrom = k.from; } } catch (e) {} }
  if (Date.now() - presetsAt < 60_000) return;
  if (!presetsP) presetsP = (async () => {
    try {
      const r = await fetch(PRESETS_URL + '?t=' + Date.now(), { headers: { 'cache-control': 'no-cache' } });
      if (!r.ok) throw new Error('HTTP ' + r.status);
      const j = await r.json(); if (!j || !Array.isArray(j.presets) || !j.presets.length) throw new Error('no presets');
      const list = j.presets.filter((q) => q && typeof q.key === 'string' && typeof q.label === 'string')
        .map((q) => ({ ...q, settings: settingsSafe(q.settings) }));
      usePresets(list); presetsFrom = 'GitHub, read ' + new Date().toISOString();
      await storage.put('presets', { list, from: presetsFrom });
    } catch (e) { presetsFrom = presetsFrom.replace(/ \(last read failed.*$/, '') + ' (last read failed: ' + String(e && e.message || e).slice(0, 80) + ')'; }
    presetsAt = Date.now(); presetsP = null;
  })();
  await presetsP;
}
// (made once: the settings answer is the same until the next deploy, so it is served straight from here, cached, without the queue)

// (the times can be shortened for a test: the Worker variables TURN_MS, GRACE_MS, BOT_LOST_MS)
let TURN_MS = 60_000;            // a player's minute to challenge
let GRACE_MS = 120_000;          // the bot stays in the lobby this long after the queue empties
let BOT_LOST_MS = 90_000;        // no word from the bot this long: it is gone
const RECENT_MS = 3_600_000;     // "Recent" endings are shown for an hour
const MAX_QUEUE = 20, MAX_GAMES = 20;

// one value checked against its setting: the value, or an error a person can read
function valueOf(o, v) {
  if (o.type === 'int') {
    v = Number(v); if (!Number.isFinite(v)) throw new Error(o.label + ': a number.');
    v = Math.round(v); if (v < o.min || v > o.max) throw new Error(o.label + ': ' + o.min + ' to ' + o.max + '.');
    return v;
  }
  if (o.type === 'bool') { if (v === true || v === false) return v; throw new Error(o.label + ': on or off.'); }
  if (typeof v === 'boolean' && (o.options || []).some((x) => typeof x.value === 'number')) v = v ? 1 : 0;   // (an on/off that became a choice: 1/0)
  const c = (o.options || []).find((x) => String(x.value) === String(v)); if (!c) throw new Error(o.label + ': not one of the choices.');
  return c.value;
}
// A player's settings: every key checked (an error for a bad value), unknown keys dropped, and only what differs from the default kept
function settingsOf(given) {
  const out = {}, g = given && typeof given === 'object' ? given : {};
  for (const k of Object.keys(g)) { const o = BYKEY[k]; if (!o || g[k] === undefined || g[k] === null || g[k] === '') continue; const v = valueOf(o, g[k]); if (v !== o.default) out[k] = v; }
  if ((out.switch_min ?? BYKEY.switch_min?.default) > (out.switch_max ?? BYKEY.switch_max?.default)) throw new Error('Mix it up: the shortest stretch is longer than the longest.');
  return out;
}
// (an entry made before the list changed: what still fits is kept, never an error)
function settingsSafe(given) {
  const out = {}, g = given && typeof given === 'object' ? given : {};
  for (const k of Object.keys(g)) { const o = BYKEY[k]; if (!o) continue; try { const v = valueOf(o, g[k]); if (v !== o.default) out[k] = v; } catch (e) {} }
  return out;
}
const NAME = /^[A-Za-z0-9_]{1,16}$/;
// a queued name means an in-game name that is the same in any case, or (3 letters or more) holds it: "Mako" is MakoGold too
// (the bot answers challenges by the same rule: bot/customMode.lua M.matches)
const matches = (entry, name) => { const e = String(entry || '').toLowerCase(), n = String(name || '').toLowerCase(); return !!e && (n === e || (e.length >= 3 && n.includes(e))); };

// THE BOT'S NAME WHILE IT PLAYS SOMEONE: CPU_vs_ and their name (16 at most, the server's limit: 9 letters of it).
// The bot uses the same rule (bot/customMode.lua M.loginName); the page shows it so the player knows whom to challenge.
const botName = (entry) => 'CPU_vs_' + String(entry || '').replace(/[^A-Za-z0-9_]/g, '').slice(0, 9);

// NAMES NOBODY SHOULD SEE ON THE PAGE: a short list of slurs and obscenities, matched inside the name after undoing the usual
// letter swaps (0->o, 1->i, 3->e, 4->a, 5->s, 7->t, 8->b) and dropping _. A name holding one is refused.
const BAD = ['fuck', 'shit', 'cunt', 'bitch', 'nigg', 'faggot', 'retard', 'whore', 'slut', 'rapist', 'pussy', 'porn', 'nazi', 'hitler', 'kike',
  'chink', 'tranny', 'twat', 'wank', 'jizz', 'killyourself', 'pedo', 'molest', 'incest', 'kkk', 'asshole', 'motherf', 'penis', 'vagina'];
// (kept to words that are offensive wherever they appear: short ones like "cum" or "spic" sit inside ordinary names -- cucumber, spicy)
const squash = (n) => String(n || '').toLowerCase().replace(/_/g, '').replace(/[0134578]/g, (c) => ({ 0: 'o', 1: 'i', 3: 'e', 4: 'a', 5: 's', 7: 't', 8: 'b' }[c]));
const rude = (n) => { const a = squash(n), b = a.replace(/(.)\1+/g, '$1'); return BAD.some((w) => a.includes(w) || b.includes(w)); };

// WHO IS ON THE SERVER: CPU_BRAMP_GM is always in the lobby and lists everyone else (status/live-ranmaru.json, written by
// dashboard/live_now.sh); the custom bot lists them too while it is logged in. A name joins the queue only when someone by it is
// on the server now. (Read at most once a minute; when it cannot be read at all, nobody is turned away on its account.)
const LIVE = 'https://raw.githubusercontent.com/briankeegan/panel-game/bot-status/status/live-ranmaru.json';
let online = { at: 0, names: null };
// (newest: what CPU_BRAMP_GM sent straight here, /bot/lobby; the GitHub file is the fallback while that is not coming)
const AROUND_MS = 90_000;
let around = null;
const aroundNow = () => (around && Date.now() - around.at < AROUND_MS ? around : null);
async function onlineNames() {
  if (aroundNow()) return around.players.map((x) => x[0]);
  if (Date.now() - online.at < 60_000) return online.names;
  try {
    const r = await fetch(LIVE + '?t=' + Math.floor(Date.now() / 60_000), { cf: { cacheTtl: 30 } });
    const j = await r.json(), o = j && j.others, l = Array.isArray(o) ? o : (o && o.players) || [];
    // (an old list -- the bot between runs -- says nothing about now)
    online = { at: Date.now(), names: j && j.at && Date.now() / 1000 - j.at < 900 ? l.map((p) => String(p[0])) : null };
  } catch (e) { online = { at: Date.now(), names: null }; }
  return online.names;
}

// WHEN PEOPLE ARE ONLINE: once a minute, from what CPU_BRAMP_GM sends (/bot/lobby), how many people (no CPUs, no bots) are on the
// server and how many of them are playing, kept per UTC day in half-hour slots: [samples, sum of people, most people, sum playing].
// Counts only, never names. online-seed.json holds the same from the bot-status history before this ran; it fills slots once.
const ONLINE_SEED = 'https://raw.githubusercontent.com/briankeegan/panel-game/bramp/multi-player/worker/custom-queue/online-seed.json';
const NOT_PERSON = /^cpu_|_cpu$|(^|[_\- ])bot$|^bot[_\- ]/i;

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
  newestInst() { const now = Date.now(); return Object.keys(this.s.insts).filter((i) => now - this.s.insts[i].at < BOT_LOST_MS)
    .sort((a, b) => (b.length - a.length) || (b > a ? 1 : b < a ? -1 : 0))[0] || null; }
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
    if (s.cur && s.cur.phase === 'playing' && !this.botUp() && s.cur.stop) {
      // (a set stopped from the page whose bot went down: over, not carried on)
      this.note('left', s.cur.name, s.cur.name + ' was stopped at ' + s.cur.pw + '-' + s.cur.bw + ' in a first to ' + s.cur.games); s.cur = null;
    }
    if (s.cur && s.cur.phase === 'playing' && !this.botUp()) {
      // the bot went down mid-set: the player keeps the front of the queue, and the score so far (the set carries on from it)
      this.note('restart', s.cur.name, 'the bot is restarting: ' + s.cur.name + ' keeps the front of the queue at ' + s.cur.pw + '-' + s.cur.bw);
      const c = s.cur;
      s.queue.unshift({ name: c.name, settings: c.settings, games: c.games, joined: c.joined, pw: c.pw, bw: c.bw, played: c.played, tok: c.tok });
      s.cur = null;
    }
    // the next turn starts only with the bot in the lobby: a minute never runs while it is logging in
    if (!s.cur && s.queue.length && this.botUp() && s.bot.state === 'lobby') {
      const e = s.queue.shift();
      s.cur = { ...e, settings: settingsSafe(e.settings), played: e.played || 0, pw: e.pw || 0, bw: e.bw || 0, phase: 'turn', turnEnds: now + TURN_MS };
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
      now, schemaVersion: VERSION, queue: s.queue.map((e) => ({ name: e.name, settings: settingsSafe(e.settings), games: e.games, pw: e.pw || 0, bw: e.bw || 0, bot: presetName(e.settings) })),
      cur: s.cur && { name: s.cur.name, settings: s.cur.settings, games: s.cur.games, played: s.cur.played, pw: s.cur.pw, bw: s.cur.bw,
        phase: s.cur.phase, bot: presetName(s.cur.settings), turnLeft: s.cur.phase === 'turn' ? Math.max(0, s.cur.turnEnds - now) : null, gameStart: s.cur.gameStart || null, stop: !!s.cur.stop },
      recent: s.recent.filter((r) => now - r.t < RECENT_MS),
      bot: !this.botUp() ? 'offline' : s.bot.state,   // offline (staged or down) | starting | lobby | room | playing
      ready: Object.keys(s.insts).length > 0 && !!this.activeInst(),
      lobby: this.botUp() ? (s.bot.lobby || []) : [],
      botName: s.bot && this.botUp() && s.bot.name ? s.bot.name : null,   // the custom bot's name right now (CPU_vs_...)
      around: aroundNow() && { age: now - around.at, players: around.players, rooms: around.rooms, gm: around.gm },   // who is on the server (null: not known now)
    };
  }

  async sampleOnline(pl, b) {
    const now = Date.now(), m = Math.floor(now / (Number(this.env.ONLINE_STEP_MS) || 60_000));
    if (this.lastMin === m) return;
    this.lastMin = m;
    const people = pl.filter((x) => !NOT_PERSON.test(x[0]));
    let n = people.length, playing = people.filter((x) => x[1] === 'playing').length;
    const opp = b && b.state === 'playing' && b.opp ? String(b.opp) : null;   // (GM's opponent, if the list missed them)
    if (opp && !NOT_PERSON.test(opp) && !people.some((x) => x[0] === opp)) { n++; playing++; }
    const d = new Date(now), key = 'on:' + d.toISOString().slice(0, 10), slot = d.getUTCHours() * 2 + (d.getUTCMinutes() >= 30 ? 1 : 0);
    const day = (await this.ctx.storage.get(key)) || Array(48).fill(null);
    const c = day[slot] || [0, 0, 0, 0];
    c[0]++; c[1] += n; c[2] = Math.max(c[2], n); c[3] += playing; day[slot] = c;
    // (the names, for the ?bots=true page: per slot, minutes seen; people only)
    const nk = 'nm:' + key.slice(3), nd = (await this.ctx.storage.get(nk)) || Array(48).fill(null), nm = nd[slot] || {};
    for (const x of people) nm[x[0]] = (nm[x[0]] || 0) + 1;
    if (opp && !NOT_PERSON.test(opp) && !people.some((x) => x[0] === opp)) nm[opp.slice(0, 24)] = (nm[opp.slice(0, 24)] || 0) + 1;
    nd[slot] = nm;
    await this.ctx.storage.put({ [key]: day, [nk]: nd }); this.onCache = null;
  }
  async onlineView(withNames) {
    if (this.onCache && Date.now() - this.onCache.at < 60_000) return withNames ? this.onCache.v : this.onCache.plain;
    const st = this.ctx.storage;
    if (!(await st.get('onSeeded'))) {
      try {
        const r = await fetch(ONLINE_SEED + '?t=' + Date.now());
        if (r.ok) {
          const j = await r.json();
          for (const [k, arr] of Object.entries((j && j.days) || {})) {
            if (!/^\d{4}-\d\d-\d\d$/.test(k) || !Array.isArray(arr)) continue;
            const cur = await st.get('on:' + k);
            await st.put('on:' + k, Array.from({ length: 48 }, (_, i) => (cur && cur[i]) || arr[i] || null));
            const na = j.names && j.names[k];
            if (Array.isArray(na)) { const cn = await st.get('nm:' + k); await st.put('nm:' + k, Array.from({ length: 48 }, (_, i) => (cn && cn[i]) || na[i] || null)); }
          }
          await st.put('onSeeded', 1);
        }
      } catch (e) {}
    }
    const days = {}, names = {};
    for (const [k, v] of await st.list({ prefix: 'on:' })) days[k.slice(3)] = v;
    for (const [k, v] of await st.list({ prefix: 'nm:' })) names[k.slice(3)] = v;
    const plain = { slotMinutes: 30, fields: ['samples', 'sum', 'most', 'sumPlaying'], days }, v = { ...plain, names };
    this.onCache = { at: Date.now(), v, plain };
    return withNames ? v : plain;
  }

  limited(ip) {   // joins and edits: 6 a minute from one address
    const now = Date.now(), l = (this.rl.get(ip) || []).filter((t) => now - t < 60_000);
    l.push(now); this.rl.set(ip, l); return l.length > 6;
  }

  async fetch(req) {
    const url = new URL(req.url), p = url.pathname;
    try { await freshPresets(this.ctx.storage); await this.load(); this.tick(); } catch (e) { return json({ error: 'state: ' + String(e && e.stack || e).slice(0, 500) }, 500); }
    let out;
    try {
      if (p === '/api/state' && req.method === 'GET') out = json(this.view());
      else if (p === '/api/online' && req.method === 'GET') out = json(await this.onlineView(url.searchParams.get('names') === '1'));
      else if (p === '/api/settings' && req.method === 'GET') out = json({ ...SCHEMA, presetsFrom });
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
    // ONLY WHOEVER JOINED changes or leaves an entry: joining hands that browser a key (tok), and edit and leave need it. Nobody
    // else can touch a place in the queue. (A name that never shows loses its turn after its minute anyway.)
    const mine = (e) => e && e.tok && typeof b.tok === 'string' && b.tok === e.tok;
    if (p === '/api/remove') {
      const i = s.queue.findIndex((e) => has(e.name));
      if (i >= 0) { if (!mine(s.queue[i])) return json({ error: 'Only the browser that joined as ' + name + ' can take it out of the queue.' }, 403);
        s.queue.splice(i, 1); this.note('removed', name, name + ' left the queue'); return json(this.view()); }
      if (s.cur && has(s.cur.name) && s.cur.phase === 'turn') { if (!mine(s.cur)) return json({ error: 'Only the browser that joined as ' + name + ' can take it out of the queue.' }, 403);
        this.note('removed', name, name + ' left the queue'); s.cur = null; return json(this.view()); }
      return json({ error: name + ' is not waiting in the queue.' }, 400);
    }
    // STOP A BOT'S SET (the ?bots=true page): the game being played finishes, then the set is over and the bot leaves. Only for a
    // CPU playing (a person stops by leaving the room), only by the browser that queued it.
    if (p === '/api/stop') {
      const c = s.cur;
      if (!c || !has(c.name) || c.phase !== 'playing') return json({ error: name + ' is not playing a set right now.' }, 400);
      if (!/^CPU_/i.test(c.name)) return json({ error: 'Only a bot\'s set can be stopped here.' }, 400);
      if (!mine(c)) return json({ error: 'Only the browser that queued ' + name + ' can stop its set.' }, 403);
      // now: end the game being played too (the bot leaves the room at once: the queue moved on under it)
      if (b.now) { this.note('left', c.name, c.name + '\'s set was ended at ' + c.pw + '-' + c.bw + ' in a first to ' + c.games); s.cur = null; return json(this.view()); }
      if (c.gameStart) c.stop = true;
      else { this.note('left', c.name, c.name + ' was stopped at ' + c.pw + '-' + c.bw + ' in a first to ' + c.games); s.cur = null; }
      return json(this.view());
    }
    if (this.limited(req.headers.get('cf-connecting-ip') || '?')) return json({ error: 'Too many tries: wait a minute.' }, 429);
    const games = Math.round(Number(b.games));
    if (!(games >= 1 && games <= MAX_GAMES)) return json({ error: 'A set is first to 1 to ' + MAX_GAMES + ' wins.' }, 400);
    const settings = settingsOf(b.settings);
    if (rude(name)) return json({ error: 'Pick another name.' }, 400);
    if (p === '/api/join') {
      if ((s.cur && has(s.cur.name)) || s.queue.some((e) => has(e.name))) return json({ error: name + ' is already in the queue.' }, 400);
      // only a player who is on the server now (the custom bot's lobby list, or CPU_BRAMP_GM's)
      // (the Worker variable ONLINE_CHECK=0 turns this off: the local test, which has no real lobby)
      const gm = this.env.ONLINE_CHECK === '0' ? null : await onlineNames(), mineL = this.env.ONLINE_CHECK === '0' ? [] : this.botUp() ? (s.bot.lobby || []) : [];
      if (gm || mineL.length) {
        const all = [...(gm || []), ...mineL];
        if (!all.some((n) => matches(name, n))) return json({ error: 'Nobody called ' + name + ' is in the lobby right now. Go to the Panel Attack lobby first, then join.' }, 400);
      }
      if (s.queue.length >= MAX_QUEUE) return json({ error: 'The queue is full (' + MAX_QUEUE + '). Try again soon.' }, 400);
      const tok = crypto.randomUUID();
      s.queue.push({ name, settings, games, joined: Date.now(), tok });
      const lobby = this.botUp() ? (s.bot.lobby || []) : null;
      return json({ ...this.view(), warn: null, tok });
    }
    if (p === '/api/edit') {
      const e = s.queue.find((x) => has(x.name));
      if (!e) return json({ error: name + ' is not waiting in the queue (an entry can be changed until its turn).' }, 400);
      // (next with nobody playing: the bot is starting with these settings now -- Gambit reads them once, as its process starts)
      if (s.queue[0] === e && !s.cur && this.botUp()) return json({ error: 'Your turn is starting: your settings are locked in.' }, 400);
      if (!mine(e)) return json({ error: 'Only the browser that joined as ' + name + ' can change its entry.' }, 403);
      if (games <= Math.max(e.pw || 0, e.bw || 0)) return json({ error: 'Your set is already at ' + (e.pw || 0) + '-' + (e.bw || 0) + ': pick a first to ' + (Math.max(e.pw || 0, e.bw || 0) + 1) + ' or more.' }, 400);
      e.settings = settings; e.games = games; return json(this.view());
    }
    return json({ error: 'not found' }, 404);
  }

  // The bot's side. Every couple of seconds: who it is (inst: its run), where it is (staged / lobby / room / playing), the
  // lobby's names, and what happened since last time (events). The answer: be online or not, retire or not, whom to serve.
  async botCall(p, req) {
    if (!this.env.BOT_KEY || req.headers.get('x-key') !== this.env.BOT_KEY) return json({ error: 'no' }, 403);
    if (p === '/bot/lobby') {
      // CPU_BRAMP_GM (always in the lobby) says who is on the server, every few seconds (dashboard/live_now.sh): the page's
      // "who's around" and the name list, and the check that a joining name is on the server. Kept in memory only (it is
      // sent again in seconds); stale after AROUND_MS.
      const b = await req.json().catch(() => ({})), o = b && b.others;
      const pl = (o && Array.isArray(o.players) ? o.players : []).slice(0, 80).map((x) => [String(x[0]).slice(0, 24), String(x[1] || '').slice(0, 16)]);
      const rm = (o && Array.isArray(o.rooms) ? o.rooms : []).slice(0, 30).map((r) => ({ names: (r.names || []).slice(0, 4).map(String), wins: Array.isArray(r.wins) ? r.wins.map(Number) : null, state: r.state ? String(r.state) : null, start: Number(r.start) || null }));
      const gmState = b.state === 'playing' ? 'playing' : 'lobby';
      // the sender is on the server too: list it (the ?bots=true page offers it as a player; plain pages hide CPUs anyway)
      if (!pl.some((x) => x[0] === 'CPU_BRAMP_GM')) pl.push(['CPU_BRAMP_GM', gmState]);
      around = { at: Date.now(), players: pl, rooms: rm, gm: gmState };
      await this.sampleOnline(pl, b);
      return json({ ok: true });
    }
    if (p !== '/bot/heartbeat') return json({ error: 'not found' }, 404);
    const s = this.s, b = await req.json().catch(() => ({})), now = Date.now(), inst = String(b.inst || '0');
    const me = s.insts[inst] = { ...(s.insts[inst] || { seen: 0 }), at: now };
    const active = this.activeInst() === inst;
    // events carry a number per instance (seq): one sent again (its answer was lost) is skipped, never counted twice.
    // An instance that is not serving has nothing to report; its events are dropped, its number still moves on.
    const evs = (Array.isArray(b.events) ? b.events : []).filter((ev) => Number(ev.seq) > me.seen).sort((x, y) => x.seq - y.seq);
    if (evs.length) me.seen = Number(evs[evs.length - 1].seq);
    if (active) {
      s.bot = { state: String(b.state || 'offline'), at: now, name: b.name ? String(b.name).slice(0, 16) : null, lobby: Array.isArray(b.lobby) ? b.lobby.slice(0, 80).map(String) : [] };
      for (const ev of evs) this.event(ev, inst);
      this.tick();
    }
    const busy = !!(s.cur || s.queue.length);
    return json({
      online: active && (busy || !!(s.idleSince && now - s.idleSince < GRACE_MS)),
      // whom the bot is for next (its name while logged in: CPU_vs_ + this): the player playing, else the front of the queue
      next: s.cur ? s.cur.name : (s.queue[0] ? s.queue[0].name : null),
      // (and their settings: the bot writes them before it logs in, so the process it starts for them plays them)
      nextSettings: s.cur ? s.cur.settings : (s.queue[0] ? settingsSafe(s.queue[0].settings) : null),
      // (its lobby name for them: CPU_<preset> for an unchanged built-in preset, else null -- the bot uses CPU_vs_<them>)
      nextName: s.cur ? presetName(s.cur.settings) : (s.queue[0] ? presetName(s.queue[0].settings) : null),
      seen: me.seen,                         // the last event taken: the bot drops everything up to it
      // an OLDER instance than the newest one up: finish what it is doing and leave. (Not "not the one serving": a newer run that
      // starts mid-set waits, staged, and takes over when the set ends -- it used to be told to retire and quit.)
      retire: inst !== this.newestInst(),
      serve: active && s.cur ? { name: s.cur.name, settings: s.cur.settings, games: s.cur.games, played: s.cur.played, pw: s.cur.pw, bw: s.cur.bw, phase: s.cur.phase, stop: !!s.cur.stop } : null,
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
      if (c.stop && c.pw < c.games && c.bw < c.games) { this.note('left', c.name, c.name + ' was stopped at ' + c.pw + '-' + c.bw + ' in a first to ' + c.games); s.cur = null; }
      else if (c.pw >= c.games || c.bw >= c.games) { this.note('done', c.name, c.name + (c.pw >= c.games ? ' won' : ' lost') + ' a first to ' + c.games + ', ' + c.pw + '-' + c.bw); s.cur = null; }
    } else if (ev.type === 'left' && c.phase === 'playing') {
      this.note('left', c.name, c.name + ' stopped at ' + c.pw + '-' + c.bw + ' in a first to ' + c.games); s.cur = null;
    }
  }
}
