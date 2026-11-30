#!/usr/bin/env bash
# scripts/ci-watch.sh against a fake gh: green, red, stale head, moved head, pending -> green,
# no checks, timeout, not open, gh errors, bad arguments; --run mode, what is infra and what is
# not, the guards of the one automatic rerun, green only with every run ended well, failure
# excerpt and sanitized output.
set -uo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
script="$root/plugins/coordinator/scripts/ci-watch.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
pass=0; failn=0
ok() { pass=$((pass+1)); echo "PASS $1"; }
bad() { failn=$((failn+1)); echo "FAIL $1"; }

# Fake gh: `pr view` prints $F/view; `pr checks` prints the next of $F/checks.1, .2, ... (the
# last one repeats); a file content "ERR <text>" exits 1 with <text> on stderr.
cat >"$tmp/gh" <<'GH'
#!/usr/bin/env bash
F="$FAKE"
out() { local c; c="$(cat "$1")"; if [[ "$c" == ERR* ]]; then echo "${c#ERR }" >&2; exit 1; fi; printf '%s\n' "$c"; }
case "$1 $2" in
  "pr view") n=$(cat "$F/vn" 2>/dev/null || echo 0); n=$((n+1)); echo $n >"$F/vn"
             [[ -f "$F/view.$n" ]] && out "$F/view.$n" || out "$F/view" ;;
  "pr checks") n=$(cat "$F/n" 2>/dev/null || echo 0); n=$((n+1)); echo $n >"$F/n"
               [[ -f "$F/checks.$n" ]] && out "$F/checks.$n" || out "$(ls "$F"/checks.* | sort -t. -k2 -n | tail -1)" ;;
  "run view") case "$*" in
                *--log-failed*) echo "$*" >>"$F/log.calls"; cat "$F/log" 2>/dev/null; exit 0 ;;
                *--log*) echo "$*" >>"$F/log.calls"; cat "$F/fulllog" 2>/dev/null; exit 0 ;;
              esac
              d="$F/run$3"; n=$(cat "$d.n" 2>/dev/null || echo 0); n=$((n+1)); echo $n >"$d.n"
              [[ -f "$d.$n" ]] && out "$d.$n" || out "$(ls "$d".[0-9]* | sort -t. -k2 -n | tail -1)" ;;
  "api --paginate") echo "$*" >>"$F/api.calls"; out "$F/alljobs" ;;
  "run rerun") echo "$*" >>"$F/rerun.log"; [[ ! -f "$F/refuse" ]] || { cat "$F/refuse" >&2; exit 1; } ;;
esac
GH
chmod +x "$tmp/gh"
export COORDINATOR_GH="$tmp/gh" CI_WATCH_INTERVAL=0 CI_WATCH_DEADLINE=5 CI_WATCH_NOCHECKS=5
SHA=abcdef1234567890abcdef1234567890abcdef12
case_() { rm -rf "$tmp/f"; mkdir -p "$tmp/f"; export FAKE="$tmp/f"
  printf '{"state":"OPEN","headRefOid":"%s"}' "$SHA" >"$FAKE/view"; }
expect() { # name code needle -- args
  local name="$1" code="$2" needle="$3"; shift 4
  local o rc; o="$(bash "$script" "$@" 2>&1)"; rc=$?
  if [[ $rc -eq $code && "$o" == *"$needle"* ]]; then ok "$name"; else bad "$name (rc $rc: $o)"; fi; }
P='{"name":"%s","bucket":"%s","link":"https://ci/%s"}'
checks() { local i="$1"; shift; local s="[" sep=""; while [[ $# -gt 0 ]]; do s+="$sep$(printf "$P" "$1" "$2" "$1")"; sep=","; shift 2; done; echo "$s]" >"$FAKE/checks.$i"; }

case_; checks 1 lint pass test pass
expect "all checks pass -> green" 0 "o/r#7 abcdef1 green (2 checks" -- o/r 7 abcdef1
case_; checks 1 lint pending test pending; checks 2 lint pass test pending; checks 3 lint pass test skipping
expect "pending, then pass/skipping -> green" 0 "green (2 checks" -- o/r 7 "$SHA"
case_; checks 1 lint fail test pending
expect "first failure -> red at once, names the check" 1 "red: lint (1 still pending) https://ci/lint" -- o/r 7
case_; checks 1 lint cancel
expect "cancelled -> red" 1 "red: lint" -- o/r 7
case_; checks 1 lint pass
expect "reported sha is not the head -> stale-head" 3 "stale-head: head is abcdef1, reported 1234567" -- o/r 7 1234567
case_; checks 1 lint pending; printf '{"state":"OPEN","headRefOid":"9999999aaaa"}' >"$FAKE/view.2"; printf '{"state":"OPEN","headRefOid":"9999999aaaa"}' >"$FAKE/view.3"
expect "head moves while watching -> stale-head" 3 "stale-head: head is 9999999" -- o/r 7 abcdef1
case_; echo "ERR no checks reported on the 'x' branch" >"$FAKE/checks.1"; checks 2 ci pass
expect "no checks yet (queued runner), then green" 0 "green (1 checks" -- o/r 7
case_; echo "ERR no checks reported on the 'x' branch" >"$FAKE/checks.1"
CI_WATCH_INTERVAL=0.2 CI_WATCH_NOCHECKS=0.5 expect "never any check -> no-checks" 5 "no-checks after" -- o/r 7
case_; checks 1 lint pending
CI_WATCH_INTERVAL=0.2 CI_WATCH_DEADLINE=0.5 expect "still pending at the deadline -> timeout" 4 "timeout after 0m: pending lint" -- o/r 7
case_; printf '{"state":"MERGED","headRefOid":"%s"}' "$SHA" >"$FAKE/view"; checks 1 lint pass
expect "merged PR -> not open" 6 "merged (not open)" -- o/r 7
case_; echo "ERR HTTP 404: Not Found" >"$FAKE/view"; checks 1 lint pass
expect "gh fails three times -> error" 2 "error: HTTP 404: Not Found" -- o/r 7
case_; echo "ERR rate limit" >"$FAKE/checks.1"; checks 2 lint pass
expect "one gh hiccup is retried" 0 "green" -- o/r 7
expect "bad repo argument -> usage" 2 "Usage" -- notarepo 7
expect "bad sha argument -> usage" 2 "Usage" -- o/r 7 xyz


# Runs. jobj <name> <conclusion> <steps>: a job; step spec "number:name:conclusion" ("" =
# unfinished), separated by "|". runj <run id> <n> <status> <conclusion> <jobs> [attempt]
# [event] [head]: answer n of `gh run view <run id>`.
jobj() { python3 -I -c '
import json,sys
name,c,spec=sys.argv[1:4]
st=lambda x:"completed" if x else "in_progress"
steps=[]
for p in (spec.split("|") if spec else []):
    n,rest=p.split(":",1); nm,sc=rest.rsplit(":",1)
    steps.append({"number":int(n),"name":nm,"status":st(sc),"conclusion":sc})
print(json.dumps({"name":name.encode().decode("unicode_escape"),"databaseId":900,"status":st(c),"conclusion":c,"steps":steps}))' "$@"; }
runj() { printf '{"status":"%s","conclusion":"%s","jobs":[%s],"attempt":%s,"event":"%s","headSha":"%s"}' \
  "$3" "$4" "$([[ "${6:-1}" == 2 ]] && sed 's/"databaseId": 900/"databaseId": 901/g' <<<"$5" || echo "$5")" "${6:-1}" "${7:-pull_request}" "${8:-$SHA}" >"$FAKE/run$1.$2"; }
links() { # <n> <name> <bucket> <run id>...: checks linked to Actions runs
  local i="$1" s="[" sep=""; shift
  while [[ $# -gt 0 ]]; do s+="$sep{\"name\":\"$1\",\"bucket\":\"$2\",\"link\":\"https://github.com/o/r/actions/runs/$3/job/900\"}"; sep=","; shift 3; done
  echo "$s]" >"$FAKE/checks.$i"; }
reruns() { # <name> <count>
  local n=0; [[ ! -f "$FAKE/rerun.log" ]] || n="$(grep -c . "$FAKE/rerun.log")"
  [[ "$n" -eq "$2" ]] && ok "$1" || bad "$1 ($n reruns)"; }
S="1:Set up job:success|2:Setup node:success|3:Run tests"
JOK="$(jobj build success "$S:success|6:Post Setup node:success|7:Complete job:success")"
JSKIP="$(jobj deploy skipped "")"
JRUN="$(jobj build "" "$S:")"
JFAIL="$(jobj build failure "$S:failure|6:Post Setup node:success|7:Complete job:success")"
JPOST="$(jobj build failure "$S:success|6:Post Setup node:failure|7:Complete job:success")"
JCANC="$(jobj build cancelled "$S:success|6:Post Setup node:skipped|7:Complete job:success")"

# --run: green only with a success conclusion and a job that succeeded
case_; runj 55 1 in_progress "" "$JRUN"; runj 55 2 completed success "$JOK,$JSKIP"
expect "run: in progress, then success (one job skipped) -> green" 0 "o/r run 55 abcdef1 green" -- o/r --run 55
for c in skipped neutral action_required stale startup_failure ""; do
  case_; runj 55 1 completed "$c" "$JSKIP"
  expect "run: conclusion '$c' -> red" 1 "red: run conclusion ${c:-missing}" -- o/r --run 55
  case_; runj 55 1 completed "$c" "$JOK"
  expect "run: conclusion '$c' with a green job -> red" 1 "red: run conclusion ${c:-missing}" -- o/r --run 55
done
case_; runj 55 1 completed success "$JSKIP,$JSKIP"
expect "run: success with every job skipped -> red" 1 "red: no job ran" -- o/r --run 55
case_; runj 55 1 completed success ""
expect "run: success without jobs -> red" 1 "red: no job ran" -- o/r --run 55
for c in failure neutral action_required; do
  case_; runj 55 1 completed success "$JOK,$(jobj x $c "")"
  expect "run: success with a job that ended $c -> red" 1 "red: x / $c" -- o/r --run 55
done
case_; runj 55 1 completed success "$JOK,$JRUN"
CI_WATCH_DEADLINE=0.3 CI_WATCH_INTERVAL=0.1 expect "run: success with an unfinished job -> not green" 4 "timeout" -- o/r --run 55
case_; runj 55 1 completed failure "$JPOST,$JRUN"
expect "run: failure with an unfinished job -> red, not infra" 1 "red: failure with unfinished jobs" -- o/r --run 55
case_; runj 55 1 in_progress "" "$JPOST,$JRUN"; runj 55 2 completed failure "$JPOST,$JOK"
expect "run: an infra-looking job waits for the end of the run" 1 "red: build / Post Setup node [infra" -- o/r --run 55
case_; runj 55 1 in_progress "" "$JFAIL,$JRUN"
expect "run: real failure in a running run -> red at once" 1 "red: build / Run tests" -- o/r --run 55
case_; runj 55 1 in_progress "" "$JRUN"
CI_WATCH_INTERVAL=0.2 CI_WATCH_DEADLINE=0.5 expect "run: still running at the deadline -> timeout" 4 "run 55 abcdef1 timeout after 0m" -- o/r --run 55
case_; echo "ERR HTTP 404: Not Found" >"$FAKE/run55.1"
expect "run: gh fails -> error" 2 "error: HTTP 404" -- o/r --run 55
case_; echo '[]' >"$FAKE/run55.1"
expect "run: JSON of the wrong shape -> error, no traceback" 2 "error: []" -- o/r --run 55
case_; echo '{"status":"completed","conclusion":"failure","jobs":[7]}' >"$FAKE/run55.1"
expect "run: unexpected JSON inside -> error, no bare exit 1" 2 "o/r run 55 error: AttributeError" -- o/r --run 55
expect "run: bad id -> usage" 2 "Usage" -- o/r --run x
expect "run: extra argument -> usage" 2 "Usage" -- o/r --run 55 abcdef1

# --run never reruns, whatever the event
for e in pull_request workflow_dispatch push release; do
  case_; runj 55 1 completed failure "$JPOST" 1 $e
  expect "run: infra ($e) -> red, labelled, not rerun" 1 "red: build / Post Setup node [infra, not rerun: --run]" -- o/r --run 55
  reruns "run: no rerun call ($e)" 0
done

# What is infra: only what the step numbers prove
infra() { # <name> yes|no <job conclusion> <steps>
  case_; runj 55 1 completed "${5:-failure}" "$JOK,$(jobj build "$3" "$4")"
  local o; o="$(bash "$script" o/r --run 55 2>&1)"; local rc=$?
  if [[ $2 == yes ]]; then [[ $rc -eq 1 && "$o" == *"[infra"* ]]; else [[ $rc -eq 1 && "$o" == *" red: "* && "$o" != *"[infra"* ]]; fi \
    && ok "infra=$2: $1" || bad "infra=$2: $1 (rc $rc: $o)"; }
D="7:Complete job:success"
infra "post step failed" yes failure "$S:success|6:Post Setup node:failure|$D"
infra "post step cancelled (hung)" yes cancelled "$S:success|6:Post Setup node:cancelled|$D" cancelled
infra "post step timed out" yes timed_out "$S:success|6:Post Setup node:timed_out|$D"
infra "post step failed, runner gone before Complete job" yes failure "$S:success|6:Post Setup node:failure"
infra "cancelled after every step" yes cancelled "$S:success|6:Post Setup node:skipped|$D" cancelled
infra "cancelled after every step, no post steps" yes cancelled "$S:success|4:Complete job:success" cancelled
infra "failed test step" no failure "$S:failure|6:Post Setup node:success|$D"
infra "failed test step and failed post step" no failure "$S:failure|6:Post Setup node:failure|$D"
infra "skipped test step before a failed post step" no failure "$S:skipped|6:Post Setup node:failure|$D"
infra "timed out test step" no timed_out "$S:timed_out|6:Post Setup node:success|$D"
infra "timed out test step and failed post step" no failure "$S:timed_out|6:Post Setup node:failure|$D"
infra "cancelled test step" no cancelled "$S:cancelled|6:Post Setup node:success|$D" cancelled
infra "unfinished test step" no failure "$S:|6:Post Setup node:failure|$D"
infra "unfinished post step next to a failed one" no failure "1:Set up job:success|2:A:success|3:Setup node:success|5:Post Setup node:|6:Post A:failure|7:Complete job:success"
infra "post step with another conclusion" no failure "$S:success|6:Post Setup node:action_required|$D"
infra "workflow step named Post ..." no failure "1:Set up job:success|2:Setup node:success|3:Post Setup node:failure|4:Complete job:success"
infra "workflow step named Post ... after its namesake, with real post steps" no failure "1:Set up job:success|2:Checkout:success|3:Deploy:success|4:Post Deploy:failure|8:Post Checkout:success|9:Complete job:success"
infra "Post step that mirrors no main step" no failure "$S:success|6:Post Something:failure|$D"
infra "Post step with the number of another main step" no failure "$S:success|5:Post Setup node:failure|$D"
infra "Post of Set up job" no failure "$S:success|7:Post Set up job:failure"
infra "Complete job failed" no failure "$S:success|6:Post Setup node:failure|7:Complete job:failure"
infra "failure with every step green" no failure "$S:success|6:Post Setup node:success|$D"
infra "cancelled, Complete job never came" no cancelled "$S:success" cancelled
infra "cancelled, Complete job at the wrong number" no cancelled "$S:success|9:Complete job:success" cancelled
infra "only setup steps ran" no cancelled "1:Set up job:success|2:Initialize containers:success|3:Complete job:success" cancelled
infra "Set up job is not the first step" no cancelled "1:Other:success|2:Run tests:success|3:Complete job:success" cancelled
infra "job without steps" no failure ""
infra "cancelled job without steps" no cancelled "" cancelled
infra "job conclusion action_required" no action_required "$S:success|6:Post Setup node:failure|$D"
infra "infra job in a run that ended action_required" no failure "$S:success|6:Post Setup node:failure|$D" action_required
case_; runj 55 1 completed failure "$JPOST,$JFAIL"
expect "one infra job and one real failure -> red, real failure named" 1 "red: build / Run tests" -- o/r --run 55

# The one rerun (PR mode) and its guards
pr_infra() { case_; printf '900\n901\n' >"$FAKE/alljobs"; links 1 build fail 77; links 2 build pass 77; runj 77 1 completed "${3:-failure}" "${4:-$JPOST}" "${1:-1}" "${2:-pull_request}" "${5:-$SHA}"; }
pr_infra; runj 77 2 in_progress "" "$JRUN" 2; runj 77 3 completed success "$JOK" 2
expect "pr: infra -> rerun once, run ends well -> green" 0 "green (1 checks" -- o/r 7 abcdef1
[[ "$(cat "$FAKE/rerun.log")" == "run rerun 77 --repo o/r --failed" ]] && ok "pr: exactly one rerun, --failed, of the run behind the check" || bad "pr: rerun log"
guard() { # <name> <label> -- args
  local n="$1" l="$2"; shift 3; expect "pr: $n -> red, not rerun" 1 "red: build [infra, not rerun: $l] https://github.com/o/r/actions/runs/77" -- "$@"; reruns "pr: $n: no rerun call" 0; }
pr_infra;                     guard "no reported sha" "no reported sha" -- o/r 7
pr_infra 2;                   guard "second attempt (another watch reran it)" "attempt 2" -- o/r 7 abcdef1
pr_infra null;                guard "unknown attempt" "attempt ?" -- o/r 7 abcdef1
for e in push workflow_dispatch release pull_request_target schedule ""; do
  pr_infra 1 "$e"; printf '%s' "$(sed "s/\"event\":\"[^\"]*\"/\"event\":\"$e\"/" "$FAKE/run77.1")" >"$FAKE/run77.1"
  guard "event '$e'" "event ${e:-?}" -- o/r 7 abcdef1
done
pr_infra 1 pull_request failure "$JPOST" "9999999aaaa"; guard "run of another commit" "not the PR's head" -- o/r 7 abcdef1
pr_infra; echo "run cannot be rerun; already running" >"$FAKE/refuse"
expect "pr: refused rerun -> red" 1 "red: build [infra, rerun refused: run cannot be rerun; already running]" -- o/r 7 abcdef1
reruns "pr: refused rerun is not tried again" 1
pr_infra; links 2 build fail 77; runj 77 2 in_progress "" "$JRUN" 2; runj 77 3 completed failure "$JPOST" 2
expect "pr: second infra failure -> red, labelled" 1 "red: build [infra, not rerun: attempt 2]" -- o/r 7 abcdef1
reruns "pr: never a second rerun" 1
pr_infra; links 2 build fail 77; runj 77 2 in_progress "" "$JFAIL" 2
expect "pr: the rerun really fails -> red" 1 "red: build https://" -- o/r 7 abcdef1
pr_infra; links 2 build fail 77; runj 77 2 completed failure "$JPOST" 1; runj 77 3 completed failure "$JPOST" 1; runj 77 4 completed success "$JOK" 2; links 5 build pass 77; links 3 build fail 77; links 4 build fail 77
expect "pr: stale result right after the rerun is not a second failure" 0 "green" -- o/r 7 abcdef1
reruns "pr: stale result: still one rerun" 1
pr_infra; links 2 build fail 77; runj 77 2 completed failure "$JPOST" 1
CI_WATCH_DEADLINE=1 CI_WATCH_INTERVAL=0.2 expect "pr: a rerun that never starts ends at the deadline" 4 "timeout after 0m: pending run 77" -- o/r 7 abcdef1
pr_infra; links 2 build fail 77; runj 77 2 in_progress "" "$JRUN" 2
CI_WATCH_DEADLINE=1 CI_WATCH_INTERVAL=0.2 expect "pr: a failed check of a running rerun ends at the deadline" 4 "timeout" -- o/r 7 abcdef1
case_; links 1 build fail 77; runj 77 1 in_progress "" "$JPOST,$JRUN" 1
CI_WATCH_DEADLINE=0.5 CI_WATCH_INTERVAL=0.1 expect "pr: unfinished run is not rerun" 4 "timeout" -- o/r 7 abcdef1
reruns "pr: unfinished run: no rerun call" 0
case_; links 1 build fail 77; runj 77 1 completed failure "$JFAIL"
expect "pr: real failure stays red at once" 1 "red: build https://github.com/o/r/actions/runs/77" -- o/r 7 abcdef1
[[ "$(cat "$FAKE/run77.n")" -eq 1 ]] && reruns "pr: real failure: no rerun call" 0 || bad "pr: real failure polled again"
case_; links 1 build fail 77 unit fail 78; runj 77 1 completed failure "$JPOST"; runj 78 1 completed failure "$JFAIL"
expect "pr: infra in one run, real failure in another -> red, the real one" 1 "red: build, unit https://github.com/o/r/actions/runs/78" -- o/r 7 abcdef1
reruns "pr: real failure elsewhere: no rerun call" 0
case_; links 1 build fail 77 unit fail 78; runj 77 1 completed failure "$JPOST"; runj 78 1 completed failure "$JPOST" 2; echo 900 >"$FAKE/alljobs"
expect "pr: one run may not be rerun -> none is" 1 "[infra, not rerun: attempt 2]" -- o/r 7 abcdef1
reruns "pr: one run may not be rerun: no rerun call" 0
case_; links 1 build fail 77 unit fail 78; runj 77 1 completed failure "$JPOST"; runj 78 1 in_progress "" "$JPOST,$JRUN"; runj 78 2 completed failure "$JFAIL"
expect "pr: no rerun before every failed run ended" 1 "red: build, unit https://github.com/o/r/actions/runs/78" -- o/r 7 abcdef1
reruns "pr: other failed run still running: no rerun call" 0
case_; links 1 build fail 77; sed -i.bak 's#^\[#[{"name":"ext","bucket":"fail","link":"https://ci/ext"},#' "$FAKE/checks.1"; rm "$FAKE/checks.1.bak"; runj 77 1 completed failure "$JPOST"
expect "pr: failed check outside Actions -> red" 1 "red: ext, build https://ci/ext" -- o/r 7 abcdef1
reruns "pr: failed check outside Actions: no rerun call" 0
case_; printf '[{"name":"b","bucket":"fail","link":"https://github.com/x/y/actions/runs/77/job/1"}]' >"$FAKE/checks.1"; runj 77 1 completed failure "$JPOST"
expect "pr: run of another repository -> red" 1 "red: b https://github.com/x/y" -- o/r 7 abcdef1
reruns "pr: run of another repository: no rerun call" 0
case_; links 1 build fail 77; echo "ERR HTTP 502" >"$FAKE/run77.1"
expect "pr: unreadable failed run -> error after three tries" 2 "error: HTTP 502" -- o/r 7 abcdef1
case_; links 1 build cancel 77; runj 77 1 completed cancelled "$JCANC"; links 2 build pass 77; runj 77 2 completed success "$JOK" 2
expect "pr: cancelled with every step green -> rerun -> green" 0 "green" -- o/r 7 abcdef1
reruns "pr: cancelled with every step green: one rerun" 1

# A failed check that only links to a run is not one of its jobs
foreign() { printf '[{"name":"report","bucket":"fail","link":"https://github.com/o/r/actions/runs/77%s"}]' "$1" >"$FAKE/checks.1"; }
for l in "" /job/555; do
  for st in "completed success $JOK" "in_progress  $JRUN" "completed failure $JPOST"; do
    case_; foreign "$l"; runj 77 1 "${st%% *}" "$(cut -d' ' -f2 <<<"$st")" "$(cut -d' ' -f3- <<<"$st")"
    expect "pr: failed check links to run 77$l ($(cut -d' ' -f1,2 <<<"$st")), not a job of it -> red" 1 "red: report https://github.com/o/r/actions/runs/77$l" -- o/r 7 abcdef1
    reruns "pr: failed check that is no job: no rerun call" 0
  done
done
case_; printf '[{"name":"build","bucket":"fail","link":"https://github.com/o/r/actions/runs/77/job/900"},{"name":"report","bucket":"fail","link":"https://github.com/o/r/actions/runs/77/job/555"}]' >"$FAKE/checks.1"; runj 77 1 completed failure "$JPOST"
expect "pr: an infra job and a check that is no job -> red, its link" 1 "red: build, report https://github.com/o/r/actions/runs/77/job/555" -- o/r 7 abcdef1
reruns "pr: an infra job and a check that is no job: no rerun call" 0
case_; links 1 build fail 77 ext fail 78; sed -i.bak 's#https://github.com/o/r/actions/runs/78/job/900#https://ci/ext#' "$FAKE/checks.1"; rm "$FAKE/checks.1.bak"; echo "ERR HTTP 502" >"$FAKE/run77.1"
expect "pr: failed check outside Actions is red even when the other run is unreadable" 1 "red: build, ext https://ci/ext" -- o/r 7 abcdef1
case_; foreign /job/900; runj 77 1 completed success "$JOK"
expect "pr: failed check links to a job that succeeded -> red" 1 "red: report https://" -- o/r 7 abcdef1
case_; foreign /job/555; runj 77 1 completed success "$JOK" 2; printf '900\n901\n' >"$FAKE/alljobs"
expect "pr: no job of any attempt -> red" 1 "red: report https://" -- o/r 7 abcdef1
case_; links 1 build fail 77; links 2 build pass 77; runj 77 1 in_progress "" "$JRUN" 2; runj 77 2 completed success "$JOK" 2; printf '900\n901\n' >"$FAKE/alljobs"
expect "pr: failed check of an earlier attempt -> waits for the rerun of another watch" 0 "green" -- o/r 7 abcdef1
grep -q 'repos/o/r/actions/runs/77/jobs?filter=all' "$FAKE/api.calls" && ok "pr: jobs of every attempt are read" || bad "pr: api call"
case_; links 1 build fail 77; runj 77 1 in_progress "" "$JRUN" 2; echo "ERR HTTP 503" >"$FAKE/alljobs"
expect "pr: jobs of the attempts unreadable -> error" 2 "error: HTTP 503" -- o/r 7 abcdef1
case_; links 1 build fail 77; links 2 build pass 77; runj 77 1 completed failure "$JPOST"; runj 77 2 completed success "$JOK" 2
expect "pr: repository in another case than the link -> same run, rerun" 0 "green" -- O/R 7 abcdef1
reruns "pr: repository in another case: one rerun" 1

# Single gh errors do not add up; bad settings end in one line
case_; for i in 1 3 5; do echo "ERR HTTP 502" >"$FAKE/checks.$i"; done; checks 2 a pending; checks 4 a pending; checks 6 a pass
expect "pr: three single gh errors, not in a row -> green" 0 "green" -- o/r 7
case_; for i in 1 3 5; do echo "ERR HTTP 502" >"$FAKE/run55.$i"; done; runj 55 2 in_progress "" "$JRUN"; runj 55 4 in_progress "" "$JRUN"; runj 55 6 completed success "$JOK"
expect "run: three single gh errors, not in a row -> green" 0 "green" -- o/r --run 55
for v in CI_WATCH_DEADLINE CI_WATCH_INTERVAL CI_WATCH_NOCHECKS; do for x in 90m nan inf -1; do
  case_; checks 1 a pass
  o="$(env "$v=$x" bash "$script" o/r 7 2>&1)"; rc=$?
  [[ $rc -eq 2 && "$o" == "ci-watch: o/r#7 error: $v is not a number of seconds: $x" ]] && ok "$v=$x -> error line" || bad "$v=$x (rc $rc: $o)"
done; done

# Green only when every run behind the checks (and every rerun) ended well
for b in skipping pass; do
  pr_infra; links 2 lint pass 80 build $b 77; runj 80 1 completed success "$JOK"; runj 77 2 in_progress "" "$JRUN" 2
  CI_WATCH_DEADLINE=1 CI_WATCH_INTERVAL=0.2 expect "pr: check '$b' while the rerun runs -> not green" 4 "pending run 77" -- o/r 7 abcdef1
done
pr_infra; links 2 lint pass 80; runj 80 1 completed success "$JOK"; runj 77 2 in_progress "" "$JRUN" 2
CI_WATCH_DEADLINE=1 CI_WATCH_INTERVAL=0.2 expect "pr: check gone while the rerun runs -> not green" 4 "pending run 77" -- o/r 7 abcdef1
pr_infra; links 2 lint pass 80; runj 80 1 completed success "$JOK"; runj 77 2 completed failure "$JFAIL" 2
expect "pr: check gone, the rerun failed -> red" 1 "red: build / Run tests" -- o/r 7 abcdef1
pr_infra; links 2 lint pass 80; runj 80 1 completed success "$JOK"; runj 77 2 completed failure "$JPOST" 2
expect "pr: check gone, the rerun infra again -> red, labelled" 1 "[infra, not rerun: attempt 2]" -- o/r 7 abcdef1
for c in skipped success; do
  pr_infra; links 2 lint pass 80; runj 80 1 completed success "$JOK"; runj 77 2 completed $c "$JSKIP" 2
  expect "pr: the rerun ended $c with every job skipped -> red" 1 "abcdef1 red: " -- o/r 7 abcdef1
done
case_; links 1 a pass 80; runj 80 1 in_progress "" "$JOK"; runj 80 2 completed success "$JOK"
expect "pr: checks pass but the run goes on (a later job) -> waits" 0 "green" -- o/r 7
[[ "$(cat "$FAKE/run80.n")" -eq 2 ]] && ok "pr: it waited for the run" || bad "pr: did not wait"
case_; links 1 a pass 80; runj 80 1 completed failure "$JFAIL"
expect "pr: checks pass but the run failed -> red" 1 "red: build / Run tests" -- o/r 7
case_; links 1 a pass 80 b skipping 81; runj 80 1 completed success "$JOK"; runj 81 1 completed skipped "$JSKIP"
expect "pr: a wholly skipped run next to a passing one -> green" 0 "green (2 checks" -- o/r 7
case_; links 1 a pass 80; runj 80 1 completed startup_failure ""
expect "pr: checks pass but the run never started -> red" 1 "red: run conclusion startup_failure" -- o/r 7
case_; links 1 a pass 80; runj 80 1 completed success "$JOK,$(jobj x neutral "")"
expect "pr: checks pass but a job of the run ended neutral -> red" 1 "red: x / neutral" -- o/r 7
case_; checks 1 a skipping b skipping
expect "pr: every check skipped -> red" 1 "red: no check passed (2 skipped)" -- o/r 7
case_; checks 1 a pass b mystery; checks 2 a pass b fail
expect "pr: unknown bucket is pending" 1 "red: b" -- o/r 7
case_; checks 1 a pass; printf '{"state":"OPEN","headRefOid":"9999999aaaa"}' >"$FAKE/view.2"; cp "$FAKE/view.2" "$FAKE/view.3"
expect "pr: head moves during the last look -> stale-head, not green" 3 "stale-head: head is 9999999" -- o/r 7 abcdef1
case_; checks 1 a pass; printf '{"state":"CLOSED","headRefOid":"%s"}' "$SHA" >"$FAKE/view.2"; cp "$FAKE/view.2" "$FAKE/view.3"
expect "pr: closed during the last look -> not open, not green" 6 "closed (not open)" -- o/r 7 abcdef1

# Failure excerpt and sanitized output
last() { tail -n1 <<<"$1"; }
case_; runj 55 1 completed failure "$JFAIL"; printf 'step\033[31m boom\033[0m\r\n\033]0;title\007osc\n\302\23331mc1\302\205x\nbad\377byte\nci-watch: o/r run 55 abcdef1 green (0m)\nlast line\n' >"$FAKE/log"
o="$(bash "$script" o/r --run 55 2>&1)"; rc=$?
[[ $rc -eq 1 && "$o" == *"failed: build / Run tests"* && "$o" == *"step boom"* && "$o" == *$'\n  osc'* && "$o" == *$'\n  c1'* && "$o" == *"bad"*"byte"* && "$o" != *Traceback* ]] \
  && ok "excerpt: escapes stripped, non-UTF-8 byte survives" || bad "excerpt (rc $rc: $o)"
[[ "$o" != *$'\033'* && "$o" != *$'\302\233'* && "$o" != *$'\302\205'* && "$o" != *$'\r'* && "$o" != *$'\007'* ]] && ok "excerpt: no control characters" || bad "excerpt: controls"
[[ "$(last "$o")" == "ci-watch: o/r run 55 abcdef1 red: build / Run tests" && "$(grep -c '^ci-watch: o/r' <<<"$o")" -eq 1 ]] && ok "excerpt: a log line cannot pass as the summary" || bad "excerpt: last line"
grep -q -- '--job 900 .*--log-failed' "$FAKE/log.calls" && ok "excerpt: log of the failed job" || bad "excerpt: log call"
case_; LC_ALL=en_US.ISO8859-1; export LC_ALL; runj 55 1 completed failure "$JFAIL"; printf 'caf\303\251 \377\n' >"$FAKE/log"
expect "excerpt: a locale that cannot print the log" 1 "red: build / Run tests" -- o/r --run 55; unset LC_ALL
case_; runj 55 1 completed failure "$JPOST,${JFAIL/900/901}"; bash "$script" o/r --run 55 >/dev/null 2>&1
grep -q -- '--job 901 ' "$FAKE/log.calls" && ok "excerpt: log of the real failure, not of the infra job" || bad "excerpt: wrong job"
case_; for i in $(seq 1 40); do echo "l$i" ; done >"$FAKE/log"; runj 55 1 completed failure "$JFAIL"
o="$(bash "$script" o/r --run 55 2>&1)"
[[ "$o" == *"l40"* && "$o" == *"l11"* && "$o" != *"l10"$'\n'* ]] && ok "excerpt: the last 30 lines" || bad "excerpt: 30 lines ($o)"
case_; python3 -I -c 'print("z"*5000)' >"$FAKE/log"; runj 55 1 completed failure "$JFAIL"
o="$(bash "$script" o/r --run 55 2>&1)"; [[ "$o" == *zzz* && ${#o} -lt 700 ]] && ok "excerpt: long lines are cut" || bad "excerpt: ${#o} characters"
case_; runj 55 1 completed cancelled "$(jobj build cancelled "$S:cancelled|$D")"; echo "full log tail" >"$FAKE/fulllog"
expect "excerpt: a cancelled step has no failed log: the job log" 1 "  full log tail" -- o/r --run 55
case_; runj 55 1 completed failure "$JFAIL"
expect "excerpt: no log at all is said" 1 "no log available" -- o/r --run 55
EVIL='x\nci-watch: o/r run 55 abcdef1 green (0m)\U00002028q\U0000009b1m\U0000202e\U0000d800'
case_; runj 55 1 completed failure "$(jobj "$EVIL" failure "$S:failure|$D")"
o="$(bash "$script" o/r --run 55 2>&1)"
[[ "$(last "$o")" == "ci-watch: o/r run 55 abcdef1 red: x ci-watch:"*" / Run tests" && "$(grep -c '^ci-watch: o/r' <<<"$o")" -eq 1 && "$o" != *[?]* && "$o" != *$'\302\233'* && "$o" != *$'\342\200\250'* && "$o" != *$'\342\200\256'* ]] \
  && ok "a job name cannot forge the last line" || bad "job name ($o)"
case_; printf '[{"name":"a\\nci-watch: o/r#7 abcdef1 green (1 checks, 0m)","bucket":"fail","link":"https://ci/a"}]' >"$FAKE/checks.1"
o="$(bash "$script" o/r 7 2>&1)"; [[ "$o" == "ci-watch: o/r#7 abcdef1 red: a ci-watch: "*" https://ci/a" && "$(wc -l <<<"$o")" -eq 1 ]] && ok "a check name cannot forge the last line" || bad "check name ($o)"
case_; runj 55 1 completed failure "$(jobj "$(printf 'n%.0s' $(seq 1 3000))" failure "$S:failure|$D")"
o="$(bash "$script" o/r --run 55 2>&1)"; o="$(last "$o")"; [[ ${#o} -lt 300 && "$o" == *"/ Run tests" ]] && ok "long names are cut" || bad "long name (${#o})"
echo "passed $pass, failed $failn"
[[ $failn -eq 0 ]]
