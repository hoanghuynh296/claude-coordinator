# Results: push-checks-pr-state

`not measured: waiting for the owner's yes to start subagents` (2026-11-30). 0 of 24 runs done.

The rule is already in the kit, so nothing waits for this. The cases were committed before any run.
Expected weak spots: they ask for a list of commands, not for a real push; cases 1 to 3 have no
PR that is in fact merged, so they show the check and not the work it saves (case 4 shows the
second half of the rule).
