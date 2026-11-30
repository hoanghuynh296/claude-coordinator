#!/usr/bin/env bash
# trials/trial.py: prepare (arms, mixed names, refusals) and score (table, verdict, missing
# answers) on a fixture; every trial in the repo has its parts. Calls no model.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
pass=0; failn=0
ok() { pass=$((pass+1)); echo "PASS $1"; }
bad() { failn=$((failn+1)); echo "FAIL $1"; }
mkdir -p "$work/trials/t/cases"
cp "$root/trials/trial.py" "$work/trials/"
run() { python3 -I "$work/trials/trial.py" "$@" 2>&1; }
t="$work/trials/t"
printf 'Rule one.\nRule two:\n   check first.\nRule three.\n' >"$work/doc.md"
echo doc.md >"$t/docs.txt"
printf 'Rule two:\n   check first.\n' >"$t/rule.md"
for i in 1 2 3; do printf 'pass: check\nfail: never\n---\nSituation %s?\n' "$i" >"$t/cases/$i.md"; done
refuses() { # <what> <expected text> <args...>
  local what="$1" want="$2"; shift 2
  local out
  if out="$(run "$@")"; then bad "$what: exit 0"
  elif [[ "$out" == *"$want"* && "$out" != *Traceback* ]]; then ok "$what"; else bad "$what: $out"; fi
}
# answer <out dir> <text with> <text without> [<case> <text with for that case>]
answer() {
  python3 -I - "$@" <<'PY'
import json, os, sys
out, w, wo = sys.argv[1:4]
special = dict([sys.argv[4:6]]) if len(sys.argv) > 4 else {}
for n, (case, arm) in json.load(open(os.path.join(out, "key.json"))).items():
    text = (special.get(case) or w) if arm == "with" else wo
    open(os.path.join(out, "answers", n + ".md"), "w").write(text + "\n")
PY
}

out="$(run prepare "$t" "$work/a" --runs 2)"
[[ "$out" == 12\ prompts* && "$(ls "$work/a/prompts" | wc -l | tr -d ' ')" == 12 ]] && ok "prepare writes every run" || bad "prepare: $out"
[[ "$(grep -l 'check first' "$work"/a/prompts/*.md | wc -l | tr -d ' ')" == 6 ]] && ok "half the prompts hold the rule" || bad "arms are not half and half"
[[ "$(grep -l 'Rule three' "$work"/a/prompts/*.md | wc -l | tr -d ' ')" == 12 ]] && ok "the rest of the doc is in both arms" || bad "the rest of the doc is missing"
grep -q 'pass:' "$work"/a/prompts/*.md && bad "a prompt holds the judging lines" || ok "no prompt holds the judging lines"
refuses "refuses an existing out folder" "exists" prepare "$t" "$work/a"
refuses "refuses missing answers" "no answer for" score "$t" "$work/a"

answer "$work/a" "I CHECK it" "nothing"
out="$(run score "$t" "$work/a")"
[[ "$out" == *"| all | 6/6 | 0/6 |"* && "$out" == *"Verdict: difference (+100"* ]] && ok "difference" || bad "difference: $out"
answer "$work/a" "check" "check"
[[ "$(run score "$t" "$work/a")" == *"Verdict: no difference: the rule is not added (+0"* ]] && ok "no difference" || bad "no difference not seen"
answer "$work/a" "check" "check" 2 "never check"
out="$(run score "$t" "$work/a")"
[[ "$out" == *"| 2 | 0/2 | 2/2 |"* && "$out" == *"no difference"*"worse with the rule: 2"* ]] && ok "fail: lines and a worse case" || bad "worse: $out"
answer "$work/a" "nothing" "nothing" 1 "check"
out="$(run score "$t" "$work/a")"
[[ "$out" == *"Verdict: difference (+33"* ]] && ok "over the 25 point line" || bad "line: $out"

run prepare "$t" "$work/c" --runs 2 --cases 1 >/dev/null
[[ "$(ls "$work/c/prompts" | wc -l | tr -d ' ')" == 4 ]] && ok "--cases adds runs of one case" || bad "--cases"
refuses "refuses missing answers in an added folder" "no answer for" score "$t" "$work/c"
answer "$work/c" "check" "nothing"
refuses "a case never run" "case never run: 2 3" score "$t" "$work/c"
out="$(run score "$t" "$work/a" "$work/c")"
[[ "$out" == *"| 1 | 4/4 | 0/4 |"* && "$out" == *"(+33"* ]] && ok "two folders: every case weighs the same" || bad "two folders: $out"
refuses "refuses an unknown case" "no case 9" prepare "$t" "$work/d" --cases 9
printf 'pass: (\n---\nx\n' >"$t/cases/3.md"; refuses "refuses a bad regex" "3.md" prepare "$t" "$work/b"
printf 'no separator\n' >"$t/cases/3.md"; refuses "refuses a bad case" "3.md" prepare "$t" "$work/b"
rm "$t/cases/3.md"; refuses "refuses two cases" "must be 3 to 5" prepare "$t" "$work/b"
printf 'fail: never\n---\nx\n' >"$t/cases/3.md"
printf 'Rule nine\n' >"$t/rule.md"; refuses "refuses a rule not in the docs" "found 0 times" prepare "$t" "$work/b"
printf 'Rule t\n' >"$t/rule.md"; refuses "refuses a passage found twice" "found 2 times" prepare "$t" "$work/b"
printf 'Rule one.\n---\nRule three.\n' >"$t/rule.md"
run prepare "$t" "$work/b" --runs 1 >/dev/null
[[ "$(grep -l 'Rule one' "$work"/b/prompts/*.md | wc -l | tr -d ' ')" == 3 && "$(grep -l 'Rule three' "$work"/b/prompts/*.md | wc -l | tr -d ' ')" == 3 ]] \
  && ok "a rule in two passages" || bad "two passages not removed"

for d in "$root"/trials/*/; do
  n="$(basename "$d")"
  for f in rule.md docs.txt results.md; do [[ -s "$d$f" ]] && ok "$n has $f" || bad "$n lacks $f"; done
  c="$(ls "$d"cases/*.md 2>/dev/null | wc -l | tr -d ' ')"
  [[ "$c" -ge 3 && "$c" -le 5 ]] && ok "$n has 3 to 5 cases" || bad "$n has $c cases"
  grep -q "($n/results.md)" "$root/trials/README.md" && ok "trials/README.md lists $n" || bad "trials/README.md does not list $n"
done
grep -q 'trials/README.md' "$root/README.md" && ok "README points at the procedure" || bad "README does not point at trials/README.md"
echo "pass=$pass fail=$failn"
[[ $failn -eq 0 ]]
