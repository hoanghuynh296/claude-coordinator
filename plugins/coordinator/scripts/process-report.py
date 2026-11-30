#!/usr/bin/env python3
"""process-report: what did the agent process cost, per issue and per PR, in one time window?

Usage:
  process-report.py fetch OWNER/REPO --since ISO --out prs.json        (needs gh; keep it out of git)
  process-report.py report DIR|FILE... --since ISO --until ISO [--prs prs.json]
                    [--generated REGEX] [--json]

`report` reads Claude Code transcripts (read-only, no network). DIR is a transcript folder, read with
its subagents. Run it once per product repo. Its output holds numbers, ids and models only: no
transcript text, titles, branches or paths. Rules (also in references/procedures/token-audit.md):
  cost      list-price USD equivalent (PRICES below); a ratio for comparing, not a bill
  calls     one per message id over ALL files; a forked session's copies count in the original
  context   input + cache write + cache read of one call; "over" is more than 250,000
  effort    the `effort` the transcript records per call, never the start parameters
  issue     the session title at that point ("Agent: x #12"), checked against the branch's PR;
            subagents follow the session that launched them, a coordinator's reviewer its PR
  round     a reviewer launched or resumed on a commit not reviewed before (two reviewers on one
            head are one round); without a commit in the text: a launch, or a resume to re-review
  ready     distinct head SHAs an agent reported as "PR ready" for a PR
Python 3 standard library only.
"""
import argparse, collections, glob, json, os, re, statistics, subprocess, sys

OVER = 250_000
# $ per million tokens: input, output, cache read. Cache write: 1.25 x input (5 min), 2 x (1 hour).
PRICES = {"claude-fable-5-2": (8, 40, .2), "claude-opus-5-5": (4, 20, .2),
          "claude-sonnet-5-5": (2, 10, .1), "claude-haiku-5-5": (.1, .5, .01)}
LONG = {"claude-haiku-5-5": (100_000, 5)}  # dearer above this prompt size
GENERATED = (r"(^|/)(package-lock\.json|npm-shrinkwrap\.json|pnpm-lock\.yaml|yarn\.lock|bun\.lockb?|uv\.lock"
             r"|poetry\.lock|Cargo\.lock|go\.sum|Gemfile\.lock|composer\.lock)$"
             r"|(^|/)(generated|__generated__|__snapshots__|node_modules|dist|vendor)/"
             r"|\.(gen|generated|min)\.\w+$|\.(snap|csv|tsv|jsonl|svg|map)$|(^|/)openapi\.json$")
RELEASE = r"^(chore\W{0,3})?(release|back-?merge)\b"
REFS = r"\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?|refs?|part of)\b:?\s+(?:[\w.-]+/[\w.-]+)?#(\d+)"


def fetch(a):
    def gh(path):
        return json.loads(subprocess.run(["gh", "api", path], check=True, capture_output=True, text=True).stdout)
    prs, page = [], 1
    while True:
        batch = gh(f"repos/{a.repo}/pulls?state=all&sort=updated&direction=desc&per_page=100&page={page}")
        fresh = [p for p in batch if p["updated_at"] >= a.since]
        for p in fresh:
            files, n = [], 1
            while p["merged_at"]:
                part = gh(f"repos/{a.repo}/pulls/{p['number']}/files?per_page=100&page={n}")
                files += [[f["filename"], f["additions"] + f["deletions"]] for f in part]
                if len(part) < 100:
                    break
                n += 1
            prs.append({"number": p["number"], "title": p["title"], "body": p["body"] or "", "head": p["head"]["ref"],
                        "base": p["base"]["ref"], "merged_at": p["merged_at"], "files": files})
        if len(fresh) < 100:
            break
        page += 1
    with open(a.out, "w") as f:
        json.dump(prs, f)
    print(f"{len(prs)} PRs updated since {a.since}")


def size_class(lines):
    return "S" if lines <= 200 else "M" if lines <= 600 else "L" if lines <= 1500 else "XL"


def load_prs(path, extra):
    out = {}
    rule = re.compile(GENERATED + (f"|{extra}" if extra else ""))
    for p in json.load(open(path)) if path else []:
        refs = set(map(int, re.findall(REFS, p["body"], re.I))) | set(map(int, re.findall(r"#(\d+)", p["title"])))
        hand = sum(n for f, n in p["files"] if not rule.search(f))
        fix = re.match(r"(fix|hotfix)\b", p["title"], re.I) or re.match(r"(fix|hotfix)/", p["head"])
        out[p["number"]] = {"pr": p["number"], "head": p["head"], "merged_at": p["merged_at"], "refs": refs,
                            "hand": hand, "generated": sum(n for _, n in p["files"]) - hand, "type": "fix" if fix else "feature",
                            "excluded": bool(re.match(RELEASE, p["title"], re.I) or re.match(RELEASE, p["head"], re.I))}
    for p in out.values():  # "#N" in a title may be another PR
        p["refs"] -= set(out)
    return out


class Transcript:
    """One .jsonl file: its calls (by message id), tool launches and messages sent."""
    def __init__(self, path):
        self.path, self.sub = path, "/subagents/" in path
        self.session = os.path.basename(path.split("/subagents/")[0] if self.sub else path[:-6])
        self.agent = os.path.basename(path)[6:-6] if self.sub else None
        self.meta = {}
        if self.sub and os.path.exists(path[:-6] + ".meta.json"):
            try:
                self.meta = json.load(open(path[:-6] + ".meta.json"))
            except ValueError:
                pass
        self.calls, self.launches, self.sends, self.no_usage, self.synthetic, self.bad = {}, {}, {}, set(), set(), 0
        title = first = None
        with open(path, encoding="utf-8", errors="replace") as f:
            for line in f:
                try:
                    r = json.loads(line)
                except ValueError:
                    self.bad += bool(line.strip())
                    continue
                if r.get("type") == "custom-title":
                    title = r.get("customTitle") or title
                    first = first or title
                m = r.get("message") or {}
                # other rows (api-request-blob) repeat assistant messages without usage or time
                if r.get("type") != "assistant" or not isinstance(m, dict):
                    continue
                mid, where = m.get("id") or r.get("uuid"), dict(ts=r.get("timestamp") or "", title=title, branch=r.get("gitBranch"))
                if m.get("model") == "<synthetic>":
                    self.synthetic.add(mid)
                elif isinstance(m.get("usage"), dict):
                    old = self.calls.get(mid, {})  # streamed duplicates: last usage wins
                    self.calls[mid] = {**where, "id": mid, "model": m.get("model") or "unknown", "usage": m["usage"],
                                       "sid": r.get("sessionId"), "ts": old.get("ts") or where["ts"],
                                       "effort": r.get("effort") or r.get("perTurnEffort") or old.get("effort") or "unknown"}
                else:
                    self.no_usage.add(mid)
                for c in m.get("content") if isinstance(m.get("content"), list) else []:
                    if not isinstance(c, dict) or c.get("type") != "tool_use":
                        continue
                    i, rec = c.get("input") or {}, {**where, "file": self}
                    if c.get("name") in ("Agent", "Task"):
                        self.launches[c["id"]] = {**rec, "type": str(i.get("subagent_type")),
                                                  "text": f"{i.get('description', '')}\n{str(i.get('prompt', ''))[:600]}"}
                    elif str(c.get("name")).lower().replace("_", "").endswith("sendmessage"):
                        self.sends[c["id"]] = {**rec, "to": str(i.get("to") or i.get("session_id")), "text": str(i.get("message") or "")}
        for rec in [*self.calls.values(), *self.launches.values(), *self.sends.values()]:
            rec["title"] = rec["title"] or first  # before the first title row
        self.no_usage -= set(self.calls)


def role_of(title):
    t = (title or "").lower()
    return "agent" if t.startswith("agent:") else "coordinator" if t.startswith("coordinator:") else "other"


def cost_of(c):
    u = c["usage"]
    n = lambda k: u.get(k) or 0
    cw, cr, inp = n("cache_creation_input_tokens"), n("cache_read_input_tokens"), n("input_tokens")
    c["ctx"] = inp + cw + cr
    c["out"] = n("output_tokens")
    key = next((k for k in PRICES if c["model"].startswith(k)), None)
    if not key:
        return None
    p_in, p_out, p_cr = PRICES[key]
    hour = (u.get("cache_creation") or {}).get("ephemeral_1h_input_tokens") or 0
    limit, factor = LONG.get(key, (0, 1))
    usd = inp * p_in + c["out"] * p_out + cr * p_cr + (cw - hour) * p_in * 1.25 + hour * p_in * 2
    return usd * (factor if limit and c["ctx"] > limit else 1) / 1e6


def pr_number(text):
    m = re.search(r"pull/(\d+)", text) or re.search(r"\bPR:?\s*(?:ready\W[^#\n]*)?(?:[\w.-]+/[\w.-]+)?#?(\d+)\b"
                                                 r"(?!\s+of\s+[#\d])", text, re.I)  # "PR 2 of 4" is a part, not a number
    return int(m.group(1)) if m else None


def opening(text, size=160):
    """The start of a message, without a cut last word (a cut "#198" reads as another PR)."""
    return text if len(text) <= size else (text[:size].rsplit(None, 1) or [""])[0]


def shas(text):
    return {s[:7] for s in re.findall(r"\b(?=[0-9a-f]*\d)(?=[0-9a-f]*[a-f])[0-9a-f]{7,40}\b", text)}


class Attribution:
    def __init__(self, files, prs):
        self.prs = prs
        self.branches = collections.defaultdict(set)
        for p in prs.values():
            if not p["excluded"]:
                self.branches[p["head"]] |= p["refs"]
        self.launches = {k: v for f in files for k, v in sorted(f.launches.items())}
        self.sends = {k: v for f in files for k, v in sorted(f.sends.items())}  # copies in forks: one per tool id
        self.agents = {f.agent: f for f in sorted(files, key=lambda f: bool(f.meta)) if f.sub}  # a fork's copy has no meta
        self.to = collections.defaultdict(list)
        for s in sorted(self.sends.values(), key=lambda s: s["ts"]):
            self.to[s["to"]].append(s)

    def main(self, rec):
        """(role, issue, reason) of a point in a main session."""
        role, nums = role_of(rec["title"]), set(map(int, re.findall(r"#(\d+)", rec["title"] or "")))
        if role != "agent":
            return role, None, f"{role} session"
        refs = self.branches.get(rec["branch"], set())
        if len(nums) > 1:
            return role, None, "title names several issues"
        if nums and refs and not nums & refs:
            return role, None, "title and the branch's PR name different issues"
        one = nums or refs
        return (role, next(iter(one)), None) if len(one) == 1 else (role, None, "no single issue in title or PR")

    def prs_of(self, f):
        """PR numbers a subagent was launched or resumed for."""
        l = self.launches.get(f.meta.get("toolUseId"))
        texts = ([l["text"]] if l else [f.meta.get("description") or ""]) + [opening(s["text"]) for s in self.to[f.agent]]
        return {n for n in map(pr_number, texts) if n}

    def sub(self, f, depth=0):
        f = self.agents.get(f.agent, f)
        l = self.launches.get(f.meta.get("toolUseId"))
        if not l or depth > 8:
            return "other", None, "subagent with no known launch"
        role, issue, why = self.sub(l["file"], depth + 1) if l["file"].sub else self.main(l)
        if issue:
            return role, issue, None
        numbers = self.prs_of(f)
        refs = set().union(*(self.prs[n]["refs"] for n in numbers if n in self.prs))
        if len(refs) == 1 and all(n in self.prs for n in numbers):
            return role, next(iter(refs)), None
        return role, None, f"subagent of: {why}" if len(refs) < 2 else "subagent worked on several issues"


def add(d, key, c):
    e = d.setdefault(key, {"calls": 0, "cost": 0.0, "over": 0.0})
    e["calls"] += 1
    e["cost"] += c["cost"]
    e["over"] += c["cost"] if c["ctx"] > OVER else 0


def rounds(at, inside):
    """Per PR: reviewer passes and the heads reported ready. Returns (per PR, ready PRs per session, reviews of no known PR)."""
    per = collections.defaultdict(lambda: {"review_rounds": 0, "ready": set(), "seen": set()})
    events = {k: (l["ts"], l["text"], None) for k, l in at.launches.items() if "reviewer" in l["type"]}
    for agent, f in at.agents.items():
        l = at.launches.get(f.meta.get("toolUseId"))
        if l and "reviewer" in l["type"]:
            events.update({k: (s["ts"], s["text"][:600], pr_number(l["text"])) for k, s in at.sends.items() if s["to"] == agent})
    unknown = 0
    for ts, text, resumed in sorted(events.values(), key=lambda e: e[0]):
        pr = pr_number(opening(text)) or resumed or pr_number(text)
        if not pr:
            unknown += inside(ts)
            continue
        new = shas(text) - per[pr]["seen"]
        per[pr]["seen"] |= new
        again = resumed is None or re.search(r"re-?(review|check)|fixes for your", opening(text), re.I)
        per[pr]["review_rounds"] += bool(inside(ts) and (new or (again and not shas(text))))
    sessions = collections.defaultdict(list)
    for key, s in at.sends.items():
        head = s["text"].split("\n")[0]
        if not head.startswith("PR ready") or role_of(s["title"]) != "agent" or not inside(s["ts"]):
            continue
        pr = pr_number(head) or next(map(int, re.findall(r"#(\d+)", head)), None)
        sessions[s["file"].session].append(pr)
        found = re.findall(r"head\W+(?:SHA\W+)?([0-9a-f]{7})", s["text"]) or sorted(shas(head)) or sorted(shas(s["text"]))[:1]
        if pr:
            per[pr]["ready"].add(found[0] if found else key)
    return per, sessions, unknown


def report(a):
    paths = sorted({p for t in a.target for p in ([t] + glob.glob(t[:-6] + "/**/*.jsonl", recursive=True) if t.endswith(".jsonl")
                                                  else glob.glob(os.path.join(t, "**/*.jsonl"), recursive=True))})
    files = [Transcript(p) for p in paths]
    prs = load_prs(a.prs, a.generated)
    at = Attribution(files, prs)
    inside = lambda ts: a.since <= ts < a.until
    owner, copies = {}, 0
    for f in files:
        for mid, c in f.calls.items():
            if mid in owner:
                copies += 1
            if mid not in owner or (c["sid"] == f.session and owner[mid][0].session != owner[mid][1]["sid"]):
                owner[mid] = (f, c)
    sessions, issues, na, unpriced, total, groups, partial = {}, {}, {}, collections.Counter(), 0.0, {}, set()
    for f, c in owner.values():
        role, issue, why = at.sub(f) if f.sub else at.main(c)
        if not inside(c["ts"]):
            partial.add(issue)
            continue
        c["cost"] = cost_of(c)
        if c["cost"] is None:
            unpriced[c["model"]] += 1
            c["cost"] = 0.0
        total += c["cost"]
        reviewer = f.sub and "reviewer" in str(f.meta.get("agentType"))
        sid = f.session[:8] + (f"/{f.agent[:8]}" if f.sub else "")
        s = sessions.setdefault(sid, {"id": sid, "role": role, "kind": "reviewer" if reviewer else "subagent" if f.sub else "main",
                                      "issues": set(), "max_context": 0, "runs": {}, "calls": 0, "cost": 0.0, "over": 0.0})
        s["max_context"] = max(s["max_context"], c["ctx"])
        s["issues"] |= {issue} - {None}
        add({0: s}, 0, c)
        add(s["runs"], f"{c['model']}/{c['effort']}", c)
        add(groups, f"{role}/{s['kind']}", c)
        if issue:
            e = issues.setdefault(issue, {"issue": issue, "sessions": set(), "runs": {}, "reviewer_cost": 0.0, "calls": 0, "cost": 0.0, "over": 0.0})
            e["sessions"] |= set() if f.sub else {sid}
            e["reviewer_cost"] += c["cost"] if reviewer else 0
            add(e["runs"], f"{c['model']}/{c['effort']}", c)
            add({0: e}, 0, c)
        else:
            add(na, (sid, why), c)
    per, ready, unknown = rounds(at, inside)
    merged = [p for p in prs.values() if p["merged_at"] and inside(p["merged_at"])]
    rows = [{"pr": p["pr"], "issues": sorted(p["refs"]), "type": p["type"], "hand_lines": p["hand"], "generated_lines": p["generated"],
             "excluded": p["excluded"], "review_rounds": per[p["pr"]]["review_rounds"] if p["pr"] in per else 0,
             "ready_heads": len(per[p["pr"]]["ready"]) if p["pr"] in per else 0} for p in sorted(merged, key=lambda p: p["pr"])]
    for n, e in issues.items():
        mine = [p for p in merged if n in p["refs"] and not p["excluded"]]
        kinds = "fix" if mine and all(p["type"] == "fix" for p in mine) else "feature"
        e.update(prs=sorted(p["pr"] for p in mine), hand_lines=sum(p["hand"] for p in mine), partial=n in partial,
                 kind=f"{kinds}/{size_class(sum(p['hand'] for p in mine))}" if mine else "no PR merged in window")
    work = [r for r in rows if not r["excluded"]]
    agent = [g for k, g in groups.items() if k.startswith("agent/")]
    ratio = lambda x, y: round(x / y, 4) if y else None
    med = lambda xs: statistics.median(xs) if xs else None
    runs = lambda role: {k: sum(1 for s in sessions.values() if s["role"] == role and s["kind"] == "main" and k in s["runs"])
                         for k in sorted({k for s in sessions.values() for k in s["runs"]})}
    out = {"window": [a.since, a.until],
           "data": {"files": len(files), "calls": sum(s["calls"] for s in sessions.values()), "copied_calls_dropped": copies,
                    "calls_without_usage": sum(len(f.no_usage) for f in files), "synthetic": sum(len(f.synthetic) for f in files),
                    "unreadable_lines": sum(f.bad for f in files), "unpriced_calls": dict(unpriced)},
           "summary": {"cost": total, "cost_on_issues": sum(e["cost"] for e in issues.values()),
                       "cost_not_attributable": sum(e["cost"] for e in na.values()), "by_role": groups,
                       "agent_over_250k_share": ratio(sum(g["over"] for g in agent), sum(g["cost"] for g in agent)),
                       "agent_main_over_250k_share": ratio(groups.get("agent/main", {}).get("over", 0), groups.get("agent/main", {}).get("cost", 0)),
                       "agent_sessions": sum(1 for s in sessions.values() if s["role"] == "agent" and s["kind"] == "main"),
                       "agent_sessions_by_run": runs("agent"), "coordinator_sessions_by_run": runs("coordinator"),
                       "sessions_2plus_ready": sum(len(v) > 1 for v in ready.values()),
                       "sessions_2plus_ready_same_pr": sum(max(collections.Counter(v).values()) > 1 for v in ready.values()),
                       "sessions_2plus_prs": sum(len(set(v)) > 1 for v in ready.values()), "sessions_any_ready": len(ready),
                       "prs_merged": len(work), "median_hand_lines": med([r["hand_lines"] for r in work]),
                       "median_all_lines": med([r["hand_lines"] + r["generated_lines"] for r in work]),
                       "reviews_of_unknown_pr": unknown, "reviewed_prs": sum(r["review_rounds"] > 0 for r in work),
                       "mean_rounds_reviewed": ratio(sum(r["review_rounds"] for r in work), sum(r["review_rounds"] > 0 for r in work)),
                       "median_issue_cost_complete": med([e["cost"] for e in issues.values() if not e["partial"]])},
           "issues": [issues[n] for n in sorted(issues)], "prs": rows,
           "sessions": sorted(sessions.values(), key=lambda s: -s["cost"]),
           "not_attributable": [{"id": k[0], "reason": k[1], **e} for k, e in sorted(na.items(), key=lambda x: -x[1]["cost"])]}

    def clean(o):
        if isinstance(o, dict):
            return {k: clean(v) for k, v in o.items()}
        if isinstance(o, (list, set)):
            return [clean(x) for x in (sorted(o) if isinstance(o, set) else o)]
        return round(o, 4) if isinstance(o, float) else o
    out = clean(out)
    if a.json:
        print(json.dumps(out, indent=1))
        return
    runs_of = lambda e: ", ".join(f"{k} ({v['calls']})" for k, v in e["runs"].items())
    for part in ("data", "summary"):
        print(f"## {part}  {' .. '.join(out['window'])}")
        for k, v in out[part].items():
            print(f"- {k}: {json.dumps(v)}")
    print("\n| issue | kind | cost | over 250k | reviewer | sessions | PRs | hand lines | partial |\n|---|---|---|---|---|---|---|---|---|")
    for e in out["issues"]:
        print(f"| #{e['issue']} | {e['kind']} | {e['cost']:.2f} | {100 * e['over'] / (e['cost'] or 1):.0f}% | {e['reviewer_cost']:.2f} | "
              f"{len(e['sessions'])} | {' '.join(map(str, e['prs']))} | {e['hand_lines']} | {'yes' if e['partial'] else ''} |")
    print("\n| PR | hand lines | generated | review rounds | ready heads |\n|---|---|---|---|---|")
    for r in out["prs"]:
        if not r["excluded"]:
            print(f"| {r['pr']} | {r['hand_lines']} | {r['generated_lines']} | {r['review_rounds']} | {r['ready_heads']} |")
    print("\n| session | role | issues | model/effort (calls) | max context | cost |\n|---|---|---|---|---|---|")
    for e in out["sessions"]:
        if e["kind"] == "main":
            print(f"| {e['id']} | {e['role']} | {' '.join(map(str, e['issues']))} | "
                  f"{runs_of(e)} | {e['max_context']} | {e['cost']:.2f} |")
    print("\nNot attributable:")
    for e in out["not_attributable"]:
        print(f"- {e['id']}: {e['cost']:.2f}, {e['reason']}")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sp = ap.add_subparsers(dest="cmd", required=True)
    f = sp.add_parser("fetch")
    f.add_argument("repo")
    f.add_argument("--since", required=True)
    f.add_argument("--out", required=True)
    r = sp.add_parser("report")
    r.add_argument("target", nargs="+")
    r.add_argument("--since", default="")
    r.add_argument("--until", default="9999")
    r.add_argument("--prs")
    r.add_argument("--generated")
    r.add_argument("--json", action="store_true")
    a = ap.parse_args()
    (fetch if a.cmd == "fetch" else report)(a)


if __name__ == "__main__":
    main()
