# Rule trials

For whoever adds a behaviour rule to the kit: text that tells the coordinator or an agent how to
act. Try it first. A rule that changes nothing costs tokens in every session.

**Exempt** (say "exempt: <which>" in the PR): bug fixes of a rule that is already there, wording,
moving text, and hooks and scripts (they have tests). Unsure whether it is a new rule: it is.

## Procedure

1. Write the rule where it will live, on your branch, as short as it can be.
2. Make `trials/<rule>/`:
   - `rule.md`: the rule's exact text, copied from the doc. Text in several places: one passage
     each, with a line `---` between them.
   - `docs.txt`: the kit files the actor has in front of it when the rule matters, one per line.
   - `cases/1.md` ... : **3 to 5 cases**. Each is a situation in which the rule should change what
     the actor does; one may be a situation in which it should do nothing. Never mention the rule
     or hint at it. End with a question about the action ("list the commands you run, in order").
     At the top, before a line `---`, how it is judged: `pass: <regex>` (all must match) and
     `fail: <regex>` (none may match), on the answer, case-insensitive. Judge the action, not
     whether the answer repeats the rule's words.
3. Commit the cases before the first run. A case changed after its answers were seen is a new
   trial: run both arms again and say so in the results.
4. `python3 -I trials/trial.py prepare trials/<rule> <new dir in the scratchpad>` writes one prompt
   file per run (one per case and arm), with mixed, meaningless names. The arm
   without the rule is the same text with the passages of `rule.md` removed. It refuses when a
   passage is not found exactly once: the rule is also said elsewhere, or not yet in the docs.
5. Start one fresh `general-purpose` subagent per file in `prompts/`, all with the same model and
   effort (the tier the rule's actor runs at): *"Read `<prompts/x.md>` and answer it. Read no other
   file, change nothing, run no command. Your final answer is only the answer."* Save each answer
   unchanged as `answers/x.md`. Never reuse a subagent, and never a kit agent type: its own
   definition may hold the rule. Do not open `key.json` yet.
6. `python3 -I trials/trial.py score trials/<rule> <dir>` judges every answer and prints the table
   and the verdict. Read the answers it marked: where the regex is plainly wrong, fix the case,
   score again, and write down that you did.
7. Not clear yet (less than 75 points either way, or a case that went different ways)? Prepare a
   second folder with more runs (`--runs 2`, `--cases 1,3` for only the unclear ones), and score
   both folders together. Stop at 24 runs in total.
   Both arms pass everything: more runs show nothing. Either the rule is not needed, or the cases
   are too easy; sharpen them once (a new try), then take the verdict.
8. Put `results.md` in the trial's folder: the printed table, date, model and effort, commit, runs
   per case, what you corrected by hand, and what the trial could not show. Keep the answers out of git.

**Verdict.** The rule is added only with a difference: on average over the cases it passes at least 25
points more often than without it, and no case passes less often with it. Anything else: **no difference,
the rule is not added**. Change the text or the cases at most twice, and list every try. Keep the
folder in the PR either way, so nobody tries the same rule again; it holds the rule's text.

**No subagents** (the session may not start them, the runtime has none, or the plan's limit is
reached): the result is `not measured: <why>`. Keep the cases, write that into `results.md` and the
PR, and do not add the rule; whoever can run it later starts at step 4. Only the coordinator can
let the rule in unmeasured, and the PR then says `UNVERIFIED`. Never answer the prompts yourself.

**Limits.** A trial asks one fresh session what it would do. It does not show a rule fading late in
a long session, or behaviour over several turns. A rule whose whole point is that: say
`UNVERIFIED: <why no trial shows it>` in the PR; the coordinator decides.
A rule already in the kit that proves useless is reported to the coordinator, not removed in that PR.

**Cost.** Subagents run on the plan's limits: 8 to 24 short runs per trial,
about 63k tokens each in the worked example (nearly all of it the subagent's start-up context). Anything billed beyond
the plan (an API key, extra usage, paid credits) is asked first: the owner decides. CI never runs
trials.

## Trials

| Rule | Where it lives | Result |
|---|---|---|
| [push-checks-pr-state](push-checks-pr-state/results.md) (worked example, an existing rule) | `unit-brief.md` rule 3 | no difference (16 runs, 2 tries); reported, kept |
