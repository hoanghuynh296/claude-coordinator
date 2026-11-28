#!/usr/bin/env bash
# scripts/stall-check.sh (#59) on throwaway repos: what is at risk, active, reported, the ledger
# row, the ASK -> OWNER escalation and its reset, protected branches, group roots, --dry-run;
# report-sent.sh recording the worktree; hooks/stall-notice.sh on Claude Code (Antigravity:
# parity-test.sh). Temporary COORDINATOR_HOME; the real one is untouched.
set -uo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
plugin="$root/plugins/coordinator"; sc="$plugin/scripts/stall-check.sh"
w="$root/tests/.work/stall"; rm -rf "${w:?}"; mkdir -p "$w"
export COORDINATOR_HOME="$w/home" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset COORDINATOR_STALL_MINUTES COORDINATOR_STALL_EVERY COORDINATOR_STALL_CHECK
pass=0; failn=0
ok()  { pass=$((pass+1)); echo "PASS $1"; }
bad() { failn=$((failn+1)); printf 'FAIL %s\n%s\n' "$1" "${2:-}"; }
has() { [[ "$2" == *"$3"* ]] && ok "$1" || bad "$1 (want: $3)" "$2"; }
hasnt() { [[ "$2" != *"$3"* ]] && ok "$1" || bad "$1 (unwanted: $3)" "$2"; }

OLD=202601010000
git init -q --bare "$w/remote.git"
git init -q -b main "$w/units/app"; U="$(cd "$w/units/app" && pwd -P)"
git -C "$U" remote add origin "$w/remote.git"
GIT_AUTHOR_DATE=2026-01-01T00:00:00 GIT_COMMITTER_DATE=2026-01-01T00:00:00 git -C "$U" commit -q --allow-empty -m init; git -C "$U" push -q origin main
wt() { # <name> <branch>: a pushed worktree
  git -C "$U" worktree add -q "$U/.claude/worktrees/$1" -b "$2" >/dev/null 2>&1
  git -C "$U/.claude/worktrees/$1" push -q origin "$2" >/dev/null 2>&1
  (cd "$U/.claude/worktrees/$1" && pwd -P)
}
age() { # <worktree>: make every trace of work old
  find "$1" -path '*/.git' -prune -o -print0 | xargs -0 touch -h -t "$OLD"
  local p; for p in $(git -C "$1" rev-parse --git-path index --git-path logs/HEAD); do
    case "$p" in /*) ;; *) p="$1/$p" ;; esac; [[ -e "$p" ]] && touch -t "$OLD" "$p"; done
}
oldcommit() { (cd "$1" && GIT_AUTHOR_DATE="2026-01-01T00:00:00" GIT_COMMITTER_DATE="2026-01-01T00:00:00" git commit -q --allow-empty -m "$2"); }
run() { bash "$sc" "$@" 2>&1; }

echo "--- what is at risk"
A="$(wt a claude/11-alpha)"; B="$(wt b claude/12-beta)"; C="$(wt c claude/13-gamma)"
age "$A"
o="$(run "$U")"
has "clean and pushed -> nothing at risk" "$o" "stall-check: 0 worktree(s) at risk, 0 ask"
echo x >"$B/new.txt"
o="$(run "$U")"
has "fresh uncommitted change -> at risk, active, no ask" "$o" "1 worktree(s) at risk, 0 ask"
age "$B"
o="$(run "$U")"
has "uncommitted, idle 30+ min, no report -> ASK" "$o" "ASK app claude/12-beta $B: 1 uncommitted, 0 unpushed"
has "ASK says no report" "$o" "no report; in progress: -"
oldcommit "$C" "local only"; age "$C"
o="$(run "$U")"
has "unpushed commit, clean, idle -> ASK" "$o" "ASK app claude/13-gamma $C: 0 uncommitted, 1 unpushed"
has "the earlier ask waits" "$o" "WAITING app claude/12-beta"
o="$(run "$U" --quiet)"
[[ -z "$o" ]] && ok "--quiet: only ASK and OWNER lines (none now)" || bad "--quiet printed" "$o"

S="$(wt s claude/16-symlink)"; ln -s "$w" "$S/node_modules"; age "$S"
o="$(run "$U")"; hasnt "an untracked symlink (node_modules) is no work" "$o" "claude/16-symlink"

echo "--- escalation"
f="$(grep -l "path=$B" "$COORDINATOR_HOME"/stall/*)"
sed -i.bak "s/^asked=.*/asked=$(( $(date +%s) - 1900 ))/" "$f"
o="$(run "$U" --quiet)"
has "no answer 30 min after the ask -> OWNER" "$o" "OWNER app claude/12-beta"
has "OWNER says how long ago" "$o" "asked 31m ago, no answer"
o="$(run "$U")"
has "owner told -> ESCALATED, not repeated" "$o" "ESCALATED app claude/12-beta"
hasnt "no second OWNER line" "$o" "OWNER app"
echo y >>"$B/new.txt"
o="$(run "$U")"
[[ ! -f "$f" ]] && ok "the worker works again -> escalation cleared" || bad "state kept after new work" "$o"
age "$B"; o="$(run "$U")"
has "stalled again -> a new ASK" "$o" "ASK app claude/12-beta"

echo "--- reports (report-sent.sh records the worktree)"
printf '{"session_id":"agent-c","cwd":"%s","hook_event_name":"PostToolUse","tool_name":"SendMessage","tool_input":{"to":"Coordinator: p","message":"blocked: waiting for #4"}}' "$C" \
  | bash "$plugin/hooks/report-sent.sh" >/dev/null
[[ "$(cat "$COORDINATOR_HOME/state/agent-c/worktree" 2>/dev/null)" == "$C" ]] && ok "report-sent.sh records the worktree" \
  || bad "no worktree recorded" "$(ls -R "$COORDINATOR_HOME/state" 2>&1)"
o="$(run "$U")"
hasnt "a report since the last work -> not stalled" "$o" "claude/13-gamma"
printf '1735689600 ready - abc1234\n' >"$COORDINATOR_HOME/state/agent-c/reports"   # 2025-01-01
o="$(run "$U")"
has "a report older than the last work -> stalled, the report age shown" "$o" "claude/13-gamma"; has "the report age is shown" "$o" "last report "

mkdir -p "$COORDINATOR_HOME/state/old-agent"
printf '%s ready - %s\n' "$(date +%s)" "$(git -C "$C" rev-parse --short=7 HEAD)" >"$COORDINATOR_HOME/state/old-agent/reports"
mv "$COORDINATOR_HOME/state/agent-c" "$w/agent-c.saved"
o="$(run "$U")"; hasnt "a report from an older kit (no worktree file) naming the HEAD counts" "$o" "claude/13-gamma"
N="$U/.claude/worktrees/n"; git -C "$U" worktree add -q "$N" -b claude/15-never-pushed >/dev/null 2>&1; N="$(cd "$N" && pwd -P)"
oldcommit "$N" "local"; age "$N"
printf '%s ready - %s\n' "$(date +%s)" "$(git -C "$N" rev-parse --short=7 HEAD)" >"$COORDINATOR_HOME/state/old-agent/reports"
o="$(run "$U")"; hasnt "an older kit's report naming the HEAD of a never-pushed branch counts" "$o" "claude/15-never-pushed"
git -C "$U" worktree remove --force "$N"
rm -rf "$COORDINATOR_HOME/state/old-agent"; mv "$w/agent-c.saved" "$COORDINATOR_HOME/state/agent-c"
o="$(printf '{"conversationId":"ag-c","workspacePaths":["%s"],"hookEventName":"PostToolUse","toolCall":{"id":"t","name":"send_message","args":{"Message":"blocked: x"}}}' "$B" | bash "$plugin/hooks/report-sent.sh")"
[[ "$o" == '{}' && "$(cat "$COORDINATOR_HOME/state/ag-c/worktree" 2>/dev/null)" == "$B" ]] && ok "Antigravity: report-sent.sh records the worktree from workspacePaths" \
  || bad "Antigravity worktree not recorded" "$o"
rm -rf "$COORDINATOR_HOME/state/ag-c"

echo "--- the ledger row, protected branches, group root, dry run"
mkdir -p "$w/ledger"
printf '| Unit | Released | Integration ahead by | In progress | Blocked on |\n|---|---|---|---|---|\n| app | v1 | 0 | #12 Agent: app-beta | nothing |\n| web | v1 | 0 | - | nothing |\n' >"$w/ledger/COORDINATION.md"
o="$(run "$U" --ledger "$w/ledger")"
has "--ledger: an in-progress issue is checked, with its cell" "$o" "claude/12-beta $B: 1 uncommitted, 0 unpushed"
has "--ledger: the cell names the worker" "$o" "in progress: #12 Agent: app-beta"
hasnt "--ledger: a branch of no in-progress issue is skipped" "$o" "claude/13-gamma"
lrow() { printf '| Unit | Released | Integration ahead by | In progress | Blocked on |\n|---|---|---|---|---|\n%s' "$1" >"$w/ledger/COORDINATION.md"; }
lrow $'| web | v1 | 0 | #12 Agent: web-x | nothing |\n| app | v1 | 0 | #11 Agent: app-a | nothing |\n'
o="$(run "$U" --ledger "$w/ledger")"; hasnt "--ledger: #12 in another unit's row does not count" "$o" "claude/12-beta"
lrow $'| app | v1 | 0 | #12 merged; PR #12 open | nothing |\n'
o="$(run "$U" --ledger "$w/ledger")"; hasnt "--ledger: \"#12 merged\" and \"PR #12\" are not in progress" "$o" "claude/12-beta"
lrow $'| kit | v1 | 0 | #12 Agent: kit-b | nothing |\n'
o="$(run "$U" --ledger "$w/ledger")"; hasnt "--ledger: an unknown unit name does not count" "$o" "claude/12-beta"
printf '| Unit | Repo / path | Owns |\n|---|---|---|\n| kit | `o/app` | x |\n' >"$w/ledger/PROFILE.md"
o="$(run "$U" --ledger "$w/ledger")"; has "--ledger: PROFILE.md maps the unit to this repo" "$o" "in progress: #12 Agent: kit-b"
rm -f "$w/ledger/PROFILE.md"; mkdir -p "$w/ledger/coordination"
lrow $'| coordinator-kit | v1 | 0 | #12 Agent: kit-b | nothing |\n'
printf '| Unit | Repo / path | Owns |\n|---|---|---|\n| coordinator-kit | `hoanghuynh296/claude-coordinator`, `../units/app` | the kit |\n' >"$w/ledger/coordination/PROFILE.md"
o="$(run "$U" --ledger "$w/ledger")"; has "--ledger: coordination/PROFILE.md, two values, a path relative to the ledger" "$o" "in progress: #12 Agent: kit-b"
rm -rf "$w/ledger/coordination"
lrow $'| app | v1 | 0 | #57 #12 #38 #55 #10 #54 merged; #59 working; then #12 | nothing |\n'
o="$(run "$U" --ledger "$w/ledger")"; hasnt "--ledger: a run of numbers before \"merged\" and \"then #N\" are not in progress" "$o" "claude/12-beta"
lrow $'| app | v1 | 0 | #11, #13 and #9 merged; #12 working | nothing |\n'
o="$(run "$U" --ledger "$w/ledger")"; has "--ledger: the working issue after a merged run still counts" "$o" "claude/12-beta"
H="$(wt h claude/14-hex-95b239)"; echo h >"$H/f"; age "$H"
lrow $'| app | v1 | 0 | #239 Agent: app-h; #95 Agent: app-i | nothing |\n'
o="$(run "$U" --ledger "$w/ledger")"; hasnt "--ledger: only the branch's leading number counts (no hex suffix)" "$o" "claude/14-hex"
lrow $'| app | v1 | 0 | #12 Agent: app-beta | nothing |\n| web | v1 | 0 | - | nothing |\n'
echo z >"$U/dirty-main.txt"; age "$U"
git -C "$U" worktree add -q "$U/.claude/worktrees/r" -b release/1.0 >/dev/null 2>&1; echo r >"$U/.claude/worktrees/r/x"; age "$U/.claude/worktrees/r"
o="$(run "$U")"
hasnt "main is never checked" "$o" " main "
hasnt "release/* is never checked" "$o" "release/1.0"
o="$(run "$w/units")"
has "a folder of repos -> the repos inside are checked" "$o" "app claude/13-gamma"
rm -rf "$COORDINATOR_HOME/stall"
o="$(run "$U" --dry-run)"
has "--dry-run still reports" "$o" "ASK app"
[[ ! -d "$COORDINATOR_HOME/stall" ]] && ok "--dry-run records nothing" || bad "--dry-run wrote state"
o="$(run "$U" --minutes 999999)"
has "--minutes: a longer limit -> no ask" "$o" "0 ask"
run --minutes x "$U" >/dev/null; [[ $? -eq 2 ]] && ok "bad --minutes -> exit 2" || bad "bad --minutes accepted"
run >/dev/null; [[ $? -eq 2 ]] && ok "no unit dir -> exit 2" || bad "no unit dir accepted"

echo "--- hooks/stall-notice.sh (Claude Code)"
rm -rf "$COORDINATOR_HOME/stall"
bash "$plugin/scripts/register.sh" cc-coord "$w/ledger" "$U" >/dev/null
note() { printf '{"session_id":"%s","hook_event_name":"UserPromptSubmit","prompt":"hi"}' "$1" | bash "$plugin/hooks/stall-notice.sh" 2>&1; }
o="$(note cc-coord)"
has "registered coordinator -> the ASK line" "$o" "Stall check: ASK app claude/12-beta"
has "and what to do" "$o" "send that worker ONE message"
o="$(note cc-coord)"
[[ -z "$o" ]] && ok "within COORDINATOR_STALL_EVERY -> silent (no rerun)" || bad "not throttled" "$o"
o="$(COORDINATOR_STALL_EVERY=0 note cc-coord)"
[[ -z "$o" ]] && ok "already asked, not yet 30 min -> silent" || bad "repeated the ask" "$o"
o="$(COORDINATOR_STALL_EVERY=0 COORDINATOR_STALL_TIMEOUT=0 note cc-coord)"
[[ -z "$o" ]] && ok "deadline hit -> silent, nothing on stderr (no \"Terminated\")" || bad "output at the deadline" "$o"
rm -rf "$COORDINATOR_HOME/stall"
o="$(COORDINATOR_STALL_EVERY=0 COORDINATOR_STALL_TIMEOUT=1 COORDINATOR_STALL_CHECK_DELAY=3 note cc-coord)"
[[ -z "$o" && ! -d "$COORDINATOR_HOME/stall" ]] && ok "a run the deadline kills shows and records nothing" || bad "killed run" "$o $(ls "$COORDINATOR_HOME/stall" 2>&1)"
o="$(COORDINATOR_STALL_EVERY=0 note cc-coord)"
has "after a killed run: an ASK, not an OWNER for an ask never sent" "$o" "Stall check: ASK app claude/12-beta"
rows=""; for n in 21 22 23 24 25 26; do X="$(wt "m$n" "claude/$n-many")"; echo m >"$X/f"; age "$X"; rows="$rows #$n Agent: m$n;"; done
lrow "| app | v1 | 0 |$rows #12 Agent: app-beta | nothing |
"
o="$(COORDINATOR_STALL_EVERY=0 note cc-coord)"
n="$(printf '%s' "$o" | grep -o 'ASK app claude/2[0-9]-many' | wc -l | tr -d ' ')"
[[ "$n" == 6 ]] && ok "more than 5 ASKs -> all shown" || bad "shown $n of 6 asks" "$o"
o="$(note lane-agent)"; [[ -z "$o" ]] && ok "unregistered session -> silent" || bad "spoke to an agent" "$o"
o="$(COORDINATOR_STALL_CHECK=off COORDINATOR_STALL_EVERY=0 note cc-coord)"; [[ -z "$o" ]] && ok "COORDINATOR_STALL_CHECK=off -> silent" || bad "off ignored" "$o"
o="$(printf 'not json' | bash "$plugin/hooks/stall-notice.sh" 2>&1)"; [[ -z "$o" ]] && ok "bad input -> silent" || bad "bad input" "$o"

echo "passed $pass, failed $failn"
[[ $failn -eq 0 ]]
