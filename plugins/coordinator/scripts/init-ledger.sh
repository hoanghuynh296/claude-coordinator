#!/usr/bin/env bash
# Create the standard ledger layout in a directory from the plugin's templates.
# Never overwrites an existing file, so it is safe on a ledger that already has content
# (use it to add the files a migration is missing). No network, no git commit.
#
# Usage: init-ledger.sh <ledger-dir> [--name "Project name"] [--owner <github-user>]
#                       [--workspace] [--plan FILE]
#
#   --name       project name for the headings (default: the directory name)
#   --owner      the owner's GitHub user (default: "the owner")
#   --workspace  multi-repo workspace: also write a .gitignore that tracks only
#                COORDINATION.md and coordination/ (unit repos live in products/)
#   --plan       the approved plan of a new project: refused before anything is created when it has
#                no "Objections" or no "Rejected options" section. Only their presence is checked,
#                not their quality (plan-check.sh); the file is not copied. Leave it out when you
#                adopt an existing project or re-run on a ledger: nothing is checked then
#
# Layout written:
#   COORDINATION.md
#   coordination/{README,PROFILE,ROADMAP,DECISIONS}.md
#   coordination/handover/.gitkeep, coordination/memory/.gitkeep
set -euo pipefail

usage() { sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }

[[ $# -ge 1 ]] || usage
dir="$1"; shift
name=""; owner="the owner"; workspace=0; plan=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --name) name="${2:?--name needs a value}"; shift 2 ;;
    --owner) owner="${2:?--owner needs a value}"; shift 2 ;;
    --workspace) workspace=1; shift ;;
    --plan) plan="${2:?--plan needs a value}"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "unknown option: $1" >&2; usage ;;
  esac
done

command -v python3 >/dev/null 2>&1 || { echo "init-ledger.sh needs python3" >&2; exit 1; }
templates="$(cd "$(dirname "$0")/.." && pwd -P)/skills/coordinator/references/templates"
[[ -d "$templates" ]] || { echo "templates not found: $templates" >&2; exit 1; }
# Before anything is created.
if [[ -n "$plan" ]]; then bash "$(dirname "$0")/plan-check.sh" "$plan" || exit 1; fi

mkdir -p "$dir/coordination/handover" "$dir/coordination/memory"
dir="$(cd "$dir" && pwd -P)"
[[ -n "$name" ]] || name="$(basename "$dir" | sed 's/-coordination$//')"
today="$(date +%Y-%m-%d)"
kit="$(sed -n 's/^ *"version": *"\([^"]*\)".*/\1/p' "$(dirname "$templates")/../../../.claude-plugin/plugin.json" 2>/dev/null | head -n 1)"
[[ -n "$kit" ]] || kit="unknown"

# put <template> <destination relative to the ledger dir>
put() {
  local src="$templates/$1" dst="$dir/$2"
  if [[ -e "$dst" ]]; then
    printf '    kept    %s\n' "$2"
    return 0
  fi
  python3 -I - "$src" "$dst" "$name" "$owner" "$today" "$kit" <<'PY'
import sys
src, dst, name, owner, today, kit = sys.argv[1:7]
with open(src, encoding="utf-8") as fh:
    text = fh.read()
text = text.replace("{{PROJECT_NAME}}", name).replace("{{OWNER}}", owner).replace("{{DATE}}", today).replace("{{KIT}}", kit)
with open(dst, "w", encoding="utf-8") as fh:
    fh.write(text)
PY
  printf '    created %s\n' "$2"
}

printf '==> ledger layout in %s\n' "$dir"
put COORDINATION.md COORDINATION.md
put README.md coordination/README.md
put PROFILE.md coordination/PROFILE.md
put ROADMAP.md coordination/ROADMAP.md
put DECISIONS.md coordination/DECISIONS.md
for keep in coordination/handover/.gitkeep coordination/memory/.gitkeep; do
  [[ -n "$(ls -A "$dir/$(dirname "$keep")" 2>/dev/null)" ]] || : > "$dir/$keep"
done

if [[ $workspace -eq 1 ]]; then
  if [[ -e "$dir/.gitignore" ]]; then
    printf '    kept    .gitignore\n'
  else
    printf '%s\n' \
      '# Coordination workspace: only the ledger is tracked here.' \
      '# Unit repos are separate git repos under products/.' \
      '/*' '!/.gitignore' '!/COORDINATION.md' '!/coordination/' > "$dir/.gitignore"
    printf '    created .gitignore\n'
  fi
fi

[[ -n "$plan" ]] || printf 'no --plan: plan not checked (a new project passes its approved plan).\n'
printf 'next: fill coordination/PROFILE.md (see the skill, references/profile.md), then run ledger-lint.sh.\n'
