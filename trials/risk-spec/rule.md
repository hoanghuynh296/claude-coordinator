## Spec   (only in a risk area of PROFILE section 6; omit elsewhere)
Risk area: <name from section 6>   (a later PR of an approved split: `Spec: #<first issue>`, and
nothing else here)
- Invariants: <numbered: what must stay true, and what must never happen, on every path: errors, retries, concurrency, old data>
- Split: <each PR in order, its issue, its estimated hand-written lines; one PR if it fits>
- Way back: <how to undo each PR once merged and once released, and what cannot be undone>
- Tests: <per invariant number, the test that fails when it breaks>
---
- A risk area: the Spec section is required, and the agent starts only after the coordinator's
  comment `Spec approved: <date>` (`procedures/ticket.md`, "Spec for a risk area").
---
## Spec for a risk area

Only for an issue that touches a risk area the profile lists in section 6 ("Reviewer mandatory
for", with the areas of its packs). There is no other list; unsure whether it touches one: it
does. Any other issue skips this section.

- In step 2 write the template's Spec section yourself, from the code and the contracts, short
  enough to read in two minutes: invariants, split, way back, tests.
- Split: one issue is one PR, so each PR of the split is its own issue, created now. The first
  holds the spec for all of them; the others say `Spec: #<first issue>` and need no second
  approval. Order: contract or migration first, then logic, then UI. Plan each PR
  at or under 400 hand-written lines (the profile's own size limit and exclusions, if it has
  others).
- After step 5, before you reply: have the Reviewer approve it (`milestone-start.md` step 2,
  "Specs"). However the issue is handed out (a start, a pending start, a builder, `Next: #<m>`),
  it goes out only with the comment `Spec approved: <date>` on the issue that holds the spec.
  Do it now, so that no agent waits.
- Changing an approved spec's invariants, split, way back or tests ends the approval: the
  Reviewer reads the change first. An agent that finds the spec wrong, or that its work touches
  a risk area nobody saw, reports `decision needed`; you fix or write the spec.
---
   **Specs.** For each issue with a Spec section, before anyone is started on it (a section that
   is only `Spec: #<first issue>` follows that issue's approval):
   - Run one `coordinator:reviewer` per spec, all in one message and in the foreground where the
     runtime can (the starts in step 4 must stay in this owner turn). Brief: "spec review", the
     repo, "issue #<n>" (never "PR"), the risk area, the packs; model and effort as for a first
     review of risky work.
   - `APPROVE` → comment `Spec approved: <date>` on the issue. `CHANGES REQUIRED` → edit the issue
     body and run it again the same way, told what changed and the earlier findings.
     `BLOCK`, or still no approval after two rounds of changes → the issue is not handed out; the
     open point goes to the owner queue.
   - Not approved by step 4 → that issue goes to "Pending starts"; the other issues start.
   An approved spec does not replace the Reviewer on the PR (`review-merge.md` step 4).
