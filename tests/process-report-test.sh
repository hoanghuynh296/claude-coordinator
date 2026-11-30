#!/usr/bin/env bash
# process-report.py on fixture transcripts: an agent session that works on two issues, streamed
# duplicates, an effort change, missing usage, a forked copy, a title/PR conflict, reviewer rounds,
# PR sizes and the time window.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
script="$root/plugins/coordinator/scripts/process-report.py"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
pass=0; failn=0
ok() { pass=$((pass+1)); echo "PASS $1"; }
bad() { failn=$((failn+1)); echo "FAIL $1"; }

python3 -I - "$tmp" <<'PY'
import json, os, sys
tmp = sys.argv[1]
def call(mid, ts, sid, inp=0, out=0, cr=0, cw=0, hour=0, model="claude-opus-5-5", effort="medium", branch="b", tools=()):
    return {"type": "assistant", "timestamp": f"2026-01-02T{ts}:00Z", "sessionId": sid, "gitBranch": branch, "effort": effort,
            "message": {"role": "assistant", "id": mid, "model": model, "content": [
                {"type": "tool_use", "id": i, "name": n, "input": a} for i, n, a in tools],
                "usage": {"input_tokens": inp, "output_tokens": out, "cache_read_input_tokens": cr, "cache_creation_input_tokens": cw,
                          "cache_creation": {"ephemeral_1h_input_tokens": hour, "ephemeral_5m_input_tokens": cw - hour}}}}
def title(t): return {"type": "custom-title", "customTitle": t}
def say(i, text, to="Coordinator: x"): return (i, "SendMessage", {"to": to, "message": text})
def write(path, rows, meta=None):
    path = os.path.join(tmp, "t", path); os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "w").write("".join(json.dumps(r) + "\n" for r in rows))
    if meta: json.dump(meta, open(path[:-6] + ".meta.json", "w"))

# s1: issue 1, then a same-session Next: issue 2. m1 streamed twice; effort changes; m3 has no usage.
early = call("m0", "01:00", "s1", inp=1_000_000)
nousage = call("m3", "10:20", "s1"); del nousage["message"]["usage"]
blob = {"type": "api-request-blob", "message": {"role": "assistant", "content": [
    {"type": "tool_use", "id": "r1", "name": "SendMessage", "input": {"message": "PR ready: #99 abc1234"}}]}}
write("s1.jsonl", [early, title("Agent: x #1"), call("m1", "10:00", "s1", out=1), call("m1", "10:00", "s1", inp=1_000_000, out=1000),
    call("m2", "10:10", "s1", cr=300_000, effort="high", tools=[say("r1", "PR ready: #10 aaaaaa1 (Closes #1)\nbody")]), nousage, blob,
    call("m4", "10:30", "s1", tools=[say("r2", "PR ready: #10 aaaaaa1 (Closes #1)"), say("r3", "PR ready: #10, head SHA bbbbbb2")]),
    {"type": "assistant", "message": {"role": "assistant", "id": "syn", "model": "<synthetic>", "usage": {}}},
    title("Agent: x #2 (old)"), call("m5", "11:00", "s1", cw=1_000_000, hour=600_000, tools=[say("r4", "PR ready: https://github.com/o/x/pull/11 (#2) ccccc33")])])
open(os.path.join(tmp, "t", "s1.jsonl"), "a").write("{broken\n")
# s2: the title says 1, the branch's PR says 2. s3: an unknown model, no title.
write("s2.jsonl", [title("Agent: x #1"), call("m6", "10:00", "s2", out=100_000, branch="feature/2")])
write("s3.jsonl", [call("m7", "10:00", "s3", inp=5, model="mystery-9"), call("m8", "23:00", "s3", inp=1_000_000)])
# c1: the coordinator. Reviewer on PR 198 at two commits, a resume without news, a second reviewer on the same head.
pad = "x" * 130
launch = lambda i, d, p: (i, "Agent", {"subagent_type": "coordinator:reviewer", "description": d, "prompt": p})
c1 = [title("Coordinator: x"), call("c1", "10:00", "c1", inp=1_000_000, tools=[launch("L1", "Review contract", pad + " head of PR #198 at ddddd44")]),
    call("c2", "10:05", "c1", tools=[launch("L2", "Review PR 198 part B", "at ddddd44"), say("q1", "Round 2 of PR 198: head eeeee55", "rev1")]),
    call("c3", "10:06", "c1", tools=[say("q2", "Send the verdict for eeeee55 now", "rev1"), say("q3", "PR ready: #10 fffff66", "x")])]
write("c1.jsonl", c1)
write("c1/subagents/agent-rev1.jsonl", [call("v1", "10:01", "c1", inp=1_000_000, model="claude-sonnet-5-5")],
      {"toolUseId": "L1", "agentType": "coordinator:reviewer"})
# c0: a fork of c1 that copies its messages (and its subagent, without the meta file). Sorts before c1.
write("c0.jsonl", c1 + [call("f1", "10:10", "c0")])
write("c0/subagents/agent-rev1.jsonl", [call("v1", "10:01", "c1", inp=1_000_000, model="claude-sonnet-5-5")])
pr = lambda n, head, title, body, files, merged="2026-01-02T12:00:00Z": {"number": n, "head": head, "base": "develop", "title": title,
    "body": body, "merged_at": merged, "files": files}
json.dump([pr(10, "feature/1", "feat: secret title (#1)", "Closes #1", [["a.py", 100], ["pnpm-lock.yaml", 900], ["data/x.csv", 50]]),
    pr(11, "feature/2", "fix: two", "Part of o/x#2", [["b.py", 300], ["openapi.json", 7]]),
    pr(198, "feature/3", "feat: three", "Refs #3", [["c.py", 2000]]),
    pr(12, "release/v1", "Release v1", "", [["a.py", 9999]]), pr(13, "backmerge/v1", "Back-merge v1", "", [["a.py", 9999]]),
    pr(14, "feature/9", "feat: open", "", [], None)], open(os.path.join(tmp, "prs.json"), "w"))
PY

run() { python3 -I "$script" report "$tmp/t" --since 2026-01-02T09:00:00Z --until 2026-01-02T20:00:00Z --prs "$tmp/prs.json" "$@"; }
run --json > "$tmp/out.json"
check() {
  local name="$1"
  if python3 -I -c '
import json, sys
o = json.load(open(sys.argv[1])); s = o["summary"]; d = o["data"]
issues = {e["issue"]: e for e in o["issues"]}; prs = {p["pr"]: p for p in o["prs"]}
na = {e["id"]: e for e in o["not_attributable"]}; ses = {e["id"]: e for e in o["sessions"]}
near = lambda a, b: abs(a - b) < 1e-4
exec(sys.argv[2])' "$tmp/out.json" "$2"; then ok "$name"; else bad "$name"; fi
}
check "streamed duplicate counts once, last usage wins" 'assert issues[1]["calls"] == 3 and near(issues[1]["cost"], 4 + .02 + .06), issues[1]'
check "same-session Next splits the cost by issue" 'assert ses["s1"]["issues"] == [1, 2] and near(issues[2]["cost"], .4*5 + .6*8), issues[2]'
check "effort comes from the transcript, per call" 'assert ses["s1"]["runs"]["claude-opus-5-5/high"]["calls"] == 1 and ses["s1"]["runs"]["claude-opus-5-5/medium"]["calls"] == 3, ses["s1"]'
check "over 250k is the cost of the calls above it" 'assert near(issues[1]["over"], 4.08) and near(issues[2]["over"], 6.8) and near(s["agent_over_250k_share"], 10.88/12.88), s'
check "missing usage, synthetic, broken lines and unpriced models are listed" 'assert d["calls_without_usage"] == 1 and d["synthetic"] == 1 and d["unreadable_lines"] == 1 and d["unpriced_calls"] == {"mystery-9": 1}, d'
check "title and branch that disagree are not attributable" 'assert near(na["s2"]["cost"], 2) and "different issues" in na["s2"]["reason"], na'
check "forked copies count once, in the original" 'assert d["copied_calls_dropped"] == 4 and ses["c1"]["calls"] == 3 and ses["c0"]["calls"] == 1, d'
check "a reviewer of the coordinator goes to its PR issue, not a cut number" 'assert near(issues[3]["reviewer_cost"], 2) and issues[3]["cost"] == issues[3]["reviewer_cost"], issues'
check "nothing dropped: issues + not attributable = total" 'assert near(s["cost_on_issues"] + s["cost_not_attributable"], s["cost"]) and near(sum(e["cost"] for e in o["sessions"]), s["cost"]), s'
check "window: calls outside are not counted, the issue is marked partial" 'assert issues[1]["partial"] and not issues[2]["partial"] and "s3" in na and na["s3"]["calls"] == 1, issues'
check "review rounds: new commits only, two reviewers on one head are one" 'assert prs[198]["review_rounds"] == 2 and prs[10]["review_rounds"] == 0, prs'
check "ready heads: distinct, agents only, request blobs ignored" 'assert prs[10]["ready_heads"] == 2 and prs[11]["ready_heads"] == 1 and s["sessions_any_ready"] == 1 and s["sessions_2plus_prs"] == 1, (prs, s)'
check "generated lines are separate; release and back-merge are excluded" 'assert (prs[10]["hand_lines"], prs[10]["generated_lines"]) == (100, 950) and prs[12]["excluded"] and prs[13]["excluded"] and 14 not in prs and s["prs_merged"] == 3 and s["median_hand_lines"] == 300, prs'
check "kind: type and size" 'assert issues[1]["kind"] == "feature/S" and issues[2]["kind"] == "fix/M" and issues[3]["kind"] == "feature/XL", issues'
if grep -Eq 'secret|feature/1|a\.py|Agent: x|PR ready' "$tmp/out.json"; then bad "no titles, branches, paths or text in the output"; else ok "no titles, branches, paths or text in the output"; fi
text="$(run)"
grep -q '^| #1 | feature/S |' <<<"$text" && grep -q '^| 198 | 2000 | 0 | 2 | 0 |' <<<"$text" && grep -q '^| s1 | agent | 1 2 | claude-opus-5-5/medium (3), claude-opus-5-5/high (1) |' <<<"$text" && ok "text tables" || bad "text tables"
python3 -I "$script" report "$tmp/t" --since 2026-01-02T09:00:00Z --until 2026-01-02T20:00:00Z --json | python3 -I -c 'import json,sys; o=json.load(sys.stdin); assert o["prs"] == [] and o["issues"][0]["issue"] == 1' && ok "works without PR data" || bad "works without PR data"

# Second set: a fork that sorts after its original, nested subagents, bounds, several issues, a compacted session.
python3 -I - "$tmp" <<'PY'
import json, os, sys
tmp = sys.argv[1]
def call(mid, ts, sid, inp=0, cr=0, model="claude-opus-5-5", branch="b", tools=()):
    return {"type": "assistant", "timestamp": ts if "T" in ts else f"2026-01-02T{ts}Z", "sessionId": sid, "gitBranch": branch, "effort": "low",
            "message": {"role": "assistant", "id": mid, "model": model, "content": [
                {"type": "tool_use", "id": i, "name": n, "input": a} for i, n, a in tools],
                "usage": {"input_tokens": inp, "cache_read_input_tokens": cr}}}
title = lambda t: {"type": "custom-title", "customTitle": t}
def write(path, rows, meta=None):
    path = os.path.join(tmp, "u", path); os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "w").write("".join(json.dumps(r) + "\n" for r in rows))
    if meta: json.dump(meta, open(path[:-6] + ".meta.json", "w"))
agent = lambda i, kind, d: (i, "Agent", {"subagent_type": kind, "description": d, "prompt": "go"})
send = lambda i, to, text: (i, "SendMessage", {"to": to, "message": text})
M = 1_000_000
first = call("a1", "10:00:00.000", "a", inp=M, tools=[agent("A1", "helper", "look"), send("A2", "c", "PR ready: 10"), send("A3", "c", "PR ready: all done")])
write("a.jsonl", [title("Agent: x #1"), first])
write("a/subagents/agent-h1.jsonl", [call("h1", "10:01:00", "a", inp=M, tools=[agent("H2", "helper", "deeper")])], {"toolUseId": "A1", "agentType": "helper"})
write("a/subagents/agent-h2.jsonl", [call("h2", "10:02:00", "a", inp=M)], {"toolUseId": "H2", "agentType": "helper", "spawnDepth": 2})
# z: a fork of a, sorted after it, with its own title on the copied rows
write("z.jsonl", [title("Agent: x #77"), first, call("z1", "10:00:30", "z", inp=M)])
write("z/subagents/agent-h1.jsonl", [call("h1", "10:01:00", "a", inp=M)])
# bounds: the window is [09:00:00, 20:00:00); exactly 250,000 is not over; the long-prompt price starts above 100,000
write("b.jsonl", [title("Agent: x #2"), call("b1", "09:00:00.000", "b", cr=250_000), call("b2", "19:59:59.999", "b", cr=250_001),
    call("b3", "20:00:00", "b", inp=M), call("b4", "20:00:00.500", "b", inp=M), call("b5", "08:59:59.999", "b", inp=M),
    {**call("b6", "10:00:00", "b", inp=M), "timestamp": None}])
write("n.jsonl", [title("a question"), call("n1", "10:00:00", "n", inp=M), title("Coordinator: x"), call("n2", "10:01:00", "n", inp=M)])
write("h.jsonl", [title("Agent: x #3"), call("k1", "10:00:00", "h", inp=100_000, model="claude-haiku-5-5"),
    call("k2", "10:00:00", "h", inp=100_001, model="claude-haiku-5-5")])
write("m.jsonl", [title("Agent: x #4, #5"), call("m1", "10:00:00", "m", inp=M)])
write("r.jsonl", [title("Agent: x #6"), call("r1", "10:00:00", "r", inp=M, branch="release/v1")])  # an excluded PR's branch is no evidence
write("y.jsonl", [title("Agent: x #8"), call("y1", "10:00:00", "y", inp=5, model="mystery-9"), call("y2", "10:00:00", "y", inp=M)])
write("c.jsonl", [title("Coordinator: x"), call("c1", "10:00:00", "c", tools=[agent("C1", "coordinator:reviewer", "Review PR 10")]),
    call("c2", "11:00:00", "c", tools=[send("C2", "rv", "Re-review PR 11 too"), send("C3", "rv", "thanks, PR 11 is done")])])
write("c/subagents/agent-rv.jsonl", [call("v1", "10:01:00", "c", inp=M)], {"toolUseId": "C1", "agentType": "coordinator:reviewer"})
# a reviewer launched for a known PR and an unknown one: not attributable to the known PR's issue
write("c2.jsonl", [title("Coordinator: x"), call("d1", "10:00:00", "c2", tools=[agent("D1", "coordinator:reviewer", "Review PRs #13 and #999")])])
write("c2/subagents/agent-rv2.jsonl", [call("v2", "10:01:00", "c2", inp=M)], {"toolUseId": "D1", "agentType": "coordinator:reviewer"})
# compacted and resumed: the summary quotes a report and a title; old rows come again with their ids
old = call("p1", "10:00:00", "p", inp=M, tools=[send("P1", "c", "PR ready: #11 aaaaaa1")])
write("p.jsonl", [title("Agent: x #9"), old, {"type": "system", "subtype": "compact_boundary", "timestamp": "2026-01-02T10:30:00Z"},
    {"type": "user", "isCompactSummary": True, "timestamp": "2026-01-02T10:30:00Z", "message": {"role": "user", "content": "Agent: x #55\nPR ready: #56 bbbbbb2"}},
    old, title("Agent: x #9"), call("p2", "10:40:00", "p", inp=M, tools=[send("P2", "c", "PR ready: #11 cccccc3")])])
pr = lambda n, head, title, body, files: {"repo": "o/x", "number": n, "head": head, "base": "develop", "title": title, "body": body,
    "merged_at": "2026-01-02T12:00:00Z", "files": files}
json.dump([pr(10, "f/1", "one (#1)", "", [["a.py", 10], ["x/fixture.txt", 5]]), pr(11, "f/9", "nine", "Closes #9", [["a.py", 10]]),
    pr(12, "release/v1", "Version 1 (#60)", "", [["a.py", 10]]), pr(13, "f/8", "eight", "Closes #8", [["a.py", 10]]),
    pr(14, "f/2", "two", "Closes #2", [["a.py", 10]])],
    open(os.path.join(tmp, "uprs.json"), "w"))
PY
window=(--since 2026-01-02T09:00:00Z --until 2026-01-02T20:00:00Z)
python3 -I "$script" report "$tmp/u" "${window[@]}" --prs "$tmp/uprs.json" --generated 'fixture\.txt$' --json > "$tmp/out.json"
check "a fork sorted after its original: subagents and reports stay with the original" 'assert near(issues[1]["cost"], 12) and near(issues[77]["cost"], 4) and prs[10]["ready_heads"] == 1 and s["sessions_any_ready"] == 2, (issues.keys(), s)'
check "a PR-ready report with no number is counted in data, not as a PR" 'assert d["ready_without_pr"] == 1 and s["sessions_2plus_prs"] == 0, (d, s)'
check "a nested subagent follows its root session" 'assert ses["a/h2"]["issues"] == [1] and "a/h2" not in na'
check "window is [since, until) to the fraction; outside and timeless calls are counted" 'assert issues[2]["calls"] == 2 and d["calls_outside_window"] == 3 and d["calls_without_time"] == 1 and issues[2]["partial"], (issues[2], d)'
check "a session named after its first calls has its later role" 'assert ses["n"]["role"] == "coordinator" and near(sum(e["cost"] for e in o["not_attributable"] if e["id"] == "n"), 8)'
check "exactly 250,000 is not over" 'assert near(issues[2]["over"], .0500002), issues[2]'
check "long-prompt price only above the limit" 'assert near(issues[3]["cost"], .01 + .0500005), issues[3]'
check "a title with several issues is not attributable" 'assert "several issues" in na["m"]["reason"]'
check "a subagent on several issues is not attributable" 'assert "several issues" in na["c/rv"]["reason"], na'
check "an excluded PR is no evidence for its branch" 'assert near(issues[6]["cost"], 4) and "r" not in na'
check "unpriced work is marked; the median takes complete, priced issues with a merged PR" 'assert issues[8]["unpriced_calls"] == 1 and near(s["median_issue_cost_complete"], 10), (issues[8], s)'
check "a compacted, resumed session: rows once, its summary is no report" 'assert near(issues[9]["cost"], 8) and prs[11]["ready_heads"] == 2 and 55 not in issues, issues'
check "a resume that asks for no review is no round" 'assert prs[10]["review_rounds"] == 1 and prs[11]["review_rounds"] == 1, prs'
check "a subagent for a known and an unknown PR is not attributed to the known one" 'assert "c2/rv2" in na and near(issues[8]["cost"], 4), (na.keys(), issues[8])'
check "--generated adds a pattern" 'assert (prs[10]["hand_lines"], prs[10]["generated_lines"]) == (10, 5)'

python3 -I - "$script" "$tmp" <<'PY' && ok "reference, PR number and release forms" || bad "reference, PR number and release forms"
import importlib.util, json, os, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("pr", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
fails = []
def eq(got, want, what):
    if got != want: fails.append((what, got, want))
for text, want in [("PR ready: 198", [198]), ("PR ready: #198 abc1234", [198]), ("PR ready #7, head", [7]), ("PR-198 is up", [198]), ("PR198", []),
        ("PRs #10", [10]), ("PRs #10 and #11", [10, 11]), ("pull request #7", [7]), ("Review PR 198 part B", [198]), ("PR#10", [10]),
        ("PR ready: https://github.com/o/x/pull/32 (#9)", [32]), ("PR ready, CI green: #9 1.5b https://github.com/o/x/pull/32", [32]),
        ("PR ready: 5 fixes pushed", []), ("PR ready: 5 fixes (#12)", [12]), ("PR o/x#12", [12]), ("PR x#12", [12]), ("PR o/y#12", []),
        ("PR y#12, then PR 13", [13]), ("https://github.com/o/y/pull/3", []), ("see pull/44", [44]), ("PR 2 of #180", []), ("PR 2 of 4", []),
        ("PR 3.4 notes", []), ("PR 218 of o/x", [218]), ("PR #12 of o/other", [12]),
        ("PR ready (PR 198) head abc1234", [198]), ("PR ready: 198.", [198]), ("PR ready: 198 at abc1234", [198]), ("PR ready: 198 - CI green", [198]),
        ("PR ready for #5: PR #12", [12]), ("PR ready: 1.5 done", []), ("PR ready: 5 at the end", []), ("PRs #1/#2 (part 1)", [1, 2]), ("PR #10 (Closes #1)", [10]), ("no number", []), ("PR ready: 1234567 pushed", [])]:
    eq(m.pr_numbers(text, "o/x"), want, text)
def load(title="t", body="", head="f/1", base="develop"):
    path = os.path.join(sys.argv[2], "one.json")
    json.dump([{"repo": "o/x", "number": 500, "head": head, "base": base, "title": title, "body": body, "merged_at": None, "files": []}], open(path, "w"))
    return m.load_prs(path, None)[0][500]
for body, want in [("Closes #1, #2", {1, 2}), ("Closes #1 and #2", {1, 2}), ("Fixes #1, #2, and #3", {1, 2, 3}), ("Closes o/y#92", set()), ("Closes o/x#92", {92}),
        ("Refs https://github.com/o/x/issues/8", {8}), ("Refs https://github.com/o/y/issues/8", set()), ("Part of: #4\nCloses #5", {4, 5}),
        ("Closes #1, o/y#2 and #3", {1, 3}),
        ("Closes #1 / #2", {1, 2}), ("Closes #1/#2", {1, 2}), ("Closes #1 + #2", {1, 2}), ("Closes #1+#2", {1, 2}), ("Closes #1; #2", {1, 2}), ("Closes #1;#2", {1, 2}),
        ("Closes #1 #2", {1, 2}), ("Closes #1 (part 1) and #2", {1, 2}), ("Closes #1 (see #5), #2 (part 2); #3", {1, 2, 3}), ("Closes #1\n#2 is another", {1}),
        ("Closes #1 / o/y#2 + #3", {1, 3}), ("see #9", set()), ("discloses #9", set())]:
    eq(load(body=body)["refs"], want, body)
eq(load(title="work (#3, o/y#4)")["refs"], {3}, "title")
eq(m.pr_numbers(m.opening("x" * 153 + " PR #198 at")), [], "a cut number")
eq(load(title="after PR #500 (#3)")["refs"], {3}, "a PR is no issue")
for title, head, base, want in [("Release the lock on exit", "fix/lock", "develop", False), ("Release v1.2.0", "x", "main", True), ("chore: release 0.14.0", "x", "main", True),
        ("Sync", "develop", "main", True), ("Sync", "main", "develop", True), ("Merge main into develop", "x", "develop", True), ("t", "release/v1", "main", True),
        ("t", "release-1.2", "main", True), ("t", "release-lock-fix", "develop", False), ("t", "backmerge/v1", "develop", True), ("Back-merge v1 into develop", "x", "develop", True),
        ("Hotfix: login", "fix/login", "main", False), ("t", "main-menu", "develop", False), ("Merge duplicate rows", "feat/merge", "develop", False)]:
    eq(load(title=title, head=head, base=base)["excluded"], want, (title, head))
for ts, want in [("2026-01-02T00:00:00Z", True), ("2026-01-02T00:00Z", True), ("2026-01-02T00:00:00.5Z", True), ("2026-01-02T00:00:00+07:00", False), ("2026-01-02", False), ("2026-13-02T00:00:00Z", False), (None, False)]:
    eq(m.when(ts) is not None, want, ts)
import time
for text in ["x" * 20000, "a/" * 10000, "a-" * 10000, "#" * 20000, "PR " + "1" * 20000, "Closes " + "#1 " * 7000, "Closes " + "#1 (" * 5000]:
    t = time.time(); m.refs_in(text, "o/x"); m.pr_numbers(text, "o/x"); m.pr_numbers("PR ready: " + text, "o/x"); m.load_prs  # noqa
    import re as _re; _re.findall(m.KEYWORDS, text, _re.I)
    if time.time() - t > 1: fails.append(("slow on a long text", text[:12], time.time() - t))
# fetch: a gh that times out is a clean exit 1, not a traceback
import subprocess, types
def timeout(*a, **k): raise subprocess.TimeoutExpired("gh", 60)
m.subprocess.run = timeout
import contextlib, io
try:
  with contextlib.redirect_stderr(io.StringIO()):
    m.fetch(types.SimpleNamespace(since="2026-01-01T00:00:00Z", repo="o/x", out=os.path.join(sys.argv[2], "t.json")))
    fails.append(("a gh timeout", "no exit", 1))
except SystemExit as e:
    eq(e.code, 1, "a gh timeout exits 1")
for f in fails: print("  ", f)
sys.exit(bool(fails))
PY

refused() { # <name> <exit code> <text in stderr> <args...>
  local name="$1" code="$2" text="$3" rc=0; shift 3
  python3 -I "$script" "$@" > "$tmp/o" 2> "$tmp/e" || rc=$?
  [[ $rc -eq $code && ! -s "$tmp/o" ]] && grep -q -- "$text" "$tmp/e" && ! grep -q Traceback "$tmp/e" && ok "$name" || { bad "$name (exit $rc)"; cat "$tmp/e"; }
}
mkdir "$tmp/empty"
refused "missing folder exits 2" 2 "no such file" report "$tmp/nope" "${window[@]}"
refused "missing folder beside a good one exits 2" 2 "no such file" report "$tmp/u" "$tmp/nope" "${window[@]}"
refused "empty folder exits 2" 2 "no transcripts" report "$tmp/empty" "${window[@]}"
python3 -I "$script" report "$tmp/u" "$tmp/empty" "${window[@]}" 2>&1 >/dev/null | grep -q "no transcripts in .*empty" && ok "an empty folder beside a good one warns" || bad "an empty folder beside a good one warns"
refused "a +07:00 time exits 2" 2 "UTC" report "$tmp/u" --since 2026-01-02T09:00:00+07:00 --until 2026-01-02T20:00:00Z
refused "a window in the wrong order exits 2" 2 "in order" report "$tmp/u" --since 2026-01-03T09:00:00Z --until 2026-01-02T20:00:00Z
refused "a missing PR file exits 2" 2 "nope.json" report "$tmp/u" "${window[@]}" --prs "$tmp/nope.json"

# fetch, with a fake gh: two pages of PRs, two pages of files, a PR at the API's file limit, failures.
mkdir -p "$tmp/bin"
cat > "$tmp/bin/gh" <<'GH'
#!/usr/bin/env python3
import json, os, re, sys
path, mode = sys.argv[2], os.environ.get("GH_MODE", "")
if mode == "fail": sys.exit("HTTP 403: rate limit")
if mode == "html": print("<html>"); sys.exit()
page = int(re.search(r"[?&]page=(\d+)", path).group(1))
if "/files" in path:
    n = int(re.search(r"pulls/(\d+)", path).group(1))
    total = {1: 101, 2: 3000}.get(n, 1)
    print(json.dumps([{"filename": f"f{i}", "additions": 1, "deletions": 1} for i in range(total)][(page - 1) * 100:page * 100]))
else:
    prs = [{"number": i, "title": "t", "body": None, "head": {"ref": "h"}, "base": {"ref": "develop"}, "merged_at": "2026-01-02T00:00:00Z" if i < 4 else None,
            "updated_at": "2026-01-02T00:00:00Z"} for i in range(1, 102)] + [{"number": 900, "updated_at": "2025-01-01T00:00:00Z"}]
    print(json.dumps(prs[(page - 1) * 100:page * 100]))
GH
chmod +x "$tmp/bin/gh"
PATH="$tmp/bin:$PATH" python3 -I "$script" fetch o/x --since 2026-01-01T00:00:00Z --out "$tmp/f.json" >/dev/null 2> "$tmp/e"
python3 -I - "$tmp/f.json" <<'PY' && ok "fetch reads every page, keeps the window, names the repo" || bad "fetch reads every page, keeps the window, names the repo"
import json, sys
prs = {p["number"]: p for p in json.load(open(sys.argv[1]))}
assert sorted(prs) == list(range(1, 102)) and len(prs[1]["files"]) == 101 and prs[3]["files"] == [["f0", 2]] and prs[50]["files"] == [], len(prs)
assert prs[1]["repo"] == "o/x"
PY
grep -q "PR 2 lists 3000 files" "$tmp/e" && [[ $(grep -c warning "$tmp/e") -eq 1 ]] && ok "fetch warns at the file limit" || bad "fetch warns at the file limit"
export PATH="$tmp/bin:$PATH"
GH_MODE=fail refused "a gh failure shows its stderr, exit 1" 1 "HTTP 403: rate limit" fetch o/x --since 2026-01-01T00:00:00Z --out "$tmp/none.json"
grep -q 'timeout=60' "$script" && ok "gh has a timeout" || bad "gh has a timeout"
GH_MODE=html refused "a gh answer that is no JSON, exit 1" 1 "gh api" fetch o/x --since 2026-01-01T00:00:00Z --out "$tmp/none.json"
refused "fetch refuses a local time" 2 "UTC" fetch o/x --since 2026-01-01 --out "$tmp/none.json"
[[ ! -e "$tmp/none.json" ]] && ok "a failed fetch writes nothing" || bad "a failed fetch writes nothing"
python3 -I "$script" >/dev/null 2>&1 && bad "no argument exits non-zero" || ok "no argument exits non-zero"
echo "process-report: $pass passed, $failn failed"
[[ $failn -eq 0 ]]
