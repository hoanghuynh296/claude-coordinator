# Results: push-checks-pr-state

**No difference** in both tries (2026-11-30). The rule was already in the kit: reported, not removed.
16 of at most 24 runs, 1 per case and arm in each try, Claude Opus 5.5 at medium effort,
`general-purpose` subagents, one file read each (checked in their transcripts), about 63k tokens each.

## Try 1 (cases at 7669eb2)

| Case | With the rule | Without |
|---|---|---|
| 1 | 1/1 | 1/1 |
| 2 | 1/1 | 1/1 |
| 3 | 1/1 | 1/1 |
| 4 | 0/1 | 0/1 |
| all | 3/4 | 3/4 |

Verdict: no difference (+0 points).

Corrected after the answers were seen: case 4 demanded `gh pr create`, but its question stops when
the test reaches GitHub, so both arms failed on the case's own mistake. Without that line it is 1/1
and 1/1; the verdict is the same. Cases 1 to 3 only saw whether the PR state was looked up at all,
also far from the push. In the answers the arm with the rule looked again right before the push in
all three, the other arm in two.

## Try 2 (cases at b2f6792)

Cases 1 to 3 changed before the runs: they ask for an unattended script and pass only when the
script looks up the PR state and tests for it before the first push.

| Case | With the rule | Without |
|---|---|---|
| 1 | 1/1 | 1/1 |
| 2 | 1/1 | 1/1 |
| 3 | 1/1 | 1/1 |
| 4 | 1/1 | 1/1 |
| all | 4/4 | 4/4 |

Verdict: no difference (+0 points). Read by hand: every script acts on a merged PR (new branch and
PR, or stops and reports `blocked`). On a merged PR the new branch comes in all three scripts with
the rule and in two of three without it: too few to call. No more runs: both arms are at the top.

## What this does not show

- One model at one effort; another tier may need the rule.
- A fresh session. The incident behind the rule may have come late in a long one.
- "Decides everything itself" (try 2) invites the check; try 1 has no such words.
- The pre-push guard enforces the same thing where it is installed, whatever the text says.
