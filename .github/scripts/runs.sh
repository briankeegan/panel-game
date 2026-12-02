# THE ONE WAY the bot workflow asks GitHub which runs exist (source it: . "$GITHUB_WORKSPACE/.github/scripts/runs.sh").
#
# Three ways of asking went wrong on 2026-12-02 (a GitHub Actions outage) and before it:
#   - a filtered list (?status=... or ?event=...) lags: it left a new bot's run out for hours, so the deploy never found it;
#   - "not completed" is not "running": a run GitHub left queued (and would not cancel) counted as a bot in the lobby for hours;
#   - the newest 50-60 runs of EVERY workflow: on a busy day a live bot's run fell out of that window, and a second bot was started.
# So: this workflow's runs only, unfiltered, paged back over a time window (a bot run lasts at most 6 hours), and one meaning
# of "a bot is up" for every check.
#
# wf_runs_json [HOURS]  {"workflow_runs":[...]}: this workflow's runs made in the last HOURS (default 7), newest first.
#                       Fails (non-zero) when the first page cannot be read, so a caller never takes "no answer" for "no runs".
# wf_runs [HOURS]       the same, one run a line: id <TAB> status <TAB> created_at <TAB> display_title <TAB> updated_at
#                       ($4 is the title, as the older listings had it)
# RUN_ALIVE             a jq condition: the run is a bot that is up, or about to be -- in progress, or not finished and touched by
#                       GitHub in the last 30 minutes (a bot re-run onto a fast runner waits queued for a minute or two; a run
#                       stuck in the queue for hours is not a bot).

WF_FILE=${WF_FILE:-bot-prod-smoke-test.yml}

wf_runs_json() {
  local hours=${1:-7} repo=${GITHUB_REPOSITORY:?} cut p page all="" last
  cut=$(date -u -d "-$hours hours" +%Y-%m-%dT%H:%M:%SZ)
  for p in 1 2 3 4 5 6 7 8 9 10; do
    page=$(gh api "repos/$repo/actions/workflows/$WF_FILE/runs?per_page=100&page=$p" \
             --jq '.workflow_runs[] | {id, status, created_at, updated_at, display_title} | tojson') || { [ "$p" -gt 1 ] || return 1; break; }
    [ -n "$page" ] || break
    all="$all$page"$'\n'
    last=$(printf '%s\n' "$page" | tail -n 1 | jq -r .created_at)
    [[ "$last" < "$cut" ]] && break
  done
  printf '%s' "$all" | jq -s --arg cut "$cut" '{workflow_runs: [.[] | select(.created_at >= $cut)] | unique_by(.id) | sort_by(.id) | reverse}'
}

wf_runs() {
  local j; j=$(wf_runs_json "${1:-7}") || return 1
  printf '%s' "$j" | jq -r '.workflow_runs[] | [.id, .status, .created_at, .display_title, .updated_at] | @tsv'
}

RUN_ALIVE='(.status == "in_progress" or (.status != "completed" and ((.updated_at | fromdateiso8601) > (now - 1800))))'
