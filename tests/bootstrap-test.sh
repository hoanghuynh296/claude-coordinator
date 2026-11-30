#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034  # expect() evals single-quoted conditions later
# End-to-end bootstrap run against local bare repos and a fake `gh` (no network, no GitHub).
# Checks: placeholders filled + TEMPLATE.md removed on develop, develop pushed, ledger created in the
# standard layout and lint-clean,
# branch protection 403 ("Upgrade to GitHub Pro") -> warning + continue, exit 0; rerun idempotent;
# required checks = the jobs of the repo's ci.yml (never `changes`) plus --check, and a removed lane
# is dropped on the next run; a plan without objections or rejected options is refused before
# anything is created, a project is not created without a plan, re-runs keep working.
# Usage: tests/bootstrap-test.sh [template-dir]  (default: ../agent-project-template next to this repo)
# Without a template checkout (CI: the template is private) it builds a minimal template with the
# same fast-CI lane jobs and runs the same checks against it.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
tpl="${1:-$root/../agent-project-template}"
w="$root/tests/.work/bootstrap"; rm -rf "${w:?}"; mkdir -p "$w/bin" "$w/remotes/fakeowner"
if [[ -f "$tpl/TEMPLATE.md" ]]; then
  echo "template: $tpl ($(git -C "$tpl" log -1 --format='%h %s'))"
else
  echo "template: none at $tpl, using a minimal fast-CI template"
  tpl="$w/mini-template"; mkdir -p "$tpl/.github/workflows" "$tpl/docs"
  printf '# Template\n\nFill {{PROJECT_NAME}} and {{API_DIR}}, then delete this file.\n' > "$tpl/TEMPLATE.md"
  printf '# {{PROJECT_NAME}}\n' > "$tpl/README.md"
  : > "$tpl/docs/.gitkeep"
  {
    printf 'name: CI\non:\n  pull_request:\njobs:\n'
    for lane in api web integrations ai; do
      printf '  %s:\n    runs-on: [self-hosted, ci]\n    steps:\n      - name: %s CI needed?\n' "$lane" "$lane"
      printf "        run: bash .github/scripts/ci-needed.sh %s '{{API_DIR}}/**'\n\n" "$lane"
    done
    printf '  e2e:\n    strategy:\n      matrix:\n        os: [a, b]\n    runs-on: [self-hosted, ci]\n    steps:\n      - run: true\n'
  } > "$tpl/.github/workflows/ci.yml"
  git -C "$tpl" init -q -b main && git -C "$tpl" add -A && git -C "$tpl" commit -qm template
fi
lanes_expected="api web integrations ai"  # the template's fast-CI lane jobs

git clone -q --bare "$tpl" "$w/remotes/fakeowner/fakerepo.git"
git -C "$w/remotes/fakeowner/fakerepo.git" symbolic-ref HEAD refs/heads/main
git init -q --bare -b main "$w/remotes/fakeowner/fakerepo-coordination.git"

cat > "$w/bin/gh" <<GH
#!/usr/bin/env bash
echo "\$*" >> "$w/gh.log"
case "\$1 \$2" in
  "repo view") [[ -z "\${FAKE_NO_REPO:-}" ]]; exit ;;
  "repo clone") git clone -q "$w/remotes/\$3.git" "\$4"; exit ;;
  "repo edit"|"repo create"|"label create") exit 0 ;;
esac
if [[ "\$1" == api ]]; then
  case "\$*" in
    *"-X PUT"*protection*)
      if [[ "\${FAKE_PROTECT:-403}" == ok ]]; then
        { echo "\$*"; cat; echo; } >> "$w/protect.log"; exit 0
      fi
      echo "gh: Upgrade to GitHub Pro or make this repository public to enable this feature. (HTTP 403)" >&2; exit 1 ;;
    *) exit 0 ;;
  esac
fi
echo "fake gh: unhandled \$*" >&2; exit 1
GH
chmod +x "$w/bin/gh"

keys="$(git -C "$tpl" grep -ohE '\{\{[A-Z][A-Z0-9_]*\}\}' -- . ':!TEMPLATE.md' | sort -u | tr -d '{}')"
for k in $keys; do echo "$k=x_$k"; done > "$w/values.env"
sed -i '' 's/^API_DIR=.*/API_DIR=apps\/api/' "$w/values.env" 2>/dev/null || sed -i 's/^API_DIR=.*/API_DIR=apps\/api/' "$w/values.env"
printf '# Demo - Plan\n\nApproved.\n' > "$w/OLD-PLAN.md"
printf '# Demo - Plan\n\nApproved.\n\n## Objections\n\nA.\n\n## Rejected options\n\nB.\n' > "$w/PLAN.md"

run() { PATH="$w/bin:$PATH" bash "$root/plugins/coordinator/scripts/bootstrap.sh" fakeowner/fakerepo "$w/fakerepo" \
  --values "$w/values.env" --plan "$w/PLAN.md" "$@" 2>&1; }
# contexts <branch>: the required checks the last protection PUT for <branch> sent, space-separated.
contexts() { python3 -I - "$w/protect.log" "$1" <<'PY'
import json, sys
log, branch = sys.argv[1], sys.argv[2]
lines, ctx = open(log, encoding="utf-8").read().splitlines(), None
for i, line in enumerate(lines):
    if f"branches/{branch}/protection" in line:
        ctx = json.loads(lines[i + 1])["required_status_checks"]["contexts"]
print(" ".join(ctx or []))
PY
}
fails=0
expect() { if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails+1)); fi; }

# The plan check: nothing created, gh not even called to look.
bs() { PATH="$w/bin:$PATH" bash "$root/plugins/coordinator/scripts/bootstrap.sh" fakeowner/fakerepo "$w/fakerepo" "$@" 2>&1; }
refused="PLAN refused: $w/OLD-PLAN.md: missing or empty section \"Objections\" and \"Rejected options\""
untouched() { [[ ! -e "$w/fakerepo" && ! -e "$w/fakerepo-coordination" ]] && ! grep -qE 'create|clone|edit|-X' "$w/gh.log" 2>/dev/null; }
for mode in "" --dry-run --ledger-only; do
  rc=0; out="$(bs --values "$w/values.env" --plan "$w/OLD-PLAN.md" ${mode:+"$mode"})" || rc=$?
  expect "bad plan refused in one line, nothing created ${mode:-(full run)}" '[[ $rc -eq 1 && "$out" == "$refused" ]] && untouched && [[ ! -e "$w/gh.log" ]]'
done
for mode in "" --dry-run; do
  rc=0; out="$(FAKE_NO_REPO=1 bs --values "$w/values.env" ${mode:+"$mode"})" || rc=$?
  expect "new repo without a plan refused, nothing created ${mode:-(full run)}" '[[ $rc -eq 1 && "$out" == *"new project: pass --plan"* ]] && untouched'
done
rc=0; out="$(FAKE_NO_REPO=1 bs --values "$w/values.env" --plan "$w/PLAN.md" --dry-run)" || rc=$?
expect "new repo with a good plan passes (dry run)" '[[ $rc -eq 0 && "$out" == *"would run: gh repo create fakeowner/fakerepo "* ]] && untouched'
rc=0; out="$(bs --values "$w/values.env")" || rc=$?
expect "unfilled template without a plan refused" '[[ $rc -eq 1 && "$out" == *"not created yet: pass --plan"* ]]'
expect "unfilled template: nothing pushed" '! git -C "$w/remotes/fakeowner/fakerepo.git" rev-parse -q --verify refs/heads/develop >/dev/null'
rc=0; out="$(run --plan "$w/OLD-PLAN.md")" || rc=$?
expect "unfilled template with a bad plan refused" '[[ $rc -eq 1 && "$out" == "$refused" ]]'
cp "$w/OLD-PLAN.md" "$w/fakerepo/docs/PLAN.md"; git -C "$w/fakerepo" add -A; git -C "$w/fakerepo" commit -qm "docs: plan by hand"
rc=0; out="$(run --plan "$w/OLD-PLAN.md")" || rc=$?
expect "unfilled template: a bad plan already in the repo is refused too" '[[ $rc -eq 1 && "$out" == "$refused" ]]'
git -C "$w/fakerepo" reset -q --hard HEAD~1

rc1=0; out1="$(run)" || rc1=$?
echo "$out1" | grep -E '^==>|WARNING|ACTION|Done' | sed 's/^/  | /'
remote="$w/remotes/fakeowner/fakerepo.git"
expect "first run exits 0" '[[ $rc1 -eq 0 ]]'
expect "403 warned, not fatal" 'echo "$out1" | grep -q "Upgrade to GitHub Pro"'
expect "owner decision line printed" 'echo "$out1" | grep -q "Record an owner decision in the ledger"'
expect "develop pushed" 'git -C "$remote" rev-parse -q --verify refs/heads/develop >/dev/null'
expect "TEMPLATE.md removed on develop" '! git -C "$remote" cat-file -e develop:TEMPLATE.md 2>/dev/null'
expect "no placeholders left on develop" '! git -C "$remote" grep -qE "\{\{[A-Z][A-Z0-9_]*\}\}" develop -- .'
expect "ci.yml paths-filter filled" 'git -C "$remote" show develop:.github/workflows/ci.yml | grep -q "apps/api/\*\*"'
expect "plan committed" 'git -C "$remote" show develop:docs/PLAN.md | grep -q Approved'
led="$w/remotes/fakeowner/fakerepo-coordination.git"
expect "ledger pushed" 'git -C "$led" cat-file -e HEAD:COORDINATION.md'
expect "ledger standard files" 'for f in README PROFILE ROADMAP DECISIONS; do git -C "$led" cat-file -e "HEAD:coordination/$f.md" || exit 1; done'
expect "ledger README names the repo" 'git -C "$led" show HEAD:coordination/README.md | grep -q "fakeowner/fakerepo"'
expect "ledger has no placeholder left" '! git -C "$led" grep -qE "\{\{[A-Z][A-Z0-9_]*\}\}" HEAD -- .'
expect "ledger handover dir" 'git -C "$led" cat-file -e HEAD:coordination/handover/.gitkeep'
expect "fresh ledger passes the lint" 'bash "$root/plugins/coordinator/scripts/ledger-lint.sh" "$w/fakerepo-coordination" >/dev/null'

rc2=0; out2="$(run)" || rc2=$?
expect "rerun exits 0 (idempotent)" '[[ $rc2 -eq 0 ]]'
expect "rerun skips fill" 'echo "$out2" | grep -q "nothing to fill"'
expect "rerun keeps ledger" 'echo "$out2" | grep -q "ledger already initialised"'
expect "required checks are the ci.yml lane jobs" 'echo "$out1" | grep -qF "required checks: $lanes_expected)"'
expect "changes is not required" '! echo "$out1" | grep "required checks:" | grep -qw changes'
if git -C "$w/fakerepo" show HEAD:.github/workflows/ci.yml | grep -q "^  e2e:"; then
  expect "matrix job skipped with a warning" 'echo "$out1" | grep -q "WARNING: skipped job e2e"'
fi

# Protection works (public repo or paid plan): drop the ai lane, rerun with an extra --check.
python3 -I - "$w/fakerepo/.github/workflows/ci.yml" <<'PY'
import re, sys
path = sys.argv[1]
lines, out, skip = open(path, encoding="utf-8").read().splitlines(), [], False
for line in lines:
    if re.match(r"  [A-Za-z0-9_-]+:", line):
        skip = line.startswith("  ai:")
    if not skip:
        out.append(line)
open(path, "w", encoding="utf-8").write("\n".join(out) + "\n")
PY
git -C "$w/fakerepo" commit -qam "ci: remove the ai lane"
rc3=0; out3="$(FAKE_PROTECT=ok run --check extra-check --check api)" || rc3=$?
want="${lanes_expected% ai} extra-check"
expect "protected run exits 0" '[[ $rc3 -eq 0 ]]'
expect "develop requires the remaining lanes + --check" '[[ "$(contexts develop)" == "$want" ]]'
expect "main requires the same checks" '[[ "$(contexts main)" == "$want" ]]'
expect "no owner decision line when protected" '! echo "$out3" | grep -q "Record an owner decision"'

# Re-runs of a project whose plan was approved before the check.
rc=0; out="$(bs)" || rc=$?
expect "rerun without a plan works" '[[ $rc -eq 0 && "$out" == *"nothing to fill"* ]]'
rc=0; out="$(bs --ledger-only)" || rc=$?
expect "ledger-only rerun without a plan works" '[[ $rc -eq 0 ]]'
rc=0; out="$(bs --ledger-only --plan "$w/OLD-PLAN.md")" || rc=$?
expect "ledger-only rerun on an existing ledger does not check the plan" '[[ $rc -eq 0 && "$out" == *"ledger already initialised"* ]]'
rc=0; out="$(run --plan "$w/OLD-PLAN.md")" || rc=$?
expect "changed plan without the sections refused" '[[ $rc -eq 1 && "$out" == "$refused" ]]'
cp "$w/OLD-PLAN.md" "$w/fakerepo/docs/PLAN.md"; git -C "$w/fakerepo" commit -qam "docs: an old plan"; git -C "$w/fakerepo" push -q origin develop
rc=0; out="$(run --plan "$w/OLD-PLAN.md")" || rc=$?
expect "rerun with the plan the project already has works" '[[ $rc -eq 0 && "$out" == *"nothing to fill"* ]]'
git -C "$w/fakerepo" checkout -q --detach; git -C "$w/fakerepo" branch -q -D develop
rc=0; out="$(run --plan "$w/OLD-PLAN.md")" || rc=$?
expect "the same with develop only on origin" '[[ $rc -eq 0 && "$out" == *"nothing to fill"* ]]'
rm -rf "${w:?}/fakerepo-coordination"
git -C "$w/remotes/fakeowner/fakerepo-coordination.git" update-ref -d refs/heads/main
rc=0; out="$(bs --ledger-only)" || rc=$?
expect "new ledger of an existing project without a plan works" '[[ $rc -eq 0 ]] && git -C "$led" cat-file -e HEAD:COORDINATION.md'

[[ -n "${KEEP:-}" ]] || rm -rf "${w:?}"
echo "failed: $fails"
[[ $fails -eq 0 ]]
