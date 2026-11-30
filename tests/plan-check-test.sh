#!/usr/bin/env bash
# plan-check.sh on small plans, and init-ledger.sh --plan: refusal before anything is created,
# acceptance, and the runs without a plan. bootstrap.sh --plan is in bootstrap-test.sh.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
scripts="$root/plugins/coordinator/scripts"
w="$root/tests/.work/plan-check"; rm -rf "${w:?}"; mkdir -p "$w"
pass=0; failn=0
ok() { pass=$((pass+1)); echo "PASS $1"; }
bad() { failn=$((failn+1)); echo "FAIL $1"; }
p="$w/PLAN.md"

# accept / refuse <name> <plan text>   (refuse: third argument = the missing section(s))
accept() {
  printf '%b' "$2" > "$p"
  if out="$(bash "$scripts/plan-check.sh" "$p" 2>&1)"; then ok "$1"; else bad "$1: $out"; fi
}
refuse() {
  printf '%b' "$2" > "$p"
  local want="PLAN refused: $p: missing or empty section $3"
  if out="$(bash "$scripts/plan-check.sh" "$p" 2>&1)"; then bad "$1: accepted"
  elif [[ "$out" == "$want" ]]; then ok "$1"; else bad "$1: $out"; fi
}
O='"Objections"'; R='"Rejected options"'
rej='## Rejected options\n\nB.\n'

accept "both sections" "# Plan\n\n## Objections\n\nA.\n\n$rej"
accept "any level, any case" '# OBJECTIONS\nA.\n###### rejected OPTIONS ######\nB.\n'
accept "underlined headings" 'Objections\n==========\nA.\n\nRejected options\n---\nB.\n'
accept "number, emphasis, colon" '## 7. **Objections:**\nA.\n## 7.1) Rejected  options:\nB.\n'
accept "CRLF and BOM" '\xef\xbb\xbf# Objections\r\nA.\r\n# Rejected options\r\nB.\r\n'
accept "text under a sub-heading fills it" "## Objections\n### Cost\nToo much.\n$rej"
accept "a list fills it" "## Objections\n- A\n$rej"
accept "a code block fills it" "## Objections\n\`\`\`\nA\n\`\`\`\n$rej"
accept "second section filled, first empty" "## Objections\n## Objections\nA.\n$rej"
accept "unclosed comment mark in a code span" "Mark \`<!--\` here.\n\n## Objections\nA.\n$rej"
accept "shorter fence inside a longer one" "\`\`\`\`\n\`\`\`\n\`\`\`\`\n## Objections\nA.\n$rej"
accept "a one-line comment before" "<!-- x -->\n## Objections\nA.\n$rej"

refuse "neither" '# Plan\n\nText.\n' "$O and $R"
refuse "empty file" '' "$O and $R"
refuse "no Objections" "$rej" "$O"
refuse "no Rejected options" '## Objections\nA.\n' "$R"
refuse "empty section before the next" "## Objections\n\n$rej" "$O"
refuse "empty section at the end" '## Objections\nA.\n## Rejected options\n \n' "$R"
refuse "only a sub-heading" "## Objections\n### Cost\n$rej" "$O"
refuse "only a comment" "## Objections\n<!-- list\nthem -->\n$rej" "$O"
refuse "only a rule and a bullet" "## Objections\n\n---\n\n-\n$rej" "$O"
refuse "only an empty code block" "## Objections\n\`\`\`text\n\`\`\`\n$rej" "$O"
refuse "a higher heading ends it" "## Objections\n# Next\nA.\n$rej" "$O"
refuse "an underlined heading ends it" "## Objections\nNext\npart\n---\nA.\n$rej" "$O"
refuse "a plain mention" "Objections were raised.\n$rej" "$O"
refuse "another title" "## No objections\nA.\n$rej" "$O"
refuse "no space after #" "##Objections\nA.\n$rej" "$O"
refuse "heading in a code block" "\`\`\`md\n## Objections\nA.\n\`\`\`\n$rej" "$O"
refuse "heading in a tilde block" "~~~\n\`\`\`\n## Objections\nA.\n~~~\n$rej" "$O"
refuse "heading in a block in a list" "- \`\`\`\n  ## Objections\n  A.\n  \`\`\`\n\n$rej" "$O"
refuse "a fence with text does not close" "\`\`\`\n\`\`\` x\n## Objections\nA.\n\`\`\`\n$rej" "$O"
refuse "a fence indented by four does not close" "\`\`\`\n    \`\`\`\n## Objections\nA.\n\`\`\`\n$rej" "$O"
refuse "heading in an indented block" "Text\n\n    ## Objections\n    A.\n\n$rej" "$O"
refuse "heading in a comment" "<!--\n## Objections\nA.\n-->\n$rej" "$O"
refuse "list line above a rule" "- A\nObjections\n---\nA.\n\n$rej" "$O"

if out="$(bash "$scripts/plan-check.sh" "$w/none.md" 2>&1)"; then bad "missing file accepted"
elif [[ "$out" == "plan file not found: $w/none.md" ]]; then ok "missing file refused"; else bad "missing file: $out"; fi
# shellcheck disable=SC2059
printf "## Objections\nA.\n$rej" > "$w/good.md"; printf '## Objections\nA.\n' > "$w/bad.md"
if bash "$scripts/plan-check.sh" "$w/good.md" | grep -q 'not their quality'; then ok "says it checks presence only"; else bad "quality not disclaimed"; fi

# ------------------------------------------------------------------------------ init-ledger.sh
init() { bash "$scripts/init-ledger.sh" "$@" 2>&1; }
for s in bootstrap init-ledger plan-check; do
  out="$(bash "$scripts/$s.sh" 2>&1 || true)"
  if grep -q quality <<<"$out"; then
    ok "$s.sh help says it does not check quality"; else bad "$s.sh help: quality"; fi
done
if out="$(init "$w/l1" --name Demo --plan "$w/bad.md")"; then bad "init-ledger accepted a bad plan"
elif [[ "$out" == "PLAN refused: $w/bad.md: missing or empty section $R" && ! -e "$w/l1" ]]; then
  ok "init-ledger refuses, one line, nothing created"; else bad "init-ledger refusal: $out"; fi
if out="$(init "$w/l1" --plan "$w/none.md")"; then bad "init-ledger accepted a missing plan"
elif [[ ! -e "$w/l1" ]]; then ok "init-ledger refuses a missing plan file"; else bad "missing plan: created"; fi
if out="$(init "$w/l1" --name Demo --plan "$w/good.md")" && [[ -f "$w/l1/COORDINATION.md" ]] \
  && ! grep -q 'plan not checked' <<<"$out"; then ok "init-ledger accepts a good plan"; else bad "init-ledger: $out"; fi
if out="$(init "$w/l2" --name Demo)" && [[ -f "$w/l2/COORDINATION.md" ]] \
  && grep -q 'plan not checked' <<<"$out"; then ok "init-ledger without a plan (adoption) works and says so"; else bad "no plan: $out"; fi
echo mine > "$w/l2/COORDINATION.md"; rm "$w/l2/coordination/ROADMAP.md"
if out="$(init "$w/l2" --name Demo)" && [[ "$(cat "$w/l2/COORDINATION.md")" == mine && -f "$w/l2/coordination/ROADMAP.md" ]]
then ok "re-run on an existing ledger without a plan works"; else bad "re-run: $out"; fi

rm -rf "${w:?}"
echo "passed: $pass, failed: $failn"
[[ $failn -eq 0 ]]
