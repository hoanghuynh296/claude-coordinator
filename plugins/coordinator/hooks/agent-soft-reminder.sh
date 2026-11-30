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
# the next one only when the context grew 50k since the last line. One exception: the crossing to
# hard is said at once, whatever the growth, also in a turn that has its soft line (once per turn).
# Below soft (a compaction) the memory is cleared; a compaction from hard to between soft and hard
# restarts the growth there. Silent right after a compaction, until the next usage is recorded, and
# on a zero usage. Apart from prompts it measures at most every COORDINATOR_SOFT_EVERY seconds
# (default 120), so a tool call rarely costs more than the opt-in check. A session that is no agent
# leaves only that time stamp (a tool call in an opted-in unit), so it is not scanned on every call.
# State ($COORD_HOME/state/<sid>/): soft-at "<tokens> <level>" of the last line, soft-checked,
# soft-turn.<turn>/ (this turn has its line), soft-turn.<turn>.hard/ (and its hard line).
# Fails open: no git, jq and python3, transcript or usage in it, state not writable, any error ->
# no output (Antigravity: {}). COORDINATOR_SOFT_REMINDER=off switches it off.
set -u
unset CDPATH   # an exported one makes cd print and resolve elsewhere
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
[[ "$sid" =~ ^[A-Za-z0-9_-]+$ ]] || silent
d="$COORD_HOME/state/$sid"   # created below, where something is written
read -r at said _ <"$d/soft-at" || { at=""; said=""; }
[[ -z "$at" || "$at" =~ ^[0-9]{1,12}$ ]] || silent
event=PostToolUse
if (( ! ag )) && [[ "${1:-}" == prompt ]]; then
  event=UserPromptSubmit; rmdir "$d/soft-turn.cc" "$d/soft-turn.cc.hard"   # a new turn
else
  # This turn has its line, and no crossing to hard is left to say.
  (( ! ag )) && [[ -d "$d/soft-turn.cc" ]] && [[ "$said" == HARD || -d "$d/soft-turn.cc.hard" ]] && silent
  now="$(date +%s)"; every="${COORDINATOR_SOFT_EVERY:-120}"; [[ "$every" =~ ^[0-9]{1,9}$ ]] || every=120
  every=$((10#$every))
  last="$(cat "$d/soft-checked")"; [[ "$last" =~ ^[0-9]{1,12}$ ]] || last=0
  (( now - 10#$last >= every || now < 10#$last )) || silent
  mkdir -p "$d" || silent
  printf '%s\n' "$now" >"$d/soft-checked" || silent
fi
tr="$(session_transcript "$input" "$sid")" || silent
is_agent_of "$input" "$sid" "$to" || silent
mkdir -p "$d" || silent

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
(( ctx > 0 )) || silent   # a usage of zeros says nothing
# The last usage is older than a compaction: it says what the context was before.
python3 -I - "$tr" <<'PY' || silent
import json, sys
stale = False
with open(sys.argv[1], encoding="utf-8", errors="replace") as fh:
    for line in fh:
        try:
            r = json.loads(line)
        except ValueError:
            continue
        if not isinstance(r, dict) or r.get("isSidechain"):
            continue
        m = r.get("message")
        if r.get("subtype") == "compact_boundary" or r.get("isCompactSummary"):
            stale = True
        elif r.get("type") == "assistant" and isinstance(m, dict) and m.get("usage"):
            stale = False
        elif r.get("type") == "PLANNER_RESPONSE" and ("input_tokens" in r or "cache_read_tokens" in r):
            stale = False
sys.exit(1 if stale else 0)
PY
[[ "$level" == SOFT || "$level" == HARD ]] || { rm -f "$d/soft-at"; silent; }

cross=0; [[ "$level" == HARD && "$said" != HARD ]] && cross=1
if [[ "$level" == SOFT && "$said" == HARD ]]; then printf '%s SOFT\n' "$ctx" >"$d/soft-at"; silent; fi
[[ -z "$at" ]] || (( cross )) || (( ctx - 10#$at >= 50000 )) || silent
turn=cc
if (( ag )); then
  turn="$(grep -cE '"type": *"USER_INPUT"' "$tr")"
  for m in "$d"/soft-turn.*; do [[ "$m" == "$d/soft-turn.$turn" || "$m" == "$d/soft-turn.$turn.hard" ]] || rmdir "$m"; done
fi
# mkdir is atomic: parallel tool calls give one line
if (( cross )); then mkdir "$d/soft-turn.$turn.hard" || silent; mkdir "$d/soft-turn.$turn"
else mkdir "$d/soft-turn.$turn" || silent; fi
printf '%s %s\n' "$ctx" "$level" >"$d/soft-at" || silent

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
