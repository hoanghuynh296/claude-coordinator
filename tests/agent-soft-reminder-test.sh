#!/usr/bin/env bash
# agent-soft-reminder.sh (#110): an agent of an opted-in unit past soft gets one line per turn,
# again only 50k later, and is never blocked. Every run must exit 0 and print nothing on stderr.
# Covers: levels; turn and growth limits; parallel tool calls; throttle; PROFILE Budgets and
# env; opt-in, coordinator, owner, subagent, off switch; fail-open; Antigravity; wiring.
# Temporary COORDINATOR_HOME.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
plugin="$root/plugins/coordinator"; hook="$plugin/hooks/agent-soft-reminder.sh"
w="$root/tests/.work/agent-soft"; rm -rf "${w:?}"; mkdir -p "$w/config/projects/p" "$w/bin" "$w/ledger/coordination" "$w/ledger2"
export COORDINATOR_HOME="$w/home" CLAUDE_CONFIG_DIR="$w/config" ANTIGRAVITY_BRAIN_DIR="$w/brain" COORDINATOR_SOFT_EVERY=0
unset COORDINATOR_SOFT_REMINDER SOFT_AT HARD_AT ROTATE_AT CONTEXT_WINDOW
touch "$w/ledger/COORDINATION.md" "$w/ledger2/COORDINATION.md"
git init -q -b feat "$w/unit"; U="$(cd "$w/unit" && pwd -P)"
git init -q -b feat "$w/other"; O="$(cd "$w/other" && pwd -P)"   # not opted in
bash "$plugin/scripts/install-guards.sh" --agent Demo "$U" >/dev/null
git -C "$U" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$U" worktree add -q "$U/.wt" -b wt; W="$U/.wt"

pass=0; failn=0
ok()  { pass=$((pass+1)); echo "PASS $1"; }
bad() { failn=$((failn+1)); printf 'FAIL %s\n%s\n' "$1" "${2:-}"; }
has() { [[ "$3" == *"$2"* ]] && ok "$1" || bad "$1 (want: $2)" "$3"; }
none() { [[ -z "$2" ]] && ok "$1" || bad "$1 (want no output)" "$2"; }
eq()  { [[ "$3" == "$2" ]] && ok "$1" || bad "$1 (want: $2)" "$3"; }

line='Your coordinator is the session **Coordinator: Demo**; you report to it by message.'
tp() { printf '%s' "$w/config/projects/p/$1.jsonl"; }
usage() { printf '{"type":"assistant","message":{"usage":{"input_tokens":10,"cache_read_input_tokens":%d}}}\n' "$(( $2 - 10 ))" >>"$(tp "$1")"; }
agent() { printf '{"type":"user","message":{"role":"user","content":"# Agent brief\\n%s"}}\n' "$line" >"$(tp "$1")"; usage "$1" "$2"; }
run() { # stdin -> hook; a non-zero exit or any stderr is printed, so no "none" passes over it
  local out rc=0
  out="$(/bin/bash "$hook" "$@" 2>"$w/err")" || rc=$?
  printf '%s' "$out"; [[ $rc -eq 0 && ! -s "$w/err" ]] || printf 'rc=%s stderr=%s' "$rc" "$(cat "$w/err")"
}
prompt() { printf '{"session_id":"%s","transcript_path":"%s","cwd":"%s","hook_event_name":"UserPromptSubmit","prompt":"x"}' "$1" "$(tp "$1")" "${2:-$U}" | run prompt; }
tool() { printf '{"session_id":"%s","transcript_path":"%s","cwd":"%s","hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"ls"}%s}' "$1" "$(tp "$1")" "${2:-$U}" "${3:-}" | run tool; }

echo "--- levels, once per turn, growth"
agent a1 249000
none "below soft: silent (prompt)"            "$(prompt a1)"
none "below soft: silent (tool)"              "$(tool a1)"
usage a1 262000
out="$(tool a1)"
has  "past soft mid-turn: one line"           'Agent at 262k / soft 250k (rule 12 of your brief)' "$out"
has  "asks to finish, take no new issue"      'finish the current issue (PR, gate green) and take no new one' "$out"
has  "added context, not a decision"          '{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":' "$out"
[[ "$out" != *decision* && "$out" != *'"continue"'* ]] && ok "no block field" || bad "block field" "$out"
python3 -I -c 'import json,sys; json.loads(sys.argv[1])' "$out" && ok "valid JSON" || bad "JSON" "$out"
usage a1 320000
none "same turn, 58k more: silent"            "$(tool a1)"
has  "next turn, grown 58k: again, as a prompt" '"hookEventName":"UserPromptSubmit","additionalContext":"Agent at 320k / soft 250k' "$(prompt a1)"
none "... once in that turn"                  "$(tool a1)"
usage a1 369000
none "next turn, grown 49k: silent (prompt)"  "$(prompt a1)"
none "... and tool"                           "$(tool a1)"
usage a1 410000
out="$(tool a1)"
has  "past hard: the hard text"               'Agent at 410k / hard 400k' "$out"
has  "hard: asks for blocked: rotate"         'report \"blocked: rotate\"' "$out"
none "hard line given: silent in that turn"   "$(usage a1 900000; tool a1)"
agent h1 380000; has "380k: the soft line"    'Agent at 380k / soft' "$(prompt h1)"
usage h1 399999; none "still soft, same turn: silent" "$(tool h1)"
usage h1 405000; has "380k -> 405k: hard at once, in the same turn" 'Agent at 405k / hard 400k' "$(tool h1)"
usage h1 425000; none "then silent: once in the turn" "$(tool h1)"
none "next turn, 20k more: silent"            "$(prompt h1)"
usage h1 456000; has "51k past the hard line, same turn" 'Agent at 456k / hard' "$(tool h1)"
agent h2 260000; tool h2 >/dev/null; usage h2 900000
has  "one long turn 260k -> 900k: hard line"  'Agent at 900k / hard' "$(tool h2)"
agent h3 380000; prompt h3 >/dev/null; usage h3 401000
has  "a crossing seen by a prompt"            '"UserPromptSubmit","additionalContext":"Agent at 401k / hard' "$(prompt h3)"
usage h3 300000; none "hard compacted to 300k: silent" "$(prompt h3)"
usage h3 345000; none "45k above that: silent" "$(prompt h3)"
usage h3 351000; has  "51k above that: soft line" 'Agent at 351k / soft' "$(prompt h3)"
agent h4 260000; tool h4 >/dev/null; usage h4 410000
for i in 1 2 3 4; do tool h4 >"$w/par.$i" & done; wait
eq   "parallel calls at the crossing: one hard line" 1 "$(cat "$w"/par.* | grep -o 'Agent at' | wc -l | tr -d ' ')"
bound='{"type":"system","subtype":"compact_boundary","content":"Conversation compacted"}'
summ='{"type":"user","isCompactSummary":true,"message":{"role":"user","content":"This session is being continued"}}'
agent k1 420000; printf '%s\n%s\n' "$bound" "$summ" >>"$(tp k1)"
none "compacted, no usage since: silent"      "$(prompt k1)"
agent k2 420000; printf '%s\n' "$summ" >>"$(tp k2)"; none "... a summary alone" "$(prompt k2)"
agent k3 420000; printf '%s\n' "$bound" >>"$(tp k3)"; none "... a boundary alone" "$(prompt k3)"
printf '{"type":"assistant","isSidechain":true,"message":{"usage":{"input_tokens":5}}}\n' >>"$(tp k1)"
none "a subagent's usage does not count"      "$(prompt k1)"
usage k1 30000; none "after it, small: silent" "$(prompt k1)"
usage k2 255000; has "after it, past soft: line" 'Agent at 255k / soft' "$(prompt k2)"
agent z1 260000; prompt z1 >/dev/null
printf '{"type":"assistant","message":{"usage":{"input_tokens":0,"cache_read_input_tokens":0}}}\n' >>"$(tp z1)"
none "a zero usage: silent"                   "$(prompt z1)"
usage z1 261000; none "... and soft-at is kept" "$(prompt z1)"
usage a1 100000; none "compacted below soft: silent" "$(prompt a1)"
usage a1 251000; has "past soft again: line"  'Agent at 251k / soft 250k' "$(tool a1)"
agent a2 260000
for i in 1 2 3 4; do tool a2 >"$w/par.$i" & done; wait
eq   "parallel tool calls: one line"          1 "$(cat "$w"/par.* | grep -o 'Agent at' | wc -l | tr -d ' ')"
agent a3 200000
export COORDINATOR_SOFT_EVERY=3600
none "tool below soft measures"               "$(tool a3)"
usage a3 260000
none "measured less than EVERY ago: silent"   "$(tool a3)"
has  "a prompt measures anyway"               'Agent at 260k' "$(prompt a3)"
agent a5 260000; has "EVERY=08 is eight, not octal" 'Agent at 260k' "$(COORDINATOR_SOFT_EVERY=08 tool a5)"
unset COORDINATOR_SOFT_EVERY; agent a4 200000; tool a4 >/dev/null; usage a4 260000
none "default throttle"                       "$(tool a4)"
export COORDINATOR_SOFT_EVERY=0

echo "--- who gets it"
agent b1 300000; agent b2 300000; agent coord 300000; agent b4 300000; agent b5 300000
none "not opted in: silent"                   "$(prompt b1 "$O")"
none "outside git: silent"                    "$(prompt b1 /)"
[[ ! -e "$COORDINATOR_HOME/state/b1" ]] && ok "not opted in: no state written" || bad "state written"
none "subagent (agent_id): silent"            "$(tool b2 "$U" ',"agent_id":"x1","agent_type":"Explore"')"
none "switched off"                           "$(COORDINATOR_SOFT_REMINDER=off prompt b2)"
has  "a worktree of the unit"                 'Agent at 300k' "$(prompt b2 "$W")"
bash "$plugin/scripts/register.sh" coord "$w/ledger" "$U" >/dev/null
none "registered coordinator: silent"         "$(prompt coord)"
{ printf '{"type":"user","message":{"role":"user","content":"fix the typo"}}\n'
  printf '{"type":"attachment","attachment":{"content":"%s"}}\n' "$line"
  printf '{"type":"user","isMeta":true,"message":{"content":"%s"}}\n' "$line"
  printf '{"type":"user","message":{"content":[{"type":"tool_result","content":"%s"}]}}\n' "$line"; } >"$(tp owner)"; usage owner 300000
none "owner session (line only in attachments, meta, tool result): silent" "$(prompt owner)"
printf '{"type":"user","message":{"content":"Your coordinator is the session **Coordinator: Demo Two**."}}\n' >"$(tp b3)"; usage b3 300000
[[ ! -e "$COORDINATOR_HOME/state/owner" ]] && ok "owner prompt: no state written" || bad "owner state written"
none "owner tool call: silent"                "$(tool owner)"
eq   "owner tool call: only the time stamp"   soft-checked "$(ls "$COORDINATOR_HOME/state/owner")"
none "agent of another coordinator: silent"   "$(prompt b3)"
mkdir -p "$COORDINATOR_HOME/state/owner"; echo "1 ready - abc" >"$COORDINATOR_HOME/state/owner/reports"
has  "a sent report marks an agent"           'Agent at 300k' "$(prompt owner)"

echo "--- thresholds"
prof() { printf '# P\n\n## Budgets\n\n- Context, soft: %s. Hard: %s.\n- Coordinator: soft 10k, hard 20k.\n' "$1" "$2"; }
prof 120k 200k >"$w/ledger/coordination/PROFILE.md"
agent c1 130000; has "PROFILE Budgets of the coordinator that lists the clone" 'Agent at 130k / soft 120k' "$(prompt c1)"
agent c2 130000; has "... from a worktree"     'Agent at 130k / soft 120k' "$(prompt c2 "$W")"
agent c3 130000; none "SOFT_AT wins over it"   "$(SOFT_AT=150k prompt c3)"
prof lots 255k >"$w/ledger/coordination/PROFILE.md"; agent c4 260000
has  "a soft without a number: default"        'Agent at 260k / hard 255k' "$(prompt c4)"
prof 300k 200k >"$w/ledger/coordination/PROFILE.md"; agent c5 260000
has  "a Budgets section check-context refuses: defaults" 'Agent at 260k / soft 250k' "$(prompt c5)"
prof 120k 200k >"$w/ledger/coordination/PROFILE.md"; cp "$w/ledger/coordination/PROFILE.md" "$w/ledger2/PROFILE.md"
bash "$plugin/scripts/register.sh" coord2 "$w/ledger2" "$U" >/dev/null
agent c6 130000; none "two ledgers list the clone: defaults" "$(prompt c6)"
rm -rf "$w/ledger2"
agent c7 130000; has "a ledger that is gone does not count" 'soft 120k' "$(prompt c7)"
rm -f "$w/ledger/coordination/PROFILE.md"
mkdir -p "$w/ledger3"; prof 110k 200k >"$w/ledger3/PROFILE.md"; touch "$w/ledger3/COORDINATION.md"
bash "$plugin/scripts/register.sh" coord3 "$w/ledger3" "$W" >/dev/null
agent c8 130000; has "the worktree itself is the registered unit" 'soft 110k' "$(prompt c8 "$W")"
agent c9 130000; none "... not for the main checkout" "$(prompt c9)"
agent c10 130000; has "exported CDPATH, relative script path" 'soft 110k' "$(cd "$plugin" && hook=hooks/agent-soft-reminder.sh CDPATH="$plugin" prompt c10 "$W")"

echo "--- fails open"
none "no transcript"                           "$(prompt ghost)"
agent d1 300000; printf '{"type":"user","message":{"content":"%s"}}\n' "$line" >"$(tp d2)"
none "no usage in the transcript"              "$(prompt d2)"
printf '{"type":"user","message":{"content":"%s"}}\n[1]\nnot json\n' "$line" >"$(tp d3)"; usage d3 300000
none "a transcript check-context cannot read"  "$(prompt d3)"
none "bad SOFT_AT"                             "$(SOFT_AT=abc prompt d1)"
none "empty input"                             "$(printf '' | run prompt)"
none "input is not JSON"                       "$(printf 'x"y' | run tool)"
none "session id with a path"                  "$(printf '{"session_id":"../x","cwd":"%s"}' "$U" | run prompt)"
mkdir -p "$w/nogit"; for c in bash cat dirname sed grep date mkdir rm rmdir jq; do p="$(command -v $c)" && ln -sf "$p" "$w/nogit/$c"; done
none "no git, no python3"                      "$(PATH="$w/nogit" prompt d1)"
ln -sf "$(command -v git)" "$w/nogit/git"
none "no python3"                              "$(PATH="$w/nogit" prompt d1)"
: >"$w/file"; none "state cannot be written"   "$(COORDINATOR_HOME="$w/file" prompt d1)"
echo junk >"$COORDINATOR_HOME/state/d1/soft-at" 2>/dev/null || { mkdir -p "$COORDINATOR_HOME/state/d1"; echo junk >"$COORDINATOR_HOME/state/d1/soft-at"; }
none "broken state: silent"                    "$(prompt d1)"; rm -f "$COORDINATOR_HOME/state/d1/soft-at"
has  "the same session is reminded otherwise"  'Agent at 300k' "$(prompt d1)"
mkdir -p "$w/kit/hooks"; cp "$hook" "$w/kit/hooks/"; printf 'if\n' >"$w/kit/hooks/lib.sh"; rc=0
out="$(printf '{}' | /bin/bash "$w/kit/hooks/agent-soft-reminder.sh" prompt 2>&1)" || rc=$?
eq   "a broken lib.sh: exit 0, no output"      "0:" "$rc:$out"
for l in 'exit 2' 'x="$unset_variable"'; do
  printf '%s\n' "$l" >"$w/kit/hooks/lib.sh"; rc=0
  out="$(printf '{}' | /bin/bash "$w/kit/hooks/agent-soft-reminder.sh" prompt 2>&1)" || rc=$?
  eq "a fatal error ($l): still exit 0, no output" "0:" "$rc:$out"
done
agent d4 300000; has "python3 json path"       'Agent at 300k' "$(COORDINATOR_NO_JQ=1 prompt d4)"

echo "--- Antigravity (PreInvocation; transcript with usage records)"
agt() { local g="$w/brain/$1/.system_generated/logs"; mkdir -p "$g"; printf '{"type":"USER_INPUT","content":"%s"}\n{"type":"PLANNER_RESPONSE","input_tokens":%d}\n' "$2" "$3" >>"$g/transcript.jsonl"; }
pre() { printf '{"conversationId":"%s","cwd":"%s","hookEventName":"PreInvocation","lastUserInput":"x"}' "$1" "$U" | run; }
agt g1 "$line" 260000
has  "AG: injectSteps"                         '{"injectSteps":[{"systemMessage":{"systemMessage":"Agent at 260k / soft 250k' "$(pre g1)"
printf '{"type":"PLANNER_RESPONSE","input_tokens":320000}\n' >>"$w/brain/g1/.system_generated/logs/transcript.jsonl"
eq   "AG: same turn, grown: {}"                '{}' "$(pre g1)"
agt g1 next 321000
has  "AG: next turn, grown: again"             'Agent at 321k' "$(pre g1)"
agt g2 "fix it" 300000
eq   "AG: owner session: {}"                   '{}' "$(pre g2)"
agt g3 "$line" 300000
eq   "AG: switched off: {}"                    '{}' "$(COORDINATOR_SOFT_REMINDER=off pre g3)"
out="$(printf '{"conversationId":"g3","cwd":"%s","hookEventName":"PreInvocation","lastUserInput":"x"}' "$U" | bash "$plugin/hooks/ag-chain.sh" prompt kit-notice.sh agent-soft-reminder.sh)"
has  "AG: through ag-chain"                    '{"injectSteps":[{"systemMessage":{"systemMessage":"Agent at 300k' "$out"
mkdir -p "$w/brain/g4/.system_generated/logs"; printf '{"type":"USER_INPUT","content":"%s"}\n' "$line" >"$w/brain/g4/.system_generated/logs/transcript.jsonl"
eq   "AG: transcript without usage: {}"        '{}' "$(pre g4)"

echo "--- wiring"
python3 -I - "$plugin" <<'PY' && ok "wired: prompt and Bash on Claude Code, PreInvocation on Antigravity, no Stop, no PreToolUse" || bad "wiring"
import json, os, sys
p = sys.argv[1]; n = "agent-soft-reminder.sh"
h = json.load(open(os.path.join(p, "hooks", "hooks.json")))["hooks"]
got = [(ev, e.get("matcher"), x["command"].rsplit(" ", 1)[1]) for ev in h for e in h[ev] for x in e["hooks"] if n in x["command"]]
assert sorted(got, key=str) == [("PostToolUse", "Bash", "tool"), ("UserPromptSubmit", None, "prompt")], got
a = json.load(open(os.path.join(p, "hooks.json")))["coordinator-hooks"]
for e in h["UserPromptSubmit"] + h["PostToolUse"]:
    assert all(x["timeout"] == 15 for x in e["hooks"] if n in x["command"])
assert a["PreInvocation"][0]["command"].endswith(n) and a["PreInvocation"][0]["timeout"] == 70   # last in the chain
assert [ev for ev in a if n in json.dumps(a[ev])] == ["PreInvocation"]
PY

echo "---"
rm -rf "${w:?}"
echo "passed $pass, failed $failn"
[[ $failn -eq 0 ]]
