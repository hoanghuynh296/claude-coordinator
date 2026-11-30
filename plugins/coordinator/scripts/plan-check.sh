#!/usr/bin/env bash
# Refuse a PLAN that does not record the argument against it: it needs a non-empty "Objections"
# section and a non-empty "Rejected options" section. Used by bootstrap.sh and init-ledger.sh
# before they create anything. Read-only, no network.
#
# It checks only that the two sections exist and hold some text. It does not judge whether the
# objections are good: that is the owner's approval.
#
# Usage: plan-check.sh <PLAN.md>
#   exit 0  both sections are there (prints one line)
#   exit 1  refused: one line on stderr names the file and the missing section(s)
#
# A heading counts at any level ("# ..." to "###### ...", or underlined), in any case, with or
# without a number before it ("## 7. Objections") and a colon after it; the rest must be exactly
# the section name. Headings inside fenced code blocks and HTML comments do not count. A section
# runs to the next heading of the same or a higher level; sub-headings, comments, and lines
# without a letter or digit (rules, fences, bare bullets) do not fill it.
set -euo pipefail

usage() { sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
[[ $# -eq 1 && "$1" != -h && "$1" != --help ]] || usage
[[ -f "$1" ]] || { printf 'plan file not found: %s\n' "$1" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "plan-check.sh needs python3" >&2; exit 1; }

python3 -I - "$1" <<'PY'
import re, sys

path = sys.argv[1]
WANTED = ["Objections", "Rejected options"]
with open(path, encoding="utf-8-sig", errors="replace") as fh:
    lines = fh.read().split("\n")

ATX = re.compile(r" {0,3}(#{1,6})(?:[ \t]+(.*?))?(?:[ \t]+#+)?[ \t]*$")
SETEXT = re.compile(r" {0,3}(=+|-+)[ \t]*$")
RULE = re.compile(r" {0,3}([-*_])[ \t]*(?:\1[ \t]*){2,}$")
# A fence may also open on a list item's own line ("- ```").
FENCE = re.compile(r"( {0,3}(?:(?:[-*+]|\d{1,9}[.)])[ \t]+)*)(`{3,}|~{3,})(.*)$")


def normal(title):
    title = re.sub(r"^[*_`\s]+|[*_`\s:]+$", "", title)
    title = re.sub(r"^\d+(?:\.\d+)*[.)]?\s+", "", title)
    title = re.sub(r"^[*_`\s]+", "", title)
    return re.sub(r"\s+", " ", title).lower()


# Everything that matters, in order: ("h", level, title) or ("t", text of one line of content).
events = []
fence = None       # (character, length, indent) of the open fence
comment = False    # inside <!-- ... -->
# The open paragraph, which an underline turns into a heading: the index of its first event, NONE,
# or NO_TITLE in a list item, quote or table (and lines that continue it).
NONE, NO_TITLE = -1, -2
para = NONE
for line in lines:
    if fence:
        char, length, indent = fence
        close = re.match(r"([ \t]*)(%s{%d,})[ \t]*$" % (re.escape(char), length), line)
        if close and len(close.group(1)) <= indent + 3:
            fence = None
        else:
            events.append(("t", line))
        continue
    was_comment = comment
    if comment:
        if "-->" not in line:
            continue
        line, comment = line.split("-->", 1)[1], False
    line = re.sub(r"`[^`]*<!--[^`]*`", "code", line)  # in a code span it opens no comment
    line = re.sub(r"<!--.*?-->", "", line)
    if "<!--" in line:
        line, comment = line.split("<!--", 1)[0], True
    if was_comment and not line.strip():
        continue
    opened = FENCE.match(line)
    if opened and not (opened.group(2)[0] == "`" and "`" in opened.group(3)):
        fence = (opened.group(2)[0], len(opened.group(2)), len(opened.group(1)))
        para = NONE
        continue
    atx = ATX.match(line)
    under = SETEXT.match(line)
    if atx:
        events.append(("h", len(atx.group(1)), atx.group(2) or ""))
        para = NONE
    elif under and para >= 0:
        title = " ".join(e[1].strip() for e in events[para:])
        events[para:] = [("h", 1 if under.group(1)[0] == "=" else 2, title)]
        para = NONE
    elif not line.strip() or RULE.match(line):
        para = NONE
    else:
        if para == NONE:
            para = NO_TITLE if re.match(r" {4}|\t|\s*(?:[-*+>|]|\d+[.)])(?:\s|$)", line) else len(events)
        events.append(("t", line))


def filled(wanted):
    level = 0
    for event in events:
        if event[0] == "h":
            if level and event[1] > level:
                continue
            level = event[1] if normal(event[2]) == wanted.lower() else 0
        elif level and re.search(r"\w", event[1]):
            return True
    return False


missing = [w for w in WANTED if not filled(w)]
shown = re.sub(r"[\x00-\x1f\x7f]", "?", path)
if missing:
    names = " and ".join('"%s"' % m for m in missing)
    print("PLAN refused: %s: missing or empty section %s" % (shown, names), file=sys.stderr)
    sys.exit(1)
print('plan ok: %s has "Objections" and "Rejected options" (their presence is checked, not their quality)' % shown)
PY
