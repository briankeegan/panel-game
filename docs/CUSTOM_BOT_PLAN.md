# Custom bot: plan (ideas, not built yet)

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

## History

- Custom games are kept separate: their own section/page, never in the main leaderboard, records or win rates.
- Reuse the page's game sets: the chaos bot's games already live apart at `/chaos/` (data in `data/chaos/`), so a
  custom set would be `data/custom/` and its own page section.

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

## Open questions

1. The custom bot's name.
2. Online all the time, or only when someone is queued (cleaner; 3-15 min to start cold)?
3. Empty queue: accept nobody, or anyone?
4. Games: a number of games (max 20), or first-to-N sets? Fixed or chosen within limits?
5. The settings players can choose.
6. Between turns: while the front of the queue hasn't challenged yet, are other challenges ignored?
