#!/usr/bin/env bash
# Watch a PR's CI until it ends and print one summary line. The coordinator runs it in the
# background (Bash with run_in_background) in the same turn as every "PR ready": the command's
# exit is what wakes the coordinator when CI ends, since a green run wakes nobody else.
#
# Usage: ci-watch.sh <owner/repo> <N> [<sha>]
#        ci-watch.sh <owner/repo> --run <run-id>   (one workflow run, e.g. a workflow_dispatch
#                                                   evidence build; exits with its conclusion)
#   <sha>  the head the agent reported (full or a prefix of 7+). When the PR's head is or
#          becomes another commit, the watch stops with "stale-head": review the new report.
#
# It polls `gh pr checks <N> --json name,bucket,link` (what `gh pr checks --watch` shows, but it
# also catches a moved head, a PR with no checks yet while a runner is queued, and a deadline).
# Last line, and exit code:
#   ci-watch: <repo>#<N> <sha7> green (<k> checks, <m>m)                0
#   ci-watch: <repo>#<N> <sha7> red: <failed checks> <first link>       1  (at the first failure)
#   ci-watch: <repo>#<N> error: <what gh said>                          2
#   ci-watch: <repo>#<N> stale-head: head is <sha7>, reported <sha7>    3
#   ci-watch: <repo>#<N> <sha7> timeout after <m>m: pending <checks>    4
#   ci-watch: <repo>#<N> <sha7> no-checks after <m>m                    5
#   ci-watch: <repo>#<N> <state> (not open)                              6
# Run mode prints `<repo> run <id>` where PR mode prints `<repo>#<N>`; no stale-head, not-open
# or no-checks there (a run id is fixed to one commit); codes 0, 1, 2, 4 as above.
# On red the failing job/step and the last 30 log lines (escapes stripped) are printed BEFORE
# the last line.
#
# State rules (what the API does not prove is red):
# - Green, PR: every check passed or was skipped, at least one passed, every Actions run behind
#   the checks (and every run rerun here) is completed + success, and the head did not move.
#   Green, --run: completed + success, at least one job succeeded, the others only skipped.
# - Infra: a completed run where every job that did not succeed is proven to have failed outside
#   its own steps (proven_infra below): all its main steps succeeded, and a real post step
#   failed, was cancelled or timed out, or the job was cancelled after all its steps.
# - A failed check that is not a job of the run it links to is red at once, as is any failed
#   check outside Actions.
# - Rerun (`gh run rerun --failed`), at most once: PR mode with a reported <sha>, the run is
#   completed, infra, attempt 1, event pull_request, on the PR's head, and no other failed
#   check is a real failure. Everything else is red; infra keeps the label `[infra, not rerun:
#   <why>]`. --run never reruns: what a dispatched, pushed, tagged or released run does again
#   cannot be known here.
# A green check is no proof that the tests in it ran (the reviewer checks the test count).
# Environment: CI_WATCH_DEADLINE (seconds, default 5400), CI_WATCH_INTERVAL (default 30),
# CI_WATCH_NOCHECKS (seconds to wait for a first check, default 900), COORDINATOR_GH (gh binary).
# Needs python3.
set -euo pipefail

usage() { sed -n '6,9p' "$0" | sed 's/^# //' >&2; exit 2; }
repo="${1:-}"; mode=pr
if [[ "${2:-}" == "--run" ]]; then mode=run; num="${3:-}"; sha=""; [[ $# -eq 3 ]] || usage
else num="${2:-}"; sha="${3:-}"; fi
[[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ && "$num" =~ ^[0-9]+$ ]] || usage
[[ -z "$sha" || "$sha" =~ ^[0-9a-fA-F]{7,40}$ ]] || usage
command -v python3 >/dev/null 2>&1 || { echo "ci-watch: $repo#$num error: python3 missing"; exit 2; }

exec python3 -I - "${COORDINATOR_GH:-gh}" "$repo" "$num" "$sha" "$mode" \
  "${CI_WATCH_DEADLINE:-5400}" "${CI_WATCH_INTERVAL:-30}" "${CI_WATCH_NOCHECKS:-900}" <<'PY'
import json, math, re, subprocess, sys, time, unicodedata
gh, repo, num, want, mode, deadline, interval, nochecks = sys.argv[1:9]
want = want.lower()
ref = f"{repo} run {num}" if mode == "run" else f"{repo}#{num}"
start = time.monotonic()
sys.stdout.reconfigure(encoding="utf-8", errors="replace")

ESC = re.compile(r"(?:\x1b\]|\x9d).*?(?:\x07|\x1b\\|\x9c|$)|(?:\x1b\[|\x9b)[0-9;:?<=>]*[ -/]*[@-~]|\x1b[ -/]*[0-~]")

def clean(s, cap):
    """One printable line: escapes, controls (C0, C1, bidi, line separators) out, at most cap."""
    s = ESC.sub("", str(s))
    s = "".join(" " if unicodedata.category(c) in ("Cc", "Cf", "Cs", "Zl", "Zp") else c for c in s).strip()
    return s if len(s) <= cap else s[:cap - 3] + "..."

def names(items):
    return clean(", ".join(clean(i, 250) for i in items), 400)

def say(text):
    print(f"ci-watch: {clean(text, 1500)}", flush=True)

def mins():
    return f"{int((time.monotonic() - start) // 60)}m"

def late(limit):
    return time.monotonic() - start >= limit

def done(code, text):
    say(f"{ref} {text}")
    sys.exit(code)

def seconds(name, v):
    try:
        n = float(v)
    except ValueError:
        n = -1
    if not (math.isfinite(n) and n >= 0):
        done(2, f"error: {name} is not a number of seconds: {v}")
    return n

deadline = seconds("CI_WATCH_DEADLINE", deadline)
interval = seconds("CI_WATCH_INTERVAL", interval)
nochecks = seconds("CI_WATCH_NOCHECKS", nochecks)

class Unread(Exception):
    pass

def call(*args, any_rc=False):
    """(stdout or None when gh failed, the last line gh said)"""
    try:
        p = subprocess.run([gh, *args], capture_output=True, encoding="utf-8", errors="replace", timeout=60)
    except (OSError, subprocess.TimeoutExpired) as e:
        return None, str(e)
    lines = (p.stderr or p.stdout).strip().splitlines()
    return (p.stdout if any_rc or p.returncode == 0 else None), (lines[-1] if lines else f"gh {' '.join(args[:2])} failed")

def parse(text, kind):
    try:
        v = json.loads(text or "")
    except ValueError:
        return None
    return v if isinstance(v, kind) else None

def run_info(rid):
    out, msg = call("run", "view", rid, "--repo", repo, "--json", "status,conclusion,headSha,event,attempt,jobs")
    return parse(out, dict), msg

BAD = ("failure", "cancelled", "timed_out")

def proven_infra(job):
    """The job's own work succeeded and only GitHub's part around it failed. The step numbers
    prove which steps are post steps: main steps are 1..n without a gap, the post step of main
    step k is 2n+2-k (after a gap), "Complete job" is 2n+1, or n when there is no post step. A
    step the workflow itself names "Post ..." is a main step by number."""
    steps = job.get("steps") or []
    if job.get("conclusion") not in BAD:
        return False
    num_ = [s.get("number") for s in steps]
    n = 0
    while n < len(num_) and num_[n] == n + 1:
        n += 1
    main, rest = steps[:n], steps[n:]
    if any(s.get("conclusion") != "success" for s in main):
        return False  # a skipped step is not proven harmless either: it may be the tests
    if n < 2 or main[0].get("name") != "Set up job":
        return False
    if all(s.get("name") in ("Set up job", "Initialize containers", "Complete job") for s in main):
        return False  # nothing of the workflow ran
    failed_post, complete = False, main[-1].get("name") == "Complete job"
    for s in rest:
        k = 2 * n + 2 - s["number"] if isinstance(s.get("number"), int) else 0
        c = s.get("conclusion")
        if 2 <= k <= n and s.get("name") == f"Post {main[k - 1].get('name')}":
            if c in BAD:
                failed_post = True
            elif c not in ("success", "skipped"):
                return False
        elif c != "success":
            return False
        elif k == 1 and s.get("name") == "Complete job":
            complete = True
    return failed_post or (job["conclusion"] == "cancelled" and complete)

def judge(info):
    """(state, where, jobs): state is green, pending, infra or red; where names the failed
    job / step; jobs are the failed jobs, real failures first."""
    jobs = info.get("jobs") or []
    completed, concl = info.get("status") == "completed", info.get("conclusion")
    running = [j for j in jobs if j.get("status") != "completed"]
    bad = [j for j in jobs if j not in running and j.get("conclusion") not in ("success", "skipped")]
    hard = [j for j in bad if not proven_infra(j)]
    where = []
    for j in hard or bad:
        st = [s.get("name") or "?" for s in j.get("steps") or [] if s.get("conclusion") in BAD]
        where.append(f"{clean(j.get('name') or '?', 100)} / {clean(st[0], 100) if st else j.get('conclusion') or 'no conclusion'}")
    if hard:
        return "red", where, hard + [j for j in bad if j not in hard]
    if not completed or (running and concl == "success"):
        return "pending", where, bad
    if running:
        return "red", [f"{concl} with unfinished jobs"], bad
    if bad:
        return ("infra" if concl in BAD else "red"), where, bad
    if concl != "success":
        return "red", [f"run conclusion {concl or 'missing'}"], bad
    if not jobs or all(j.get("conclusion") != "success" for j in jobs):
        return "red", ["no job ran (all skipped)"], bad
    return "green", [], []

def explain(rid, where, jobs):
    """Failing job / step, then the last log lines of the first failed job."""
    say(f"failed: {names(where)}")
    target = [rid]
    if jobs and isinstance(jobs[0].get("databaseId"), int):
        target = ["--job", str(jobs[0]["databaseId"])]
    for kind in ("--log-failed", "--log"):  # a cancelled step has no "failed" log
        out, _ = call("run", "view", *target, "--repo", repo, kind)
        if out and out.strip():
            print("ci-watch: last log lines:")
            for l in out.rstrip().splitlines()[-30:]:
                print("  " + clean(l.rstrip(), 300), flush=True)
            return
    say("no log available")

def no_rerun(info, head):
    """Why this infra failure must not be rerun, or ''."""
    if not want:
        return "no reported sha"
    if info.get("attempt") != 1:
        return f"attempt {info.get('attempt') or '?'}"
    if info.get("event") != "pull_request":
        return f"event {info.get('event') or '?'}"
    if (info.get("headSha") or "").lower() != head:
        return "not the PR's head"
    return ""

def watch_run():
    errors = 0
    while True:
        info, msg = run_info(num)
        if info is None:
            errors += 1
            if errors >= 3:
                done(2, f"error: {msg}")
        else:
            errors = 0
            head = clean((info.get("headSha") or "")[:7], 7).lower()
            state, where, jobs = judge(info)
            if state == "green":
                done(0, f"{head} green ({mins()})")
            if state in ("red", "infra"):
                explain(num, where, jobs)
                done(1, f"{head} red: {names(where)}" + (" [infra, not rerun: --run]" if state == "infra" else ""))
            if late(deadline):
                done(4, f"{head} timeout after {mins()}: pending {info.get('status') or '?'}")
        time.sleep(interval)

def run_id(check):
    m = re.search(r"^https?://[^/]+/" + re.escape(repo) + r"/actions/runs/(\d+)", check.get("link") or "", re.I)
    return m.group(1) if m else ""

def pr_view():
    out, msg = call("pr", "view", num, "--repo", repo, "--json", "state,headRefOid")
    return parse(out, dict), msg

def pr_checks():  # exits 1 (failed) or 8 (pending) with the JSON on stdout
    out, msg = call("pr", "checks", num, "--repo", repo, "--json", "name,bucket,link", any_rc=True)
    v = parse(out, list)
    return ([] if v is None and "no checks reported" in msg else v), msg

reran = {}  # run id -> the attempt that was rerun

def poll(head, checks):
    """One look at the checks: ends the watch, or returns what it still waits for. Raises
    Unread with what gh said when a run cannot be read."""
    infos = {}
    def state_of(rid):
        if rid not in infos:
            info, msg = run_info(rid)
            if info is None:
                raise Unread(msg)
            infos[rid] = info
        info = infos[rid]
        if rid in reran and info.get("attempt") == reran[rid]:
            return "pending", [], []  # the API still shows the attempt that was rerun
        return judge(info)

    pending = [c.get("name") or "?" for c in checks if c.get("bucket") not in ("pass", "skipping", "fail", "cancel")]
    failed = [c for c in checks if c.get("bucket") in ("fail", "cancel")]
    more = f" ({len(pending)} still pending)" if pending else ""

    def is_job(check):
        """The failed check is a job of the run it links to. A commit status or reporter check
        may link to any run, and the run's result says nothing about it."""
        rid, m = run_id(check), re.search(r"/job/(\d+)", check.get("link") or "")
        if not rid or not m:
            return False
        state_of(rid)
        same = [j for j in infos[rid].get("jobs") or [] if str(j.get("databaseId")) == m.group(1)]
        if same:
            return any(j.get("conclusion") not in ("success", "skipped") for j in same)
        out, msg = call("api", "--paginate", f"repos/{repo}/actions/runs/{rid}/jobs?filter=all&per_page=100",
                        "--jq", ".jobs[].id")  # the check may still be the one of an earlier attempt
        if out is None:
            raise Unread(msg)
        return m.group(1) in out.split()

    def red(label="", rid="", where=(), jobs=(), check=None):
        if rid:
            explain(rid, where, jobs)
        mine = [check] if check else [c for c in failed if run_id(c) == rid] or failed
        link = clean(mine[0].get("link") or "", 300) if mine else ""
        what = names([c.get("name") or "?" for c in failed] or where)
        done(1, f"{head[:7]} red: {what}{label}{more} {link}".rstrip())

    # Every failed check is examined before any rerun: one real failure is red.
    for c in sorted(failed, key=lambda c: bool(run_id(c))):  # those outside Actions need no call
        if not is_job(c):
            red(check=c)
    ids = list(dict.fromkeys(run_id(c) for c in failed))
    infra, waiting = [], []
    for rid in ids:
        state, where, jobs = state_of(rid)
        if state == "red":
            red("", rid, where, jobs)
        if state == "infra":
            infra.append((rid, where, jobs))
        else:
            # "green" here: the run ended well and the check list lags behind
            waiting.append(f"run {rid}")
    for rid, where, jobs in infra:
        why = no_rerun(infos[rid], head)
        if why:
            red(f" [infra, not rerun: {why}]", rid, where, jobs)
    if infra and not waiting:
        for rid, where, jobs in infra:
            out, msg = call("run", "rerun", rid, "--repo", repo, "--failed")
            if out is None:
                red(f" [infra, rerun refused: {clean(msg, 200)}]", rid, where, jobs)
            reran[rid] = infos[rid]["attempt"]
            say(f"{ref} infra failure ({names(where)}), run {rid} rerun once")
    if failed:
        return pending + waiting + [f"run {rid}" for rid, _, _ in infra]
    if pending or not checks:
        return pending
    if all(c.get("bucket") != "pass" for c in checks):
        done(1, f"{head[:7]} red: no check passed ({len(checks)} skipped)")
    for rid in list(dict.fromkeys([run_id(c) for c in checks if run_id(c)] + list(reran))):
        state, where, jobs = state_of(rid)
        if state == "pending":
            waiting.append(f"run {rid}")
        elif state == "red" and rid not in reran and not jobs and infos[rid].get("conclusion") in ("success", "skipped", "neutral"):
            pass  # a run that was skipped as a whole, next to checks that passed
        elif state != "green":
            red(" [infra, not rerun: " + (no_rerun(infos[rid], head) or "no failed check") + "]" if state == "infra" else "", rid, where, jobs)
    if waiting:
        return waiting
    pr, msg = pr_view()  # the checks are those of the head at the time of the call
    if pr is None:
        raise Unread(msg)
    if (pr.get("headRefOid") or "").lower() != head or pr.get("state") != "OPEN":
        return ["the new head"]
    done(0, f"{head[:7]} green ({len(checks)} checks, {mins()})")

def watch_pr():
    errors = 0
    while True:
        pr, msg = pr_view()
        head, waits, checks = "", [], None
        if pr is not None:
            head = (pr.get("headRefOid") or "").lower()
            if pr.get("state") != "OPEN":
                done(6, f"{(pr.get('state') or '?').lower()} (not open)")
            if want and not head.startswith(want):
                done(3, f"stale-head: head is {head[:7]}, reported {want[:7]}")
            checks, msg = pr_checks()
        if checks is None:
            errors += 1
        else:
            try:
                waits = poll(head, checks)
                errors = 0
            except Unread as e:
                msg = str(e)
                errors += 1
        if errors >= 3:
            done(2, f"error: {msg}")
        if checks == [] and late(nochecks):
            done(5, f"{head[:7]} no-checks after {mins()}")
        if late(deadline):
            done(4, f"{head[:7]} timeout after {mins()}: pending {names(waits) or '-'}")
        time.sleep(interval)

try:
    watch_run() if mode == "run" else watch_pr()
except Exception as e:  # unexpected JSON: an error line, never a bare exit 1
    done(2, f"error: {type(e).__name__}: {e}")
PY
