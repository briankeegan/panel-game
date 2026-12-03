// Stand-in for the artifact "dash" object: loads data files and runs the page's onData callbacks when they arrive.
// THE DATA IS NOT PART OF THE PAGE: it lives at its own address (the data project, <project>-data.pages.dev), named in data-base.txt beside
// the page (a URL, else ignored: Pages answers a missing file with the page), so new games reach the page without the page being published again. No data-base.txt (a local copy): ./data.
// THE SET is the page's address: /chaos/ is the chaos bot's page, the site's root is Ranmaru's. Ranmaru's games are the data's top level,
// as they always were; another bot's sit in their own folder beside them (data/chaos/), so the two never mix. Both pages are one page.
(function () {
  const P = { ver: '', opp: '', minn: 10 }, fns = [], cache = {};
  const SET = ((/^\/([a-z0-9-]+)\/(?:index\.html)?$/.exec(location.pathname) || [])[1] || 'ranmaru');
  document.documentElement.classList.add('set-' + SET);   // (each set's colours: page.html, html.set-<name>; set before anything draws)
  const base = fetch(SET === 'ranmaru' ? 'data-base.txt' : '../data-base.txt', { cache: 'no-store' }).then((r) => (r.ok ? r.text() : '')).then((t) => (/^https:\/\/[^\s<]+$/.test(t.trim()) ? t.trim().replace(/\/?$/, '/') : (SET === 'ranmaru' ? 'data/' : '../data/'))).catch(() => (SET === 'ranmaru' ? 'data/' : '../data/'))
    .then((b) => (SET === 'ranmaru' ? b : b + SET + '/'));
  const name = (id) => (id === 'games' || id === 'versions') ? id + '.json' : id + '.json.gz';
  const seen = {};   // the text each file had when last read: a re-read that finds the same text changes nothing
  async function load(id, again) {
    try {
      // (no-store: a game finished a minute ago is on the page at the next load, not after a cache expires. A re-read asks with the file's
      // ETag instead, no-cache: an unchanged file is a 304 and costs nothing)
      const url = (await base) + name(id), r = await fetch(url, { cache: again ? 'no-cache' : 'no-store' });
      if (again && !r.ok) return;   // (a failed re-read keeps what the page has)
      // a set with no games yet has no folder at all: its lists are empty, not an error (Ranmaru's data/ always exists)
      if (r.status === 404 && SET !== 'ranmaru' && (id === 'games' || id === 'versions')) { cache[id] = { status: 'ok', data: [] }; fns.forEach((f) => f()); return; }
      if (!r.ok) throw new Error(url + ' ' + r.status);
      let text;
      if (url.endsWith('.gz') && r.headers.get('content-encoding') !== 'gzip' && window.DecompressionStream) text = await new Response(r.body.pipeThrough(new DecompressionStream('gzip'))).text();
      else text = await r.text();
      if (again && text === seen[id]) return;
      seen[id] = text; cache[id] = { status: 'ok', data: JSON.parse(text) };
    } catch (e) { console.error(e); if (again) return; cache[id] = { status: 'error', data: [] }; }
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
    dataBase: () => base,
    set: SET,
  };
  base.then((b) => { window.__dataBase = b; });   // (for the page's own links to a replay file)
})();
