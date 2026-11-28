#!/usr/bin/env bash
# Worker stall check (#59), both runtimes: flag a unit worker whose worktree holds work that is
# not saved on the remote and that has neither worked nor reported for N minutes.
#
# Usage: stall-check.sh <unit dir>... [--ledger <dir>] [--minutes N] [--quiet] [--dry-run]
#
# For every worktree of each unit repo (`git worktree list`; a folder that is not a repo's top:
# the repos directly inside it, else the repo it is in) on a work branch (not main, master,
# develop, release/*, backmerge/*, coordinator/*, nor `git config coordinator.protectedBranches`):
#   at risk   uncommitted changes (`git status`, untracked included) or commits in no
#             remote-tracking branch;
#   active    the newest of: its HEAD reflog and index, the changed files, the HEAD commit;
#   reported  the newest report its agent sent (`hooks/report-sent.sh` records each report in
#             $COORD_HOME/state/<session>/reports and the worktree in .../worktree).
# Stalled: at risk, no report since it was last active, and active N minutes ago or more
# (default 30, COORDINATOR_STALL_MINUTES). With --ledger only worktrees whose branch names an
# issue of the "In progress" column of <dir>/COORDINATION.md are checked (the ledger row).
# The escalation is remembered in $COORD_HOME/stall/ (cleared once the worker works or reports):
#   ASK <unit> <branch> <path>: <n> uncommitted, <m> unpushed, idle <k>m, ...; in progress: <cell>
#       first time: send the worker ONE message (commit, push, then report)
#   OWNER <unit> <branch> <path>: ... asked <k>m ago, no answer
#       N minutes after the ask, nothing since: one Owner queue line
#   WAITING (asked, N minutes not yet over) / ESCALATED (owner already told): nothing to do
# Then `stall-check: <n> worktree(s) at risk, <a> ask, <o> owner, <w> waiting` (not with --quiet,
# which prints only ASK and OWNER lines). --dry-run records nothing. Read-only on the repos
# (`git --no-optional-locks`), no network. Exit 0; 2 bad arguments or no python3.
set -uo pipefail

usage() { sed -n '5p' "$0" | sed 's/^# //' >&2; exit 2; }
ledger=""; minutes="${COORDINATOR_STALL_MINUTES:-30}"; quiet=0; dry=0; dirs=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --ledger) [[ $# -ge 2 ]] || usage; ledger="$2"; shift ;;
    --minutes) [[ $# -ge 2 ]] || usage; minutes="$2"; shift ;;
    --quiet) quiet=1 ;;
    --dry-run) dry=1 ;;
    -h|--help) usage ;;
    -*) usage ;;
    *) dirs+=("$1") ;;
  esac
  shift
done
[[ ${#dirs[@]} -gt 0 && "$minutes" =~ ^[0-9]+$ ]] || usage
command -v python3 >/dev/null 2>&1 || { echo "stall-check: python3 missing" >&2; exit 2; }
home="${COORDINATOR_HOME:-$HOME/.claude/coordinator}"

exec python3 -I - "$home" "$ledger" "$minutes" "$quiet" "$dry" "${dirs[@]}" <<'PY'
import glob, hashlib, os, re, subprocess, sys, time
home, ledger, minutes, quiet, dry = sys.argv[1:6]
dirs = sys.argv[6:]
limit, quiet, dry = int(minutes) * 60, quiet == "1", dry == "1"
now = time.time()

def git(d, *args):
    try:
        p = subprocess.run(["git", "--no-optional-locks", "-C", d, *args],
                           capture_output=True, text=True, timeout=20)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return p.stdout if p.returncode == 0 else None

def mtime(p):
    try:
        return os.lstat(p).st_mtime
    except OSError:
        return 0

def repos(d):   # the repo d is the top of; else the repos directly inside; else d's repo
    top = (git(d, "rev-parse", "--show-toplevel") or "").strip()
    if top and os.path.realpath(top) == os.path.realpath(d):
        return [top]
    out = []
    for c in sorted(glob.glob(os.path.join(d, "*", ""))):
        t = (git(c, "rev-parse", "--show-toplevel") or "").strip()
        if t and os.path.realpath(t) == os.path.realpath(c):
            out.append(t)
    return out or ([top] if top else [])

# The ledger row: issue numbers of the "In progress" column, with the cell and the unit.
rows = None
if ledger:
    rows = []
    try:
        lines = open(os.path.join(ledger, "COORDINATION.md"), encoding="utf-8").read().splitlines()
    except OSError:
        lines = []
    col = None
    for l in lines:
        if not l.lstrip().startswith("|"):
            col = None
            continue
        cells = [c.strip() for c in l.strip().strip("|").split("|")]
        if any(c.lower() == "in progress" for c in cells):
            col = [c.lower() for c in cells].index("in progress")
            continue
        if col is None or col >= len(cells) or set(cells[col]) <= set("-: "):
            continue
        rows.append((cells[0].lower(), cells[col], set(re.findall(r"#(\d+)", cells[col]))))

def ledger_cell(unit, branch):
    if rows is None:
        return "-"
    nums = set(re.findall(r"(?<![0-9])(\d+)(?![0-9])", branch.rsplit("/", 1)[-1]))
    hits = [r for r in rows if r[2] & nums]
    hits.sort(key=lambda r: r[0] != unit.lower())
    return hits[0][1] if hits else None

# Reports by worktree (report-sent.sh).
reported = {}
for wf in glob.glob(os.path.join(home, "state", "*", "worktree")):
    try:
        wt = os.path.realpath(open(wf).readline().strip())
        last = open(os.path.join(os.path.dirname(wf), "reports")).read().split("\n")
        last = [l for l in last if l.strip()]
        t = float(last[-1].split()[0]) if last else 0
    except (OSError, ValueError, IndexError):
        continue
    reported[wt] = max(reported.get(wt, 0), t)

sdir = os.path.join(home, "stall")
def state(path):
    return os.path.join(sdir, hashlib.sha1(path.encode()).hexdigest()[:16])
def read_state(f):
    s = {}
    try:
        for l in open(f):
            k, _, v = l.strip().partition("=")
            s[k] = v
    except OSError:
        pass
    return s
def write_state(f, s):
    if dry:
        return
    try:
        os.makedirs(sdir, exist_ok=True)
        with open(f, "w") as fh:
            fh.write("".join(f"{k}={v}\n" for k, v in s.items()))
    except OSError:
        pass
def clear(f):
    if not dry and os.path.exists(f):
        try:
            os.remove(f)
        except OSError:
            pass

seen, counts, out = set(), {"ask": 0, "owner": 0, "waiting": 0, "risk": 0}, []
fixed = ("main", "master", "develop")
for d in dirs:
    for top in repos(d):
        unit = os.path.basename(top)
        protected = (git(top, "config", "--get", "coordinator.protectedBranches") or "").split()
        wl = git(top, "worktree", "list", "--porcelain") or ""
        for block in wl.strip().split("\n\n"):
            f = dict((l.split(" ", 1) + [""])[:2] for l in block.splitlines())
            path, ref = f.get("worktree", ""), f.get("branch", "")
            if not path or not ref.startswith("refs/heads/") or "prunable" in f:
                continue
            path = os.path.realpath(path)
            branch = ref[len("refs/heads/"):]
            if path in seen or not os.path.isdir(path):
                continue
            seen.add(path)
            if branch in fixed or branch in protected or branch.split("/")[0] in ("release", "backmerge", "coordinator"):
                continue
            cell = ledger_cell(unit, branch)
            if cell is None:
                continue
            sf = state(path)
            # mtimes first: they must be read before git looks at the worktree
            gp = git(path, "rev-parse", "--git-path", "index", "--git-path", "logs/HEAD")
            active = max([mtime(os.path.join(path, p)) for p in (gp or "").split("\n") if p] + [0])
            st = git(path, "status", "--porcelain", "-z", "--untracked-files=all")
            ahead = git(path, "rev-list", "--count", "HEAD", "--not", "--remotes")
            if st is None or ahead is None:
                continue
            ent = st.split("\0")
            changed, i = [], 0
            while i < len(ent):
                e = ent[i]
                if len(e) > 3:
                    changed.append(e[3:])
                    if e[0] in "RC":
                        i += 1
                i += 1
            ahead = int(ahead.strip() or 0)
            if not changed and not ahead:
                clear(sf)
                continue
            counts["risk"] += 1
            for p in changed[:500]:
                active = max(active, mtime(os.path.join(path, p)))
            ct = git(path, "log", "-1", "--format=%ct")
            if ct and ct.strip().isdigit():
                active = max(active, float(ct))
            rep = reported.get(path, 0)
            if rep >= active or now - active < limit:
                clear(sf)
                continue
            s = read_state(sf)
            idle = int((now - active) // 60)
            what = f"{unit} {branch} {path}: {len(changed)} uncommitted, {ahead} unpushed, idle {idle}m, " \
                   + (f"last report {int((now - rep) // 60)}m ago" if rep else "no report") \
                   + f"; in progress: {cell}"
            asked = float(s.get("asked", 0) or 0)
            if asked and max(active, rep) > asked:   # worked since the ask, stalled again: a new ask
                asked = 0
            if not asked:
                write_state(sf, {"asked": int(now), "path": path})
                counts["ask"] += 1
                out.append(f"ASK {what}")
            elif s.get("owner"):
                if not quiet:
                    out.append(f"ESCALATED {what}")
            elif now - asked >= limit and max(active, rep) <= asked:
                s["owner"] = int(now)
                write_state(sf, s)
                counts["owner"] += 1
                out.append(f"OWNER {what}; asked {int((now - asked) // 60)}m ago, no answer")
            else:
                counts["waiting"] += 1
                if not quiet:
                    out.append(f"WAITING {what}; asked {int((now - asked) // 60)}m ago")
for l in out:
    print(l)
if not quiet:
    print(f"stall-check: {counts['risk']} worktree(s) at risk, {counts['ask']} ask, "
          f"{counts['owner']} owner, {counts['waiting']} waiting")
PY
