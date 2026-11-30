# Results: challenge-large-group

**Not measured: the owner approved no trial runs for this change** (#112). 0 runs: no prompt was
given to a model, and both arms are untried. `UNVERIFIED`: that the rule changes what the
coordinator does.

Whoever may run it starts at step 4 of [the procedure](../README.md), after copying the rule's text
anew if it was reworded.

**What the cases look at.** 1 and 2: a subagent argues against a new large group before its first issue. 3: the owner is away
and another direction is preferred, so it waits in the owner queue and no issue exists. 4: a small fix,
where the rule does nothing.

**Checked without a model:** `prepare` finds each passage once and not in the base; each pattern
accepts a hand-written right answer and refuses a wrong one and a refusal.

**What the cases cannot show.** Whether a group of an approved plan or an open large group is left alone, and what is recorded in
the issue or in `DECISIONS.md`.
