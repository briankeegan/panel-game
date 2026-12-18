# Custom bot: plan and what was built

Started 2026-12-18. A place to keep the ideas so none are lost. Nothing here is built yet.

## The idea

Let players reserve a bot from the stats site and choose how it plays, for a set of games.

## Two bots

- **CPU_BRAMP_GM stays as it is.** Default settings, anyone can challenge it, its games count for the leaderboard,
  records and win rates.
- **One more bot, one account, for custom play.** It has a public queue on the site and plays only the player whose turn
  it is. Name still to pick (16 characters max), e.g. `CPU_BRAMP_CUSTOM` (exactly 16) or `CPU_BRAMP_GM_X`.

## The queue

1. A player enters their in-game name, their settings, and how many games (max 20) on the site. The queue is public.
2. At the front, the site says "your turn: challenge the bot within 30 s". The bot answers ONLY that name (the
   "only this player" mode, PA_ACCEPT_ONLY, already exists).
3. No challenge in 30 s: skipped, the next player gets 30 s.
4. The player plays their games (or their set), then the next player is up.
5. No proof of who someone is. The site can't prove it, and it isn't worth it: a fake entry wastes at most 30 s.
   Cheap guard: allow joining only with a name that is in the lobby right now (the bot already reports the lobby).

## Settings

- Read once, when the set starts, and fixed for the whole set. Never changed mid-game or mid-set.
- An edit made during a set applies to the player's next set only.
- WHAT can be chosen: still open (level? speed? play style? deeper?). This decides most of the bot-side work.

## Presets (saved settings)

A section (or tab) of the custom bot's page where a player picks, edits and keeps their settings.

**Two kinds**
- **Built-in presets**, read-only: "Ranmaru default" (what CPU_BRAMP_GM plays), and more later as we find ones that
  work. Anyone can start from one; nobody can change or delete one.
- **My presets**: a player's own, saved in their browser (localStorage). No account, no login.

**What a player can do**
- **Pick** a preset: the settings form fills in with it.
- **Edit** the form. A marker shows "unsaved changes" until they save or undo.
- **Save**: overwrites the preset they started from, if it is one of theirs.
- **Save as new**: asks for a name; a name already used asks "replace it?".
- **Rename**, **duplicate**, **delete** their own presets. Delete asks to confirm. Built-ins show none of these.
- **Undo changes**: back to the preset as last saved.
- **Reset to Ranmaru default**: the form goes back to the default settings (their saved presets are untouched).
- **Set as my default**: the preset the form opens with next time. Without one, it opens on Ranmaru default.
- **Join the queue** with whatever the form shows now (saved or not).

**Cases to handle**
- **Stored in the browser only**: a different phone/computer, or cleared site data, has none of them. So each preset
  gets **share/export** (a link or a short text with the settings in it) and **import** (open the link, or paste).
  That also lets players swap presets with each other.
- Not synced through the server by name: with no proof of who someone is, anyone could overwrite "Mako's" presets.
- **The settings change over time** (a knob added or removed): a saved preset keeps what still exists, fills anything
  new with the default, drops what no longer exists, and says so once ("2 settings were updated").
- **Bad values** (an edited link, an old preset): each setting is clamped to its allowed range before it is used.
- **The queue takes a copy** of the settings when you join, not a link to the preset: editing or deleting the preset
  afterwards does not change your entry. You can still edit your entry until your turn starts; it locks then.
- **Taking anyone's settings:** every custom game's replay (see below) carries the settings it was played with.
  "Use these settings" on any replay loads them into the form, to play with or save as one of your presets.

## The custom page

- Its own page, like the chaos bot's: the same stats page as a separate set, at its own address (`/custom/`, data in
  `data/custom/`). Not mixed into CPU_BRAMP_GM's page, leaderboard, records or win rates.
- It holds: the queue, the presets section, and the custom games with their replays.
- Every custom replay shows the settings it was played with, with **Use these settings** (see Presets).

## Communication: site <-> bot

- The bot runs on a GitHub Actions runner: nothing can connect INTO it. It can only reach out.
- So both meet at a small **Cloudflare Worker** (the site is already on Cloudflare; the workflow already has a
  Cloudflare key). It holds the queue and the settings.
- The bot keeps a live connection to it (or checks every few seconds) and reports back: challenge accepted, game over,
  score, set over. The bot is the referee; the Worker moves the queue; the site shows it live.
- This could also replace the GitHub status file the live line reads today (30-75 s behind, GitHub rate limits).
- To start a bot from the site, the Worker can start the GitHub workflow with a key that can do nothing else.
- Fits Cloudflare's free tier at this size.
- Rejected: writing through GitHub directly (a key can't sit in a public page, so it needs a Worker anyway, and is
  slower and rate-limited); signalling through the game itself (e.g. the challenger's level: too little to say).

## Starting a bot on request (considered)

- Cold start: 3-15 min (a new runner, re-run until it is a Xeon 6975P-C, ~1 in 7 tries, then build Gambit).
- Staged: keep one spare built and waiting logged out (as a deploy's new bot waits today): it logs in in ~10 s,
  and a new spare starts building behind it.
- Limits: ~20 jobs at once on GitHub; every bot needs a whole 6975P-C runner; a cap of 2-3 at once makes sense.
- No new account per player: a few spare accounts renamed at login (the deploy already renames accounts), or just the
  one custom account with the queue (the current plan).

## Decisions so far (everything but the settings)

**The bot**
1. Name: `CPU_BRAMP_CUSTOM` (16 characters, the limit).
2. **Staged, not in the lobby.** It is always built and ready on a Xeon 6975P-C runner, logged OUT, out of the lobby.
   It logs in (a few seconds) only when someone is in the queue, and logs out again when the queue is empty (after the
   last set, plus a short grace). Same runner rule and handover as CPU_BRAMP_GM.
3. Restarts never cut a set: a run is capped at a few hours, so a new staged bot takes over between sets. The queue lives
   in the Worker, so it survives restarts.

**The queue**
4. Join with in-game name, games (1-20), settings. One entry per name; queue capped at 20.
5. Your turn: 1 minute to challenge. No challenge: skipped, out of the queue (rejoin at the back).
6. Mid-set: leaving, or 2 min without starting the next game, ends your set; next player up.
7. While the front player has their 30 s, everyone else's challenges are ignored.
8. Empty queue: the bot is not in the lobby at all (see 2). The page says "queue empty: join to play".
9. Only finished games count toward your number; a game the server aborts or cuts short does not.

**The page (`/custom/`)**
10. Live queue: who is playing now and the score, who is next, a countdown. Read from the Worker every few seconds.
11. Anyone can remove an entry (there are no accounts); every removal is shown publicly.
12. Privacy as on the main page: a player who hides their name in the game is hidden here too.

**Behind the scenes**
13. The Worker holds the queue and the current set, answers the page and the bot, and rate-limits joins.
14. The bot is the referee (challenge accepted, each game result, set over); the Worker moves the queue.
15. Data: its own set, `data/custom/`, on the same pipeline as today, each game with the settings it was played with.

**Build order**
1. The Worker and the queue, and the custom bot (staged, logs in on demand) with one fixed setting.
2. The `/custom/` page: queue and replays.
3. Presets.
4. The real settings (with the other agent).

## Scenarios and what the page shows

**A queue entry, start to finish** (each state is what the page shows on that player's row)
- **Waiting**: "#3 in line, about 12 min" (games left ahead of you x the average game length).
- **Getting the bot ready**: the first player in an empty queue: the staged bot logs in (a few seconds). Their minute
  starts only once it is in the lobby. If no bot is staged yet (it is still finding a 6975P-C), "the bot is starting,
  about N min" and nobody's minute runs.
- **Your turn**: "Challenge CPU_BRAMP_CUSTOM now: 0:47" counting down from 1:00. The tab title flashes "Your turn!" so
  a player in another tab notices.
- **Playing**: "Mako 3-1, game 5 of 10".
- **Done**: final score, then the row leaves the queue; the games are in the game list with their replays.

**How an entry can end early** (shown in a "Recent" list on the page for about an hour, never in the game list)
- **No-show**: "Mako did not challenge in time" -- out of the queue; can rejoin at the back.
- **Left early**: left the room, or 2 minutes without starting the next game: "Mako stopped after 3 of 10 (2-1)".
  The games played stay in the game list.
- **Removed**: anyone can remove an entry: "Mako's entry was removed by a visitor".
- **The bot went down mid-set** (crash, runner lost): "the bot is restarting"; the player keeps the front of the queue
  with the games they had left, and the staged bot takes over.

**Other cases**
- **Challenge before your turn**: ignored. (Nothing the bot can say back in the game; the page shows whose turn it is.)
- **Not in the lobby when your turn comes**: you still get the full minute.
- **Name not in the lobby when joining**: a warning ("Mako is not in the lobby right now"), not a block.
- **The same name twice**: blocked; the existing entry can be edited until that player's turn starts.
- **Disconnect mid-game**: a game the server aborts or cuts short does not count; come back within 2 minutes and the
  set goes on.
- **Last set over, queue empty**: after a 2-minute grace the bot logs out. Page: "queue empty: join to play".
- **The Worker is down**: the page says "queue unavailable"; the bot finishes the set in progress, then logs out.
- **Two people press Join at once**: the Worker handles one request at a time, so the order is always clear.
- **Closing the page**: changes nothing; the queue is on the server, not in the browser.

## Open questions

1. The settings players can choose (last; needs the other agent).

## As built (2026-12-18)

- **Live:** page `https://ranmaru-stats.pages.dev/custom/`, queue `https://bramp-custom-queue.bramp-games.workers.dev`
  (`worker/custom-queue`, a Durable Object). Workflow modes: `custom-worker` deploys the queue; `custom-live` runs the bot
  (titled `custom · panelattack.com:49569 · CPU_BRAMP_CUSTOM`). Each run starts its successor 30 min before its hours end.
- **Lobby name:** `CPU_vs_` + the player's name (letters, digits, _), cut to 9 characters. The account stays one
  (`CPU_BRAMP_CUSTOM`'s saved id); the server renames it on login.
- **Joining:** only a player in the lobby (the name is picked from a list of who is there). Rude names are refused.
- **A set is first to N wins** (FT1 to FT20; the API field is still `games`). A draw counts for nobody. If the bot goes down
  mid-set, the player keeps the front of the queue and the score. After the deciding game the bot stays 10 s, then leaves.
- **Bot key:** derived, `sha256("custom-queue:" + CLOUDFLARE_API_TOKEN)` cut to 48, in both the deploy and the run.
- **Data:** `data/custom/` on stats-data, apart from the main stats. Each game keeps `cs` (settings) and `ft` (first to).
  privacy.py treats `CPU_vs_` folders as the bot's. The page shows games, replays and each set's settings (with "Use
  settings"); no win rates, versions or opponent tables.
- **UI:** nothing appears or disappears; controls are greyed out with a reason. Presets: built-in "Ranmaru" plus the
  player's own (saved in the browser).
- **Your entry is yours:** joining hands the browser a key (`tok`, kept in localStorage `cq.toks`); Update and Leave need it.
  Nobody can remove someone else's entry (a no-show loses the turn after its minute anyway).
- **Live:** CPU_BRAMP_GM's run posts who is on the server to the queue (`POST /bot/lobby`, from `dashboard/live_now.sh`, on a
  change and every 20 s). The page reads it with the queue every 3 s: the "In the lobby / Playing" line and the name list.
- **Deep links:** a finished set in Recent links to `#opp=<name>&set=<ms>`, which filters to that player and opens that set in
  Latest results; a queued name links to the player's games.
- **Switch:** Ranmaru / Custom bot tabs at the top of both pages; the custom page has a teal colour cast.
