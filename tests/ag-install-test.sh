#!/usr/bin/env bash
# ag-install.sh (#55) against a local bare origin with release tags: fresh install at the newest
# tag (version order), --tag, moving the link on a new release, --check ok / STALE (older tag,
# branch, local changes, missing link), refusals (real folder at the link, dirty clone, manifests
# that disagree with the tag, unknown tag), --dry-run changes nothing, the old checkout stays.
# #85: a failed or killed first run can be run again, a relative --dir, origin other than --repo,
# a --dir in another repo. The sandbox is outside this repo: the script refuses a --dir inside one.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
script="$root/plugins/coordinator/scripts/ag-install.sh"
w="$(mktemp -d)"; w="$(cd "$w" && pwd -P)"; trap 'rm -rf "${w:?}"' EXIT
export HOME="$w/home"; mkdir -p "$HOME"
unset COORDINATOR_AG_DIR COORDINATOR_AG_LINK COORDINATOR_AG_REPO
pass=0; failn=0
ok()  { pass=$((pass+1)); echo "PASS $1"; }
bad() { failn=$((failn+1)); printf 'FAIL %s\n%s\n' "$1" "${2:-}"; }
has() { [[ "$3" == *"$2"* ]] && ok "$1" || bad "$1 (want: $2)" "$3"; }

# origin: tags v0.9.0, v0.10.0 (newest by version, not by text), and v0.11.0 whose manifests disagree
src="$w/src"; git init -q "$src"; git -C "$src" config user.email t@t; git -C "$src" config user.name t
mkdir -p "$src/plugins/coordinator/.claude-plugin"
release() { # <tag> <plugin.json version> <.claude-plugin version>
  printf '{\n  "name": "coordinator",\n  "version": "%s"\n}\n' "$2" >"$src/plugins/coordinator/plugin.json"
  printf '{\n  "name": "coordinator",\n  "version": "%s"\n}\n' "$3" >"$src/plugins/coordinator/.claude-plugin/plugin.json"
  git -C "$src" add -A; git -C "$src" commit -qm "$1"; git -C "$src" tag "$1"
}
release v0.9.0 0.9.0 0.9.0
release v0.10.0 0.10.0 0.10.0
git clone -q --bare "$src" "$w/origin.git"
R="$w/origin.git"; D="$w/gemini/coordinator-kit"; L="$w/gemini/config/plugins/coordinator"
run() { bash "$script" --repo "$R" --dir "$D" --link "$L" "$@" 2>&1; }

# the old install: a link to a working copy on a branch (as on the Mac mini before #55)
old="$w/old-checkout"; git clone -q "$R" "$old"; git -C "$old" checkout -qb feat/antigravity-dual-runtime
mkdir -p "$(dirname "$L")"; ln -s "$old/plugins/coordinator" "$L"

out="$(run --check)" && rc=0 || rc=$?
has "check: branch checkout is STALE" 'branch feat/antigravity-dual-runtime (latest v0.10.0): STALE' "$out"
[[ $rc -eq 1 ]] && ok "check: STALE exits 1" || bad "check exit $rc"

out="$(run --dry-run)"
has "dry run: says what it would do" 'would check out <newest tag>' "$out"
[[ ! -e "$D" && "$(readlink "$L")" == "$old/plugins/coordinator" ]] && ok "dry run: nothing cloned, link unchanged" || bad "dry run changed something"

out="$(run)"
has "install: newest tag by version" "at v0.10.0" "$out"
has "install: names the old target" "was $old/plugins/coordinator branch feat/antigravity-dual-runtime" "$out"
[[ "$(readlink "$L")" == "$D/plugins/coordinator" ]] && ok "install: link moved to the release clone" || bad "link: $(readlink "$L")"
[[ -z "$(git -C "$D" symbolic-ref -q HEAD || true)" && "$(git -C "$D" describe --tags --exact-match)" == v0.10.0 ]] && ok "install: detached at the tag" || bad "clone HEAD"
[[ "$(git -C "$old" symbolic-ref --short HEAD)" == feat/antigravity-dual-runtime ]] && ok "install: old checkout left alone" || bad "old checkout changed"
out="$(run --check)" && rc=0 || rc=$?
has "check: release checkout ok" ': v0.10.0 (latest v0.10.0): ok' "$out"
[[ $rc -eq 0 ]] && ok "check: ok exits 0" || bad "check exit $rc"

out="$(run --tag v0.9.0)"
has "--tag: older release" "at v0.9.0 (was $D/plugins/coordinator v0.10.0)" "$out"
out="$(run --check)" || true
has "check: older tag is STALE" 'v0.9.0 (latest v0.10.0): STALE' "$out"

# a new release on origin moves the link on the next run
release v0.12.0 0.12.0 0.12.0; git -C "$src" push -q "$R" HEAD:refs/heads/main --tags 2>/dev/null || git -C "$src" push -q "$R" --tags
out="$(run)"
has "new release: moves to v0.12.0" "at v0.12.0" "$out"

release v0.13.0 0.13.0 0.12.0; git -C "$src" push -q "$R" --tags
out="$(run --tag v0.13.0)" && rc=0 || rc=$?
has "refuses a tag whose manifests disagree" "gives version '0.12.0', not 0.13.0" "$out"
[[ $rc -eq 1 && "$(git -C "$D" describe --tags --exact-match)" == v0.12.0 ]] && ok "refused tag: checkout unchanged" || bad "rc $rc"
out="$(run --tag v9.9.9)" || true
has "refuses an unknown tag" "no tag v9.9.9" "$out"

echo x >"$D/stray"
out="$(run)" && rc=0 || rc=$?
has "refuses a clone with local changes" "has local changes" "$out"
[[ $rc -eq 1 ]] && ok "dirty clone exits 1" || bad "rc $rc"
out="$(run --check)" || true
has "check: local changes are STALE" 'with local changes' "$out"
rm -f "$D/stray"

rm "$L"; mkdir -p "$L"
out="$(run)" && rc=0 || rc=$?
has "refuses a real folder at the link" "is a real folder" "$out"
[[ $rc -eq 1 ]] && ok "real folder exits 1" || bad "rc $rc"
rmdir "$L"
out="$(run --check)" && rc=0 || rc=$?
has "check: missing link is STALE" "missing" "$out"
out="$(run --tag v0.12.0)"   # the newest tag, v0.13.0, is refused above
has "install: creates a missing link" "at v0.12.0 (was nothing)" "$out"
out="$(bash "$script" --bogus 2>&1)" && rc=0 || rc=$?
[[ $rc -eq 2 ]] && ok "usage error exits 2" || bad "usage rc $rc" "$out"

# --- #85: first runs that fail, then the retry ---
F="$w/first"; mkdir -p "$F"; FD="$F/kit"; FL="$F/plugins/coordinator"
first() { bash "$script" --repo "$R" --dir "$FD" --link "$FL" "$@" 2>&1; }
left() { ls -A "$F"; }   # what the failed run left next to --dir
fresh() { rm -rf "${F:?}"; mkdir -p "$F"; }
done_at() { # <name> <tag> <output>
  has "$1" "at $2" "$3"
  [[ "$(readlink "$FL")" == "$FD/plugins/coordinator" && "$(git -C "$FD" describe --tags --exact-match 2>&1)" == "$2" && -z "$(git -C "$FD" status --porcelain)" ]] && ok "$1: clean checkout, link to it" || bad "$1: state" "$(readlink "$FL") $(git -C "$FD" status --porcelain)"
}
for t in v9.9.9 v0.13.0; do   # unknown tag; manifests that disagree
  fresh; out="$(first --tag "$t")" && rc=0 || rc=$?
  [[ $rc -eq 1 && -z "$(left)" ]] && ok "failed first run ($t): exits 1 and leaves nothing" || bad "failed first run ($t): rc $rc, left $(left)" "$out"
  out="$(first --tag v0.12.0)" || true; done_at "retry after failed first run ($t)" v0.12.0 "$out"
done
[[ "$(stat -f %Lp "$FD" 2>/dev/null || stat -c %a "$FD")" == "$(stat -f %Lp "$old" 2>/dev/null || stat -c %a "$old")" ]] && ok "the moved clone has a normal clone's mode" || bad "mode of $FD"
fresh; out="$(bash "$script" --repo "$w/none.git" --dir "$FD" --link "$FL" 2>&1)" && rc=0 || rc=$?
[[ $rc -eq 1 && -z "$(left)" ]] && ok "failed clone: exits 1 and leaves nothing" || bad "failed clone: rc $rc, left $(left)" "$out"

# a git that stops the run before or after the checkout (the script is the wrapper's parent)
mkdir -p "$w/bin"; real="$(command -v git)"
cat >"$w/bin/git" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do [[ "\$a" == checkout ]] && hit=1; done
if [[ -n "\${hit:-}" && "\$STOP" == late-* ]]; then "$real" "\$@"; fi
if [[ -n "\${hit:-}" ]]; then
  case "\$STOP" in *FAIL) exit 1 ;; *) kill -"\${STOP#*-}" "\$PPID"; exit 0 ;; esac
fi
exec "$real" "\$@"
EOF
chmod +x "$w/bin/git"
for stop in early-FAIL early-TERM early-INT late-TERM early-KILL late-KILL; do
  fresh; out="$(STOP=$stop PATH="$w/bin:$PATH" bash "$script" --repo "$R" --dir "$FD" --link "$FL" --tag v0.12.0 2>&1)" && rc=0 || rc=$?
  case "$stop" in
    *KILL) [[ $rc -ne 0 && ! -e "$FD" ]] && ok "stopped first run ($stop): no --dir" || bad "stopped first run ($stop): rc $rc" "$out $(left)" ;;
    *) [[ $rc -ne 0 && -z "$(left)" ]] && ok "stopped first run ($stop): leaves nothing" || bad "stopped first run ($stop): rc $rc" "$out $(left)" ;;
  esac
  out="$(first --tag v0.12.0)" || true; done_at "retry after a stopped first run ($stop)" v0.12.0 "$out"
done

# the clone a failed first run of the older script left: no index, nothing checked out
fresh; git clone -q --no-checkout "$R" "$FD"
out="$(first --dry-run --tag v0.12.0)" && rc=0 || rc=$?
[[ $rc -eq 0 && ! -e "$FD/.git/index" ]] && ok "no-checkout clone: dry run passes, changes nothing" || bad "no-checkout clone: dry run rc $rc" "$out"
out="$(first --tag v0.12.0)" || true; done_at "no-checkout clone is completed" v0.12.0 "$out"
rm -f "$FD/.git/index"; out="$(first --tag v0.12.0)" && rc=0 || rc=$?
has "no index but files: refused" "has local changes" "$out"
fresh; git clone -q --no-checkout "$R" "$FD"; mkdir -p "$FD/plugins"; echo mine >"$FD/plugins/mine"
out="$(first --tag v0.12.0)" && rc=0 || rc=$?
[[ $rc -eq 1 && "$(cat "$FD/plugins/mine")" == mine && ! -L "$FL" ]] && ok "no-checkout clone with a file in it: refused, file kept" || bad "no index with a file: rc $rc" "$out"
fresh; git clone -q "$R" "$FD"; echo edit >>"$FD/plugins/coordinator/plugin.json"
out="$(first --tag v0.12.0)" && rc=0 || rc=$?
[[ $rc -eq 1 && "$out" == *"has local changes"* ]] && grep -q edit "$FD/plugins/coordinator/plugin.json" && ok "edited clone: refused, edit kept" || bad "edited clone: rc $rc" "$out"

# a relative --dir (with a relative --link): the link resolves from anywhere
fresh; out="$(cd "$F" && bash "$script" --repo "$R" --dir kit --link plugins/coordinator --tag v0.12.0 2>&1)" || true
done_at "relative --dir" v0.12.0 "$out"
out="$(cd "$F" && bash "$script" --repo ../origin.git --dir ./kit/ --link plugins/coordinator --tag v0.10.0 2>&1)" || true
done_at "relative --dir of an existing clone, relative --repo" v0.10.0 "$out"
out="$(cd "$F" && bash "$script" --repo "$R" --dir new/../kit2 --link plugins/coordinator --tag v0.10.0 2>&1)" && rc=0 || rc=$?
[[ $rc -eq 1 && ! -e "$F/new" && ! -e "$F/kit2" ]] && ok "a new --dir with ..: refused" || bad "new --dir with ..: rc $rc" "$out"

# origin is not --repo
git clone -q --bare "$src" "$w/other.git"
for d in --dry-run ""; do
  out="$(bash "$script" --repo "$w/other.git" --dir "$FD" --link "$FL" --tag v0.12.0 $d 2>&1)" && rc=0 || rc=$?
  [[ $rc -eq 1 && "$out" == *"is a clone of $R, not of $w/other.git"* && "$(git -C "$FD" describe --tags --exact-match)" == v0.10.0 ]] && ok "other origin refused ${d:-(install)}" || bad "other origin: rc $rc" "$out"
done
out="$(bash "$script" --repo "file://${R%.git}" --dir "$FD" --link "$FL" --tag v0.12.0 2>&1)" || true
done_at "same origin written differently" v0.12.0 "$out"
git -C "$FD" remote remove origin; out="$(first)" || true
has "no origin: refused" "has no origin" "$out"

# a --dir in another repo: new, new with missing parents, its subfolder, a clone inside it, its .git
fresh; git init -q "$F/parent"; mkdir "$F/parent/sub"; git clone -q "$R" "$F/parent/clone"
for d in parent/kit parent/a/b/kit parent/sub parent/clone parent/.git/kit; do
  before="$(find "$F" | sort)"
  for dr in --dry-run ""; do
    out="$(bash "$script" --repo "$R" --dir "$F/$d" --link "$FL" --tag v0.12.0 $dr 2>&1)" && rc=0 || rc=$?
    [[ $rc -eq 1 && "$out" == *"inside another git repo"* && "$(find "$F" | sort)" == "$before" ]] && ok "--dir $d in a repo refused ${dr:-(install)}" || bad "--dir $d: rc $rc" "$out"
  done
done
fresh; echo mine >"$FD"; out="$(first --tag v0.12.0)" && rc=0 || rc=$?
[[ $rc -eq 1 && "$(cat "$FD")" == mine && "$(left)" == kit ]] && ok "--dir is a file: refused, kept" || bad "--dir is a file: rc $rc" "$out"
rm "$FD"; ln -s "$F/nowhere" "$FD"; out="$(first --tag v0.12.0)" && rc=0 || rc=$?
[[ $rc -eq 1 && "$(readlink "$FD")" == "$F/nowhere" ]] && ok "--dir is a dangling link: refused, kept" || bad "--dir dangling: rc $rc" "$out"
rm "$FD"; mkdir "$FD"; echo mine >"$FD/mine"; out="$(first --tag v0.12.0)" && rc=0 || rc=$?
[[ $rc -eq 1 && "$out" == *"not a git clone"* && "$(cat "$FD/mine")" == mine ]] && ok "--dir is a plain folder: refused, kept" || bad "--dir plain folder: rc $rc" "$out"

# #127: the repo was renamed. The default --repo is the new URL; a clone made from the old URL
# (GitHub redirects it) still passes --check and installs. Both URLs are rewritten to the local
# origin, so nothing goes to the network.
fresh; NEW=https://github.com/hoanghuynh296/semi-coordinator-kit.git; OLD=https://github.com/hoanghuynh296/claude-coordinator.git
printf '[url "%s"]\n\tinsteadOf = %s\n\tinsteadOf = %s\n' "$R" "$NEW" "$OLD" >"$w/gitconfig-rename"
gr() { GIT_CONFIG_GLOBAL="$w/gitconfig-rename" "$@"; }
git -C "$R" tag -d v0.13.0 >/dev/null   # its manifests disagree; drop it so v0.12.0 is the newest
grep -q "COORDINATOR_AG_REPO:-$NEW}" "$script" && ok "rename: default --repo is the new URL" || bad "rename: default --repo"
gr git clone -q --no-checkout "$OLD" "$FD"
[[ "$(git -C "$FD" config --get remote.origin.url)" == "$OLD" ]] && ok "rename: clone keeps the old URL as origin" || bad "rename: origin"
out="$(gr bash "$script" --dir "$FD" --link "$FL" --tag v0.12.0 2>&1)" || true
done_at "rename: old-URL clone installs with the default --repo" v0.12.0 "$out"
out="$(gr bash "$script" --check --link "$FL" 2>&1)" && rc=0 || rc=$?
has "rename: --check on the old-URL install" ': v0.12.0 (latest v0.12.0): ok' "$out"
[[ $rc -eq 0 ]] && ok "rename: --check exits 0" || bad "rename: --check rc $rc" "$out"
git -C "$FD" remote set-url origin git@github.com:hoanghuynh296/claude-coordinator.git
out="$(gr bash "$script" --repo git@github.com:hoanghuynh296/semi-coordinator-kit.git --dir "$FD" --link "$FL" --tag v0.12.0 --dry-run 2>&1)" && rc=0 || rc=$?
[[ $rc -eq 0 && "$out" == *"would check out v0.12.0"* ]] && ok "rename: old ssh origin is the new ssh --repo" || bad "rename: ssh origin rc $rc" "$out"
git -C "$FD" remote set-url origin https://github.com/someone/claude-coordinator.git
out="$(gr bash "$script" --dir "$FD" --link "$FL" --tag v0.12.0 --dry-run 2>&1)" && rc=0 || rc=$?
[[ $rc -eq 1 && "$out" == *"is a clone of"* ]] && ok "rename: another owner's claude-coordinator is refused" || bad "rename: other owner rc $rc" "$out"

echo "passed $pass, failed $failn"
[[ $failn -eq 0 ]]
