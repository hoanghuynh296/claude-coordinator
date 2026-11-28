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
#             $COORD_HOME/state/<session>/reports and the worktree in .../worktree; a session
#             without that file, from an older kit: its reports naming the worktree's HEAD or
#             pushed head).
# Stalled: at risk, no report since it was last active, and active N minutes ago or more
# (default 30, COORDINATOR_STALL_MINUTES). With --ledger only a worktree whose branch's leading
# number (claude/59-x-0197 -> 59) is an open issue (not "PR #N", not "#N merged") in the
# "In progress" cell of its own unit's row of <dir>/COORDINATION.md is checked ("#57 #58 merged",
# "then #56", "PR #4" are not in progress); the row's unit is this repo when it is the repo's
# folder or origin name, or the "Repo / path" cell of PROFILE.md (<dir>/ or <dir>/coordination/:
# owner/repo, or paths relative to <dir>) names it. Untracked symlinks are no work.
# The escalation is remembered in $COORD_HOME/stall/ (cleared once the worker works or reports):
#   ASK <unit> <branch> <path>: <n> uncommitted, <m> unpushed, idle <k>m, ...; in progress: <cell>
#       first time: send the worker ONE message (commit, push, then report)
#   OWNER <unit> <branch> <path>: ... asked <k>m ago, no answer
#       N minutes after the ask, nothing since: one Owner queue line
#   WAITING (asked, N minutes not yet over) / ESCALATED (owner already told): nothing to do
# Then `stall-check: <n> worktree(s) at risk, <a> ask, <o> owner, <w> waiting` (not with --quiet,
# which prints only ASK and OWNER lines). State is written after the output (a killed run
# records nothing); --dry-run records nothing. Read-only on the repos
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

# The ledger row: per unit, the open issue numbers of its "In progress" cell (not "PR #N", not
# "#N merged"); PROFILE.md "Unit | Repo / path" maps a unit name to its repo.
rows, profile = None, {}
def table(path):
    try:
        lines = open(path, encoding="utf-8").read().splitlines()
    except OSError:
        return
    head = None
    for l in lines:
        if not l.lstrip().startswith("|"):
            head = None
            continue
        cells = [c.strip() for c in l.strip().strip("|").split("|")]
        if head is None:
            head = [c.lower() for c in cells]
            continue
        if set("".join(cells)) <= set("-: "):
            continue
        yield head, cells
if ledger:
    rows = []
    for head, cells in table(os.path.join(ledger, "COORDINATION.md")):
        if "in progress" not in head or head.index("in progress") >= len(cells):
            continue
        cell = cells[head.index("in progress")]
        run = r"(?:#\d+(?:\s*(?:,|&|\band\b)?\s*)?)+"   # "#57 #58, #38 and #10 "
        open_ = re.sub(r"(?i)\bPR\s*#\d+", "", cell)
        open_ = re.sub(r"(?i)" + run + r"\(?\s*(?:merged|done|closed)\b", "", open_)
        open_ = re.sub(r"(?i)\b(?:then|next|later|after)\b\s*:?\s*" + run, "", open_)
        nums = set(re.findall(r"#(\d+)", open_))
        if nums:
            rows.append((cells[0].lower(), cell, nums))
    for pf in ("PROFILE.md", os.path.join("coordination", "PROFILE.md")):
        for head, cells in table(os.path.join(ledger, pf)):
            k = next((i for i, h in enumerate(head) if h.startswith("repo")), None)
            if head[0] != "unit" or k is None or k >= len(cells):
                continue
            vals = re.findall(r"`([^`]+)`", cells[k]) or cells[k].split(",")
            ids = profile.setdefault(cells[0].lower(), set())
            for v in vals:   # owner/repo, or a path (relative to the ledger), maybe with /**
                v = v.strip().rstrip("*").rstrip("/")
                if not v:
                    continue
                if re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", v) and not v.startswith("."):
                    ids |= {v.lower(), v.rsplit("/", 1)[-1].lower()}
                    if os.path.isdir(os.path.join(ledger, v)):
                        ids.add(os.path.realpath(os.path.join(ledger, v)))
                else:
                    ids.add(os.path.realpath(os.path.join(ledger, os.path.expanduser(v))))

def names(top):   # what a ledger may call this repo
    n = {os.path.basename(top).lower(), os.path.realpath(top)}
    url = (git(top, "remote", "get-url", "origin") or "").strip().lower()
    m = re.search(r"([^/:]+)/([^/]+?)(?:\.git)?/?$", url)
    if m:
        n |= {m.group(2), m.group(1) + "/" + m.group(2)}
    return n

def ledger_cell(repo_names, branch):
    if rows is None:
        return "-"
    m = re.match(r"\D*?(\d+)(?:-|$)", branch.rsplit("/", 1)[-1])   # the branch's leading issue
    if not m:
        return None
    for unit, cell, nums in rows:
        if m.group(1) in nums and (unit in repo_names or profile.get(unit, set()) & repo_names):
            return cell
    return None

# Reports by worktree (report-sent.sh writes state/<session>/worktree). Reports of a session
# without that file (sent before the kit recorded it) count for the worktree whose pushed head
# or HEAD they name.
reported, legacy = {}, []
for rf in glob.glob(os.path.join(home, "state", "*", "reports")):
    try:
        lines = [l.split() for l in open(rf).read().split("\n") if l.strip()]
    except OSError:
        continue
    wf = os.path.join(os.path.dirname(rf), "worktree")
    if os.path.exists(wf):
        try:
            wt = os.path.realpath(open(wf).readline().strip())
            t = float(lines[-1][0]) if lines else 0
        except (OSError, ValueError, IndexError):
            continue
        reported[wt] = max(reported.get(wt, 0), t)
    else:
        for l in lines:
            try:
                legacy.append((float(l[0]), [x for x in l[2:] if x != "-"]))
            except (ValueError, IndexError):
                pass

def legacy_report(shas):
    t = 0
    for when, named in legacy:
        if any(h.startswith(x) for h in shas for x in named if len(x) >= 7):
            t = max(t, when)
    return t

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
writes = []   # applied after the output is printed: a run killed earlier records nothing
def write_state(f, s):
    if not dry:
        writes.append((f, dict(s)))
def apply(f, s):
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
        rnames = names(top) if rows is not None else set()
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
            cell = ledger_cell(rnames, branch)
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
                if len(e) > 3 and not (e[:2] == "??" and os.path.islink(os.path.join(path, e[3:].rstrip("/")))):
                    changed.append(e[3:])   # an untracked symlink (node_modules) is no work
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
            if legacy:
                shas = [(git(path, "rev-parse", "-q", "--verify", r) or "").strip()
                        for r in ("HEAD", "refs/remotes/origin/" + branch)]
                rep = max(rep, legacy_report([x for x in shas if re.fullmatch(r"[0-9a-f]{40}", x)]))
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
if os.environ.get("COORDINATOR_STALL_CHECK_DELAY"):   # tests: a run the hook's deadline kills
    time.sleep(float(os.environ["COORDINATOR_STALL_CHECK_DELAY"]))
for l in out:
    print(l)
if not quiet:
    print(f"stall-check: {counts['risk']} worktree(s) at risk, {counts['ask']} ask, "
          f"{counts['owner']} owner, {counts['waiting']} waiting")
sys.stdout.flush()
for f, st in writes:
    apply(f, st)
PY
