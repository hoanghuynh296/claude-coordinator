#!/usr/bin/env bash
# PostToolUse hook for Bash. After a registered coordinator merges a PR with `gh pr merge <N>`:
#   - records owner/repo#N as "pending Next" in the session's state dir (lib.sh, state_dir);
#     the Stop hook (next-guard.sh) blocks the end of the turn until the author got
#     "PR #N merged. Next: ..." (cleared by next-sent.sh) or the coordinator cleared it with
#     scripts/next-clear.sh;
#   - reminds it to send that message and to archive a per-issue agent's session.
# Only a small allow-list of shapes is looked up and can be recorded: `[GH_REPO=x/y] gh pr merge`
# with literal arguments, as one command of a plain list (words, quotes without expansion,
# redirections, joined by ; | && || newline). Its repo must be certain: a github.com PR URL; or -R /
# GH_REPO= with nothing but harmless commands and cd beside it; or none of these and only harmless
# commands beside it (`cwd` is the directory AFTER the command, so a cd on either side counts).
# Anything else that may run a merge (bash -c, $(...), if, env, export, a variable, an unknown flag,
# another host, ...) gets the reminder with no lookup and no record. Heredoc bodies, comments and
# quoted text are silent, unless a shell, $(...) or backticks on the line could run them.
# Whether the merge happened is not guessed from the output or the exit code (a `; echo ok` or
# `|| true` hides a failure, `&& git pull` can fail after a real merge): each PR is looked up with
# `gh pr view` and recorded only when its state is MERGED, whatever the exit code (with --auto too:
# gh merges a ready PR at once). All lookups share one deadline (COORDINATOR_GH_DEADLINE, default
# 20 s; hooks.json gives the hook 45 s). Fail open: when gh cannot answer, or the reader crashes,
# nothing is recorded and the reminder is shown anyway (only a state gh reports as OPEN stays
# silent). A user prompt is not read here.
# Exempt PRs (no author to tell what is next) are not recorded: a PR whose head branch is
# release/*, backmerge/* or coordinator/* (the coordinator's own branches; an agent that names its
# branch coordinator/* is exempt too), or whose author is $COORDINATOR_GH_LOGIN. Do NOT set
# COORDINATOR_GH_LOGIN to an account the agents share: every agent PR would be exempt. The decision
# is made here, from the same `gh pr view` that confirms the merge, so next-guard.sh makes no gh
# call. Unregistered sessions and other commands: no output, no state. Needs python3 to record.
set -u

# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

plugin="$(cd "$(dirname "$0")/.." && pwd -P)"
input="$(cat)"
sid="$(hook_sid "$input")" || exit 0
ag=0; is_antigravity "$input" && ag=1
silent() { (( ag )) && printf '{}\n'; exit 0; }
registration_file "$sid" >/dev/null || silent

cmd="$(json_get "$input" tool_input.command)"
[[ -z "$cmd" ]] && cmd="$(json_get "$input" toolCall.args.CommandLine)"
[[ "$cmd" =~ gh[[:space:]].*pr[[:space:]].*merge ]] || silent
# The exit code is not read: a merge can succeed and a later `&& git pull` or --delete-branch
# fail, so every outcome goes through `gh pr view` below (and an interrupted command too).
cwd="$(json_get "$input" cwd)"

generic="Coordinator: a PR may have been merged. If so, send its author \"PR #<N> merged. Next: <issue | handover | stand by | done>\" in this turn (review-merge.md, step 9); for a per-issue agent, archive its session afterwards (mcp__ccd_session_mgmt__archive_session, alone in its own message); a standing session is archived only on rotation."
emit() {
  if (( ag )); then
    printf '{}\n'
  else
    printf '{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":%s}}\n' "$(json_string "$1")"
  fi
}

if ! command -v python3 >/dev/null 2>&1; then emit "$generic (python3 missing: the merge was not recorded.)"; exit 0; fi

# One line per finding: EXEMPT <repo#N> | MERGED <repo#N> | OPEN <ref> <state> | ERROR <ref> | AUTO <ref> | SKIP [<ref>]
# The reader is read into a variable first, not fed as a heredoc inside "$(...)": macOS
# /bin/bash 3.2 scans a heredoc body inside "$(...)" for quotes, and the backticks below
# end in "unexpected EOF while looking for matching ``'" there.
IFS= read -r -d '' reader <<'PY' || true
import json, os, re, subprocess, sys, time
gh, cwd, cmd = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    deadline = time.monotonic() + float(sys.argv[4])   # one budget for every gh call
except (IndexError, ValueError):
    deadline = time.monotonic() + 20
cmd = re.sub(r"\\\n", "", cmd)          # line continuations
token = re.compile(r"""(?P<sp>[ \t]+|\#[^\n]*)|(?P<redir>[0-9]*(?:>>?|<)(?:&(?P<fd>[0-9]))?|&>>?)|(?P<sep>&&|\|\||[;|\n])
    |(?P<word>(?:'[^']*'|"[^"$`\\]*"|[\w./:@%+,=~-])(?:'[^']*'|"[^"$`\\]*"|[\w./:@%+,=~\#-])*)""", re.X)
opts = r"(?:\s+-\S+(?:\s+[^\s-]\S*)?)*\s+"
may_merge = re.compile(r"\bgh" + opts + "pr" + opts + r"merge\b(?!-)")
shells = re.compile(r"\b(sh|bash|zsh|dash|ksh|eval|xargs|ssh|source|trap|alias)\b")
slug = re.compile(r"(?:github\.com/)?([\w.-]+/[\w.-]+)")

def commands(text):
    """The simple commands of a plain list (words, quotes without expansion, redirections, joined by
    ; | && || newline), each as (unquoted words, first word as written); None when there is more to it."""
    out, words, raw, i, target = [], [], "", 0, False
    while i < len(text):
        m = token.match(text, i)
        if not m:
            return None
        i = m.end()
        if m.group("word"):
            if not target:              # a redirection's target is no argument
                raw = raw if words else m.group()
                words.append(re.sub(r"""'([^']*)'|"([^"]*)\"""", lambda q: q.group(1) or q.group(2) or "", m.group()))
            target = False
        elif not m.group("sp"):
            if target:                  # a redirection without a target: <<, >|, <(
                return None
            if m.group("redir"):
                target = not m.group("fd")
            else:
                out.append((words, raw)); words, raw = [], ""
    return None if target else [c for c in out + [(words, raw)] if c[0]]

def merge_args(words, raw):
    """(repo or None, number, --auto, is a URL) of [GH_REPO=x/y] gh pr merge <literal arguments>, or None."""
    repo, pr, auto = None, None, False
    if raw.startswith("GH_REPO="):
        repo, words = raw[8:], words[1:]
    if words[:3] != ["gh", "pr", "merge"]:
        return None
    args = iter(words[3:])
    for a in args:
        if a in ("-R", "--repo"):
            repo = next(args, "")
        elif a.startswith("--repo="):
            repo = a[7:]
        elif a in ("-t", "--subject", "-b", "--body", "-F", "--body-file", "-A", "--author-email", "--match-head-commit"):
            next(args, "")
        elif a == "--auto":
            auto = True
        elif a.startswith("-"):
            if not re.fullmatch(r"-[smrd]+|--(squash|merge|rebase|delete-branch|admin)", a):
                return None
        elif pr is not None:
            return None
        else:
            pr = a
    u = re.fullmatch(r"https://github\.com/([\w.-]+/[\w.-]+)/pull/([0-9]+)", pr or "")
    if u:                               # gh: the URL wins over -R and GH_REPO
        return u.group(1), u.group(2), auto, True
    n, r = re.fullmatch(r"#?([0-9]+)", pr or ""), slug.fullmatch(repo or "")
    if not n or (repo is not None and not r):
        return None
    return r and r.group(1), n.group(1), auto, False

def kind(words):
    """"same": it cannot change which repo a merge on this line means (the directory, the environment,
    git remotes); "cd": only the directory; else "other"."""
    two = " ".join(words[:2])
    if words[0] in ("echo", "true", "false", "sleep", "cat", "head", "tail", "grep", "jq", "tee", "wc", "date") or \
            re.fullmatch(r"git (pull|fetch|push|status|log|diff|add|commit)", two) or \
            (re.fullmatch(r"gh (pr|issue|run)", two) and words[2:3] and words[2] in ("view", "list", "checks", "comment", "close", "watch")):
        return "same"
    return "cd" if words[0] in ("cd", "pushd", "popd") else "other"

found = []      # (repo, number, --auto) to look up, or a string: a merge that is only reminded
plain = commands(cmd)
if plain is None:
    # Not plain: never looked up. Silent only when the words are in a heredoc body, a string or a
    # comment, and nothing on the line could run those.
    text = re.sub(r"<<-?[ \t]*(['\"]?)(\w+)\1([^\n]*)\n(.*?\n)??[ \t]*\2(?=\s|\)|$)",
                  lambda h: h.group(0) if not h.group(1) and re.search(r"\$\(|`", h.group(4) or "") else h.group(3),
                  cmd, flags=re.S)
    if shells.search(text):
        text = cmd
    elif not re.search(r"\$\(|`", text):
        text = re.sub(r"""\\.|"(?:\\.|[^"\\])*"|'[^']*'|(?<![^\s;&|(])\#[^\n]*""", " ", text, flags=re.S)
    if may_merge.search(text):
        found.append("")
else:
    parsed = [(merge_args(*c), c[0]) for c in plain]
    kinds = {kind(w) for a, w in parsed if not a}
    for a, w in parsed:
        if a:
            repo, num, auto, url = a
            sure = url or "other" not in kinds and (repo or "cd" not in kinds)
            found.append((repo, num, auto) if sure else (repo or "") + "#" + num)
        elif kind(w) == "other" and may_merge.search(cmd if shells.search(w[0]) else " ".join(w)) and \
                not (w[0] in ("printf", "gh", "git") and not {"pr", "merge"} <= set(w)):
            found.append("")
for f in dict.fromkeys(found):
    if isinstance(f, str):
        print("SKIP", f); continue
    repo, num, auto = f
    ref = (repo or "") + "#" + num
    left = deadline - time.monotonic()
    if left <= 0.2:
        print("ERROR", ref); continue
    args = [gh, "pr", "view", num, "--json", "state,url,headRefName,author"] + (["-R", repo] if repo else [])
    try:
        r = subprocess.run(args, cwd=cwd if os.path.isdir(cwd) else None, capture_output=True,
                           text=True, timeout=left)
        data = json.loads(r.stdout) if r.returncode == 0 else None
    except Exception:
        data = None
    if not data:
        print("ERROR", ref); continue
    s = re.match(r"^https?://[^/]+/([^/]+/[^/]+)/pull/(\d+)", data.get("url", ""))
    key = (s.group(1) + "#" + s.group(2)) if s else (repo and repo + "#" + num)
    head = data.get("headRefName") or ""
    login = os.environ.get("COORDINATOR_GH_LOGIN", "")
    who = (data.get("author") or {}).get("login", "")
    if data.get("state") == "MERGED" and key and (re.match(r"^(release|backmerge|coordinator)/", head) or (login and who == login)):
        print("EXEMPT", key)           # release / back-merge / coordinator PR: nobody to tell
    elif data.get("state") == "MERGED" and key:
        print("MERGED", key)          # also --auto on a PR that was ready: gh merged it at once
    elif auto:
        print("AUTO", ref)
    else:
        print("OPEN", ref, data.get("state", "?"))
PY
result="$(python3 -I -c "$reader" "${COORDINATOR_GH:-gh}" "${cwd:-$PWD}" "$cmd" "${COORDINATOR_GH_DEADLINE:-20}")" \
  || result="SKIP"   # a crash of the reader reminds instead of going silent

recorded=(); notes=""
while read -r kind ref extra; do
  case "$kind" in
    MERGED) pending_add "$sid" "$ref" && recorded+=("$ref") ;;
    AUTO) notes+=" ${ref}: --auto queued the merge (not merged yet), so it was NOT recorded; check it (gh pr view <N> --json state,autoMergeRequest) and send the Next message once it has merged (review-merge.md, step 9)." ;;
    ERROR) notes+=" ${ref}: gh could not confirm the merge, so it was NOT recorded; if it merged, send its Next message anyway." ;;
    SKIP) notes+=" ${ref:-A merge}: not a plain gh pr merge whose repo is certain, so it was NOT looked up or recorded (to have it recorded: gh pr merge <N> -R <owner/repo>, as its own command); if it merged, send its Next message anyway." ;;
    EXEMPT) ;;  # exempt PR: not recorded, nothing to say
    OPEN) ;;  # the merge did not happen: nothing to say
  esac
done <<<"$result"
true

if [[ ${#recorded[@]} -gt 0 ]]; then
  list="$(printf '%s, ' "${recorded[@]}")"; list="${list%, }"
  first="${recorded[0]##*#}"
  msg="Coordinator: merged ${list}. Pending until sent: in THIS turn, read the author's context (mcp__ccd_session_mgmt__get_usage) and send the author one message \"PR #${first} merged. Next: <issue | handover | stand by | done>\" (at or past the soft limit: handover; a per-issue agent: done; write \"PR owner/repo#N merged\" when the same number is pending in two repos). The agent waits after \"PR ready\" and runs only when a message arrives; the Stop hook blocks your turn until it is sent. Then, for a per-issue agent, archive its session (mcp__ccd_session_mgmt__archive_session alone in its own message, name \"Agent: <unit> #<issue>\"); a standing session is archived only on rotation. Update the ledger (review-merge.md, steps 7 and 9). If the author can no longer receive a message: bash \"${plugin}/scripts/next-clear.sh\" ${sid} <owner/repo#N> \"<reason>\". If the app setting auto_archive_on_pr_close is still on, unbind this PR from your session (mcp__ccd_pr__unbind_pr) and ask the owner to turn the setting off.${notes}"
elif [[ -n "$notes" ]]; then
  msg="${generic}${notes}"
else
  silent
fi
emit "$msg"
