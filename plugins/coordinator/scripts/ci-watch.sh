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
# Infra failures: a failed or cancelled run whose jobs have no failed step except post steps
# (or that is cancelled with every step green) is not the code's fault. It is rerun once
# (`gh run rerun --failed`) and watched again; a second one ends red as "red: infra ...".
# On red the failing job/step and the last 30 log lines (escapes stripped) are printed BEFORE
# the last line. A skipped check is no proof (the reviewer checks the test count).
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
import json, re, subprocess, sys, time
gh, repo, num, want, mode, deadline, interval, nochecks = sys.argv[1:9]
deadline, interval, nochecks = float(deadline), float(interval), float(nochecks)
want = want.lower()
ref = f"{repo} run {num}" if mode == "run" else f"{repo}#{num}"
start = time.monotonic()

def mins():
    return f"{int((time.monotonic() - start) // 60)}m"

def done(code, text):
    print(f"ci-watch: {ref} {text}", flush=True)
    sys.exit(code)

def run(args):
    try:
        p = subprocess.run([gh, *args], capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired) as e:
        return None, str(e)
    return p, (p.stderr or p.stdout).strip()

BAD = ("failure", "cancelled", "timed_out", "startup_failure")
ANSI = re.compile(r"\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b[@-_]|[\x00-\x08\x0b-\x1f\x7f]")
reran = set()

def run_info(rid):
    p, _ = run(["run", "view", rid, "--repo", repo, "--json", "status,conclusion,headSha,jobs"])
    try:
        return json.loads(p.stdout) if p and p.returncode == 0 else None
    except ValueError:
        return None

def failing(info):
    """(infra?, ['job / step', ...]) for a finished run that did not succeed. Infra: no failed
    step except post steps, or the failed/cancelled job has every step green."""
    where, infra = [], True
    for j in info.get("jobs") or []:
        if j.get("conclusion") in (None, "success", "skipped", "neutral"):
            continue
        name, steps = j.get("name", "?"), j.get("steps") or []
        bad = [t for t in steps if t.get("conclusion") in BAD]
        hard = [t for t in bad if not (t.get("conclusion") == "failure" and t.get("name", "").startswith("Post "))]
        if not steps or hard:
            infra = False
            where.append(f"{name} / {hard[0].get('name', '?')}" if hard else name)
        elif bad:
            where.append(f"{name} / {bad[0].get('name', '?')}")
        else:
            where.append(f"{name} / (all steps green)")
    return infra and bool(where), where

def excerpt(rid):
    p, _ = run(["run", "view", rid, "--repo", repo, "--log-failed"])
    if p is None or p.returncode != 0 or not p.stdout.strip():
        return
    lines = [ANSI.sub("", l).rstrip() for l in p.stdout.splitlines()]
    print("ci-watch: last log lines of the failed step(s):", flush=True)
    for l in lines[-30:]:
        print("  " + l, flush=True)

def red_or_rerun(rid, info=None):
    """Failed or cancelled run rid. Infra and not yet rerun: rerun it, return True (keep
    watching). Otherwise print where and the log excerpt, return the red label."""
    info = info or run_info(rid)
    if rid in reran and info and info.get("status") != "completed":
        return True  # the rerun is under way; the checks may still show the old failure
    infra, where = failing(info) if info else (False, [])
    if infra and rid not in reran:
        p, msg = run(["run", "rerun", rid, "--repo", repo, "--failed"])
        if p is None or p.returncode != 0:
            done(2, f"error: infra failure but rerun failed: {msg.splitlines()[-1] if msg else 'gh run rerun'}")
        reran.add(rid)
        print(f"ci-watch: {ref} infra failure ({'; '.join(where)}), rerun once", flush=True)
        for _ in range(10):  # let the run leave "completed" so the old result is not re-read
            time.sleep(min(interval, 3))
            i2 = run_info(rid)
            if i2 is None or i2.get("status") != "completed":
                break
        return True
    if where:
        print(f"ci-watch: failed: {'; '.join(where)}", flush=True)
    excerpt(rid)
    return "infra (second time): " + "; ".join(where) if infra else ", ".join(where) or "run"

errors = 0
while mode == "run":
    info = run_info(num)
    if info is None:
        errors += 1
        if errors >= 3:
            done(2, "error: gh run view failed")
    else:
        errors = 0
        head = (info.get("headSha") or "").lower()
        if info.get("status") == "completed":
            if info.get("conclusion") in ("success", "skipped", "neutral"):
                done(0, f"{head[:7]} green ({mins()})")
            r = red_or_rerun(num, info)
            if r is not True:
                done(1, f"{head[:7]} red: {r}")
        elif time.monotonic() - start >= deadline:
            done(4, f"{head[:7]} timeout after {mins()}: pending {info.get('status', '?')}")
    time.sleep(interval)

errors = 0
while True:
    p, msg = run(["pr", "view", num, "--repo", repo, "--json", "state,headRefOid"])
    try:
        pr = json.loads(p.stdout) if p and p.returncode == 0 else None
    except ValueError:
        pr = None
    if pr is None:
        errors += 1
        if errors >= 3:
            done(2, f"error: {msg.splitlines()[-1] if msg else 'gh pr view failed'}")
    else:
        errors = 0
        head = (pr.get("headRefOid") or "").lower()
        if pr.get("state") != "OPEN":
            done(6, f"{pr.get('state', '?').lower()} (not open)")
        if want and not head.startswith(want):
            done(3, f"stale-head: head is {head[:7]}, reported {want[:7]}")
        p, msg = run(["pr", "checks", num, "--repo", repo, "--json", "name,bucket,link"])
        checks = None
        if p is not None and p.stdout.strip():
            try:
                checks = json.loads(p.stdout)
            except ValueError:
                checks = None
        if checks is None and "no checks reported" in msg:
            checks = []
        if checks is None:
            errors += 1
            if errors >= 3:
                done(2, f"error: {msg.splitlines()[-1] if msg else 'gh pr checks failed'}")
        else:
            pending = [c["name"] for c in checks if c.get("bucket") == "pending"]
            failed = [c for c in checks if c.get("bucket") in ("fail", "cancel")]
            if failed:  # a failed check is final (bar one infra rerun): do not wait for the rest
                names = ", ".join(c["name"] for c in failed)
                more = f" ({len(pending)} still pending)" if pending else ""
                m = re.search(r"/actions/runs/(\d+)", failed[0].get("link", ""))
                if m:
                    r = red_or_rerun(m.group(1))
                    if r is True:
                        time.sleep(interval)
                        continue
                    if r.startswith("infra"):
                        names = f"{names} [{r}]"
                done(1, f"{head[:7]} red: {names}{more} {failed[0].get('link', '')}".rstrip())
            if checks and not pending:
                done(0, f"{head[:7]} green ({len(checks)} checks, {mins()})")
            if not checks and time.monotonic() - start >= nochecks:
                done(5, f"{head[:7]} no-checks after {mins()}")
            if time.monotonic() - start >= deadline:
                done(4, f"{head[:7]} timeout after {mins()}: pending {', '.join(pending) or '-'}")
    time.sleep(interval)
PY
