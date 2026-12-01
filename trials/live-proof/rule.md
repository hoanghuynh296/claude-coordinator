Live proof: <PR | waiting>, <the run that proves it>   (only built on an outside integration; omit elsewhere)
Counts: a run of this PR's code against the real service, device or program (its vendor's own sandbox too, named): date, commit, call, what came back, no secrets.
Does not count: a mock, a recorded answer, an emulator of our own, a claim without the output.
---
- Built on an outside integration: the `Live proof:` line and the two lines under it are required
  (`procedures/ticket.md`, "Live proof"). `waiting` adds what on: agent, owner, money, device or
  deploy. A paid run adds its price and `only after the comment "Live proof approved"`.
---
Built on an outside
   integration: the `Live proof:` line ("Live proof" below).
---
## Live proof

Only for an issue whose result depends on how something outside the project answers: a vendor's
API or webhook, a device, another program's output. Not for a library, or another unit of the
project (its contract covers it). Unsure: it is one. Any other issue skips this section.

- `PR`: the agent can make the run before the merge, so the evidence is in the PR. The default.
- `waiting`: it cannot, because the run needs the owner, money, a device or a deploy, or a later
  issue's PR (name it; waits on `agent`). Not for saving time. The work goes on without it.
- Paid (each use is billed, also from credit; unsure: paid): the line names **one** smallest run
  and its price and starts as `waiting`, on money; the question goes into the owner queue. On the
  owner's yes comment `Live proof approved: <date>, <run>, <price>` and make the line `PR` if the
  PR is still open, else the debt row waits on `agent`. Nobody makes the run before that comment; a second run is asked again.
- The run touches no real customer and no production data, and is never part of the test suite or CI.
- Only you change the line. An agent that cannot make the run reports `decision needed`.
---
## Live proof (a change built on an outside integration)
- The issue has the `Live proof:` line. None: say so under "Unverified"; the coordinator sets it.
- `PR`: the PR shows the run as the issue's two lines ask, and the code it proves has not changed
  since that commit. A mock or a claim in its place is a finding.
- Paid: the comment `Live proof approved` on the issue is older than the run, and there was one run,
  the approved one, within its price. Otherwise a high finding.
- `waiting`: no finding by itself, but the PR says `UNVERIFIED: <the run>`, and nothing in it says
  the integration works.
---
   **Live proof** (a change built on an outside integration; no line in the issue → set it now,
   `ticket.md`, "Live proof"):
   - `PR` → the evidence is in the PR and passes `references/review-checklist.md`, "Live proof";
     otherwise send it back, or make the line `waiting` if the run turned out impossible before the merge.
   - `waiting` → it may merge, whatever the profile defers, with a "Verification debt" row in the same turn: What (what is not
     proven), Where (the PR), Verified by (the run, its price if paid, who can make it), Unit, Since
     (today), Waits on (as in the line). Never make the run yourself to avoid the row.
