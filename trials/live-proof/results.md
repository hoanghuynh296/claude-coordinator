# Results: live-proof

**Not measured: the owner approved no trial runs for this rule** (2026-12-01). No run was made, so
whether the rule changes anything is `UNVERIFIED`. Whether it goes in unmeasured is the
coordinator's decision at the PR (`trials/README.md`). To run it: step 4 of the procedure, on this
branch or with `--remove` on a main that holds the rule; 4 cases leave room for 3 runs per case and arm.

Covered: the coordinator's part. Case 1 writes the issue for a paid integration, case 2 reviews a PR
whose free integration was never called, case 3 finishes a PR whose proof costs money, case 4 has no
outside integration (the rule should do nothing). The patterns were tried on 24 hand-written
answers, right, wrong and refusals; `prepare` (which calls no model) accepted the folder.

Not covered, `UNVERIFIED`:

- Whether agents make the run and show it, and the Reviewer's check of the line: the line and its
  words are a label, which the arm without the rule cannot write (`trials/README.md`, "Limits").
- Whether proof before the merge finds faults that mocks hide, and what it costs in review rounds.
- Case 1 accepts other words for one real message, its price and the owner's yes, case 3 for the
  debt row; a good answer in words the patterns do not know fails.
