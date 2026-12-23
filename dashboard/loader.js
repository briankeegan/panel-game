// Stand-in for the artifact "dash" object: loads data files and runs the page's onData callbacks when they arrive.
// THE DATA IS NOT PART OF THE PAGE: it lives at its own address (the data project, <project>-data.pages.dev), named in data-base.txt beside
// the page (a URL, else ignored: Pages answers a missing file with the page), so new games reach the page without the page being published again. No data-base.txt (a local copy): ./data.
// THE SET is the page's address: /chaos/ is the chaos bot's page, the site's root is Ranmaru's. Ranmaru's games are the data's top level,
// as they always were; another bot's sit in their own folder beside them (data/chaos/), so the two never mix. Both pages are one page.
(function () {
  const P = { ver: '', opp: '', minn: 10 }, fns = [], cache = {};
  const SET = ((/^\/([a-z0-9-]+)\/(?:index\.html)?$/.exec(location.pathname) || [])[1] || 'ranmaru');
  document.documentElement.classList.add('set-' + SET);   // (each set's colours: page.html, html.set-<name>; set before anything draws)
  // (where the data is, read again until it is read once: a failed read of data-base.txt used to fall back to data/ on the page's own
  // site, which answers with the page itself, and every list failed for the rest of the visit)
  let baseP = null;
  const readBase = () => fetch(SET === 'ranmaru' ? 'data-base.txt' : '../data-base.txt', { cache: 'no-store' }).then((r) => (r.ok ? r.text() : Promise.reject(new Error('data-base.txt ' + r.status))))
    .then((t) => (/^https:\/\/[^\s<]+$/.test(t.trim()) ? t.trim().replace(/\/?$/, '/') : (SET === 'ranmaru' ? 'data/' : '../data/')))
    .then((b) => (SET === 'ranmaru' ? b : b + SET + '/'));
  const getBase = () => (baseP = baseP || readBase().catch((e) => { baseP = null; throw e; }));
  const base = getBase().catch(() => (SET === 'ranmaru' ? 'data/' : '../data/'));
  const name = (id) => (id === 'games' || id === 'versions') ? id + '.json' : /^replay_H/.test(id) ? 'hid_' + id.slice(8) + '.bin' : id + '.json.gz';
  // THE OWNER'S HIDDEN GAMES (dashboard/privacy.py, keep_hidden): with ?debug=<private key> in the address, the games kept off the page are
  // decrypted here and shown with the rest (real name, account, replay). Without the key nothing changes: the files are unreadable.
  const DEBUG = new URLSearchParams(location.search).get('debug') || '';
  const OWNER = { x: 'ngKYJ65dLGUVJQsh44P4qSGliQsQs85jmm5z5UK5i_M', y: 'mFJ7mxOalF92Z6JvTfO9ktVU5IEdHk8WkusT0dGiFKY' };
  let ownerKey = null;
  const b64 = (t) => Uint8Array.from(atob(t), (c) => c.charCodeAt(0));
  async function unseal(blob) {
    const S = crypto.subtle;
    ownerKey = ownerKey || S.importKey('jwk', { kty: 'EC', crv: 'P-256', x: OWNER.x, y: OWNER.y, d: DEBUG, ext: true }, { name: 'ECDH', namedCurve: 'P-256' }, false, ['deriveBits']);
    const eph = await S.importKey('raw', b64(blob.e), { name: 'ECDH', namedCurve: 'P-256' }, false, []);
    const bits = await S.deriveBits({ name: 'ECDH', public: eph }, await ownerKey, 256);
    const hk = await S.importKey('raw', bits, 'HKDF', false, ['deriveKey']);
    const key = await S.deriveKey({ name: 'HKDF', hash: 'SHA-256', salt: new Uint8Array(32), info: new TextEncoder().encode('ranmaru-hidden-v1') }, hk, { name: 'AES-GCM', length: 256 }, false, ['decrypt']);
    return new Uint8Array(await S.decrypt({ name: 'AES-GCM', iv: b64(blob.i) }, key, b64(blob.c)));
  }
  async function hiddenRows(b) {
    try {
      const r = await fetch(b + 'hid.json', { cache: 'no-store' }); if (!r.ok) return [];
      const h = await r.json(), out = [];
      for (const x of (h.rows || [])) { try { const g = JSON.parse(new TextDecoder().decode(await unseal(x))); g.hid = 1; out.push(g); } catch (e) { /* (not ours to read) */ } }
      return out;
    } catch (e) { console.error(e); return []; }
  }
  const seen = {};   // the text each file had when last read: a re-read that finds the same text changes nothing
  // A FAILED FIRST READ IS TRIED AGAIN AT ONCE, quietly (1, 3, 6, 12, 20 s), before the page says it did not load: one dropped
  // request, or the data copy being replaced on Cloudflare (it is, after every game), no longer leaves the page saying so.
  const RETRY = [1000, 3000, 6000, 12000, 20000];
  async function load(id, again, tries) {
    tries = tries || 0;
    try {
      // (no-store: a game finished a minute ago is on the page at the next load, not after a cache expires. A re-read asks with the file's
      // ETag instead, no-cache: an unchanged file is a 304 and costs nothing)
      const b = await getBase(); window.__dataBase = b;
      const url = b + name(id), r = await fetch(url, { cache: again ? 'no-cache' : 'no-store' });
      if (again && !r.ok) return;   // (a failed re-read keeps what the page has)
      // a set with no games yet has no folder at all: its lists are empty, not an error (Ranmaru's data/ always exists)
      if (r.status === 404 && SET !== 'ranmaru' && (id === 'games' || id === 'versions')) { cache[id] = { status: 'ok', data: [] }; fns.forEach((f) => f()); return; }
      if (!r.ok) throw new Error(url + ' ' + r.status);
      let text;
      if (url.endsWith('.bin')) text = await new Response(new Blob([await unseal(await r.json())]).stream().pipeThrough(new DecompressionStream('gzip'))).text();
      else if (url.endsWith('.gz') && r.headers.get('content-encoding') !== 'gzip' && window.DecompressionStream) text = await new Response(r.body.pipeThrough(new DecompressionStream('gzip'))).text();
      else text = await r.text();
      if (again && text === seen[id]) return;
      let data = JSON.parse(text);
      // (?debug=<key>: the hidden games join the list, each in place of its anonymous row where that is still there)
      if (id === 'games' && DEBUG && Array.isArray(data)) { const hr = await hiddenRows(b); if (hr.length) { const at = new Set(hr.map((g) => g.at)); data = data.filter((g) => !(g.pv === 0 && at.has(g.at))).concat(hr).sort((x, y) => String(x.at).localeCompare(String(y.at))); } }
      // games against bots (any CPU_ name: the custom bot, other players' CPUs) belong on the custom page only -- never in Ranmaru's
      // stats, records or awards
      if (id === 'games' && SET !== 'custom' && Array.isArray(data)) data = data.filter((g) => !/^CPU_/i.test(String(g.opp || '')));
      seen[id] = text; cache[id] = { status: 'ok', data };
    } catch (e) {
      console.error(e); if (again) return;
      if (tries < RETRY.length) { cache[id] = { status: 'loading', data: [] }; setTimeout(() => load(id, false, tries + 1), RETRY[tries]); return; }
      cache[id] = { status: 'error', data: [] };
    }
    fns.forEach((f) => f());
  }
  window.dash = {
    colors: ['#2f6fe0', '#e08a2f', '#3fbf5a', '#b367e0', '#d9433f', '#3fc8d8', '#f0c33c', '#9aa4b8'],
    params: () => Object.assign({}, P),
    setParams: (o) => { Object.assign(P, o); fns.forEach((f) => f()); },
    resetParams: () => { Object.assign(P, { ver: '', opp: '', minn: 10 }); fns.forEach((f) => f()); },
    data: (id) => { if (!cache[id]) { cache[id] = { status: 'loading', data: [] }; load(id); } return cache[id]; },
    onData: (f) => { fns.push(f); f(); }, setLink() {},
    // read the page's lists again (games, versions): the page redraws only when one of them changed
    // (a list that failed to load is tried again too, as a fresh load: a page left empty by one failed read fills in when looked at again)
    refresh: () => Promise.all(['games', 'versions'].filter((id) => cache[id] && cache[id].status !== 'loading').map((id) => load(id, cache[id].status === 'ok'))),
    dataBase: () => getBase().catch(() => base),
    set: SET,
  };
  base.then((b) => { window.__dataBase = b; });   // (for the page's own links to a replay file)
})();
