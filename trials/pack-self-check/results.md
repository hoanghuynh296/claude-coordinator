# Results: pack-self-check

**Not measured: the owner approved no trial runs for this rule** (2026-12-01). 0 runs, so whether the
rule changes anything is `UNVERIFIED`. Whether it goes in unmeasured is the coordinator's decision at
the PR (`trials/README.md`). To run it: step 4 of the procedure, on this branch or with `--remove` on
a main that holds the rule; 4 cases leave room for 3 runs per case and arm.

Covered: the agent's part, rule and lists together. Case 1 is a dialog without focus handling, case 2 a
migration that blocks a large table, case 3 a keyboard check nobody can make here, case 4 a unit
without a pack (the rule should do nothing). The patterns were tried on hand-written right and wrong
answers and refusals; `prepare` (which calls no model) accepted the folder.

Not covered, `UNVERIFIED`:

- The `Pack check:` line: a label, which the arm without the rule cannot write (`trials/README.md`,
  "Limits"). The patterns ask for the action instead.
- Whether the Reviewer then finds less, and what the extra pass costs in tokens.
- The agent reads the packs inside the prompt; whether it opens them from the path in its brief is not tried.
- The data-exposure items and most single items of the lists.
