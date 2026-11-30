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
python3 -I "$script" report "$tmp/t" --json | python3 -I -c 'import json,sys; o=json.load(sys.stdin); assert o["prs"] == [] and o["issues"][0]["issue"] == 1' && ok "works without PR data" || bad "works without PR data"

mkdir -p "$tmp/bin"
cat > "$tmp/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$2" in
  */files*) echo '[{"filename":"a.py","additions":3,"deletions":4}]' ;;
  *"&page=1") echo '[{"number":7,"title":"t","body":null,"head":{"ref":"h"},"base":{"ref":"develop"},"merged_at":"2026-01-02T00:00:00Z","updated_at":"2026-01-02T00:00:00Z"},{"number":6,"updated_at":"2025-01-01T00:00:00Z"}]' ;;
esac
GH
chmod +x "$tmp/bin/gh"
PATH="$tmp/bin:$PATH" python3 -I "$script" fetch o/x --since 2026-01-01T00:00:00Z --out "$tmp/f.json" >/dev/null \
  && grep -q '"files": \[\["a.py", 7\]\]' "$tmp/f.json" && ! grep -q '"number": 6' "$tmp/f.json" && ok "fetch keeps the window's PRs and files" || bad "fetch keeps the window's PRs and files"
python3 -I "$script" >/dev/null 2>&1 && bad "no argument exits non-zero" || ok "no argument exits non-zero"
echo "process-report: $pass passed, $failn failed"
[[ $failn -eq 0 ]]
