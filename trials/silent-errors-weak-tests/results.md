# Results: silent-errors-weak-tests

**Not measured: the owner approved no trial runs for this rule** (2026-12-01). 0 runs, so whether the
rule changes anything is `UNVERIFIED`. Whether it goes in unmeasured is the coordinator's decision at
the PR (`trials/README.md`). To run it: step 4 of the procedure, on this branch or with `--remove` on
a main that holds the rule; 4 cases leave room for 3 runs per case and arm.

Covered: the Reviewer on a short diff. Case 1 turns a failed call into an empty list (and has a test that
says so), case 2 fixes a bug with a test that passes on the old code, case 3 hides an exit status in
a pipe, case 4 is a correct fallback with tests that fail without it (the rule should do nothing). The patterns
were tried on hand-written right and wrong answers and refusals; `prepare` (which calls no model)
accepted the folder.

Not covered, `UNVERIFIED`:

- Large diffs, where the problem is one of many lines: a fresh Reviewer may find all of these short
  ones without the rule.
- The check of the author's `Pack check:` line (a label).
- Answers in words the patterns do not know fail.
