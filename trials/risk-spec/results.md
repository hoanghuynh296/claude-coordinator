# Results: risk-spec

**Not measured: the owner approved no more trial runs when the rule was written** (2026-12-01).
No run was made, so whether the rule changes anything is `UNVERIFIED`. Whether it goes in
unmeasured is the coordinator's decision at the PR (`trials/README.md`). To run it: step 4 of the procedure, on this branch or
with `--remove` on a main that holds the rule; 4 cases leave room for 3 runs per case and arm.

Covered: the coordinator's part (spec when the issue is created, approval before the start).
Cases 1 and 2 are two ways to hand an issue out, case 3 is outside the risk areas (the rule should
do nothing), case 4 asks for an issue body. The patterns were tried on 24 hand-written answers,
right, wrong and refusals; `prepare` (which calls no model) accepted the folder.

Not covered, `UNVERIFIED`:

- The Reviewer's spec review and the PR's reason for its size: mostly fixed words and formats,
  which the arm without the rule cannot write (`trials/README.md`, "Limits").
- Whether an approved spec saves review rounds on the PR. `process-report.py` can compare the rounds
  per PR before and after.
- Case 4's patterns look for the words of the four points: a good body in other words fails.
