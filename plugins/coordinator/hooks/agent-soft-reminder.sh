#!/usr/bin/env bash
# Agent soft reminder (#110). UserPromptSubmit and PostToolUse (Bash) on Claude Code, PreInvocation
# via ag-chain.sh on Antigravity. It tells an agent past its soft (or hard) context threshold what
# rule 12 of the unit brief asks. Never a block: one line of added context, always exit 0.
# Acts only in an agent session of an opted-in unit, known as in report-guard.sh: the repo has
# `git config coordinator.reportTo` (install-guards.sh --agent <project>), the session is not a
# registered coordinator and is an agent of that coordinator (lib.sh, is_agent_of). Not in a
# subagent (its input names agent_id; the transcript is its parent's).
# Context and thresholds: scripts/check-context.sh --role agent, with the PROFILE Budgets of the
# ledger a registered coordinator of this machine lists this clone under (unit=); none, several
# different ones, or an unreadable profile: SOFT_AT / HARD_AT or the kit defaults.
# At most one line per turn (Claude Code: since the last prompt; Antigravity: per USER_INPUT), and
# the next one only when the context grew 50k since the last line; below soft (a compaction) that
# memory is cleared. Apart from prompts it measures at most every COORDINATOR_SOFT_EVERY seconds
# (default 120), so a tool call rarely costs more than the opt-in check.
# Fails open: no git, jq and python3, transcript or usage in it, state not writable, any error ->
# no output (Antigravity: {}). COORDINATOR_SOFT_REMINDER=off switches it off.
set -u
trap 'exit 0' EXIT   # a bash error must never become exit 2, which blocks a prompt
exec 2>/dev/null
input="$(cat)"
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh" || exit 0
plugin="$(cd "$(dirname "$0")/.." && pwd -P)" || exit 0
ag=0; is_antigravity "$input" && ag=1
silent() { (( ag )) && printf '{}\n'; exit 0; }
[[ "${COORDINATOR_SOFT_REMINDER:-}" == off ]] && silent

dir="$(json_get "$input" cwd)"
[[ -z "$dir" ]] && dir="$(json_get "$input" workspacePaths.0)"
[[ -n "$dir" && -d "$dir" ]] || dir="$PWD"
to="$(git -C "$dir" config --get coordinator.reportTo)" || silent
[[ -n "$to" ]] || silent
sid="$(hook_sid "$input")" || silent
[[ -n "$(json_get "$input" agent_id)" ]] && silent
registration_file "$sid" >/dev/null && silent
d="$(state_dir "$sid")" || silent
event=PostToolUse
if (( ! ag )) && [[ "${1:-}" == prompt ]]; then
  event=UserPromptSubmit; rmdir "$d/soft-turn.cc"   # a new turn
else
  (( ag )) || [[ ! -d "$d/soft-turn.cc" ]] || silent   # this turn has its line
  now="$(date +%s)"; every="${COORDINATOR_SOFT_EVERY:-120}"; [[ "$every" =~ ^[0-9]{1,9}$ ]] || every=120
  last="$(cat "$d/soft-checked")"; [[ "$last" =~ ^[0-9]{1,12}$ ]] || last=0
  (( now - last >= every || now < last )) || silent
  printf '%s\n' "$now" >"$d/soft-checked" || silent
fi
tr="$(session_transcript "$input" "$sid")" || silent
is_agent_of "$input" "$sid" "$to" || silent

# The ledger of the coordinator that lists this clone (its main checkout, or the work tree).
profile=""
common="$(cd "$dir" && cd "$(git rev-parse --git-common-dir)" && pwd -P)" || silent
top="$(cd "$dir" && cd "$(git rev-parse --show-toplevel)" && pwd -P)" || silent
for f in "$COORD_HOME/sessions"/*; do
  [[ -f "$f" ]] || continue
  ledger="$(reg_value "$f" ledger)"
  [[ -n "$ledger" ]] && [[ -f "$ledger/coordination/PROFILE.md" || -f "$ledger/PROFILE.md" ]] || continue
  reg_values "$f" unit | grep -qxF -e "${common%/.git}" -e "$top" || continue
  if [[ -n "$profile" && "$profile" != "$ledger" ]]; then profile=""; break; fi
  profile="$ledger"
done
cc() { bash "$plugin/scripts/check-context.sh" --role agent --porcelain "$@" "$tr"; }
line=""
[[ -n "$profile" ]] && line="$(cc --profile "$profile")"
[[ -n "$line" ]] || line="$(cc)" || silent
read -r _ ctx soft hard level _ <<<"$line"
[[ "$ctx" =~ ^[0-9]+$ && "$soft" =~ ^[0-9]+$ && "$hard" =~ ^[0-9]+$ ]] || silent
[[ "$level" == SOFT || "$level" == HARD ]] || { rm -f "$d/soft-at"; silent; }

if [[ -f "$d/soft-at" ]]; then
  at="$(cat "$d/soft-at")"; [[ "$at" =~ ^[0-9]{1,12}$ ]] || silent
  (( ctx - at >= 50000 )) || silent
fi
turn=cc
if (( ag )); then
  turn="$(grep -cE '"type": *"USER_INPUT"' "$tr")"
  for m in "$d"/soft-turn.*; do [[ "$m" == "$d/soft-turn.$turn" ]] || rmdir "$m"; done
fi
mkdir "$d/soft-turn.$turn" || silent   # atomic: parallel tool calls give one line
printf '%s\n' "$ctx" >"$d/soft-at" || silent

k() { echo "$(( $1 / 1000 ))k"; }
if [[ "$level" == HARD ]]; then
  msg="Agent at $(k "$ctx") / hard $(k "$hard") (rule 12 of your brief): stop at the next safe point (commit, push), no new step. Write done, left in order, decisions, commands to re-run and traps (standing unit: its handover file; per-issue: the PR, or the issue if there is no PR) and report \"blocked: rotate\"."
else
  msg="Agent at $(k "$ctx") / soft $(k "$soft") (rule 12 of your brief): do not stop mid-task; finish the current issue (PR, gate green) and take no new one. Standing unit: write its handover file before that PR merges and report \"rotate after #<n>\"; per-issue: no handover file."
fi
text="$(json_string "$msg")"; [[ -n "$text" ]] || silent
if (( ag )); then
  printf '{"injectSteps":[{"systemMessage":{"systemMessage":%s}}]}\n' "$text"
else
  printf '{"hookSpecificOutput":{"hookEventName":"%s","additionalContext":%s}}\n' "$event" "$text"
fi
