# Procedure: Adopt the kit in an existing project

`<plugin>` and `<session>` are given in the skill's SKILL.md ("Paths").

Adopt the kit in an existing project. Input (optional): the ledger folder and the unit folders.
Adoption changes how work is tracked, not the product.

## Step 1 - read what is there
- Repos and folders, default and integration branches, CI workflows, branch settings
  (`gh repo view --json defaultBranchRef,deleteBranchOnMerge`).
- Open issues and PRs, how far each integration branch is ahead of its release branch.
- Each unit's `AGENTS.md` and docs: do they carry enough for a cold start?
- Any existing coordination notes: a ledger, handover notes, memory files, a plan.
- Running agent sessions and what they are doing.

## Step 2 - challenge what comes next, then propose a profile
Ask the owner to tell all of what they want next (one open question, unless they already did),
then follow `kickoff.md` steps 1a to 1c for **that next work**, with what step 1 found given to
the subagent as facts. The directions are: as told, a smaller one, an opposite one, do not build
it. What exists is not put in question, nor is stack or structure: they are as found.
- The owner wants only the process, no new work or direction: say so in the proposal and skip the
  challenge.
- "Do not build" stops that work, not the adoption, unless the owner says so. Once a ledger
  exists it gets a `DECISIONS.md` row; until then `kickoff.md` 1c says where it is recorded.
- The work goes on: draft it as a `PLAN.md` with "Objections" and "Rejected options"
  (`kickoff.md` step 2) and check it with `bash "<plugin>/scripts/plan-check.sh" <PLAN.md>`.
  After approval it goes into the project's plan document, or with none into `docs/PLAN.md` of
  the unit that starts the work, in the docs PR of step 4.

Then propose, in one message, and wait.
Draft `PROFILE.md` from `references/templates/PROFILE.md` so that it describes how the project
already works, and list separately what you would change and why (for example: an agent that
idles → `per-issue`; no release rule → groups plus a safety ceiling; decisions cited but defined nowhere →
`DECISIONS.md`). Ask the owner to approve both drafts. **Change nothing before the owner approves.**

## Step 3 - create or migrate the ledger
- No ledger: `bash "<plugin>/scripts/init-ledger.sh" <ledger-dir> --name "<Project>" --owner <github-user>`.
  It never overwrites an existing file.
- Existing ledger: sort every line of the old files into its one home
  (`references/state-files.md`):
  - live state → `COORDINATION.md` (delete what is finished; history is in git);
  - rules → `PROFILE.md`, once;
  - next work → `ROADMAP.md`, as issue links (create the missing issues);
  - decisions → `DECISIONS.md`, keeping their ids;
  - knowledge about a unit's code → an issue or a docs PR in that unit;
  - machine-specific notes → out of the ledger (local memory or the agent brief).
  Remove session ids, home paths and expired delegations.
- Run `bash "<plugin>/scripts/ledger-lint.sh" <ledger-dir>` until it passes.

## Step 4 - guards and labels
- `bash "<plugin>/scripts/install-guards.sh" --settings --tools "<unit's Tools>" --agent "<project>" <unit-dir>...`
  Commit `.claude/lean-tools.lock.json` with `.claude/settings.json` in the same PR: the lock is
  what lets a later run turn a group back on. If the script warns that the lock is missing but
  catalog entries are already there (the lock was lost), re-run with `--adopt-existing` to own them.
  `--agent`: the report guard, a Stop hook that keeps an agent from ending its turn while its
  open PR head was never reported `PR ready:` to "Coordinator: <project>".
- Label `task` in each repo (`unit:<unit>` too in a single-repo project).
- One short docs PR per unit: the "how work arrives" rules in its `AGENTS.md`, and a one-line
  entry for each decision that binds it.

## Step 5 - register and report
Follow the `coordinator-register` procedure (ledger dir, unit dirs), then the `audit` procedure, commit and
push the ledger. Registration reads the app settings (`mcp__ccd_settings__get_settings`): if
`auto_archive_on_pr_close` is on, ask the owner to turn it off before any agent starts, and
record the result in `PROFILE.md` ("Flow"). Report to the owner in at most 10 lines: what moved where, what was deleted,
what is now enforced by a machine, what you need from the owner.
