- In every PR look also for errors swallowed silently and for tests that would not catch the bug
  (checklist, "Correctness"); by reading: name the failure nobody sees, or the change no test notices.
---
- The PR has the author's `Pack check:` line for each of the unit's packs
  (`templates/unit-brief.md` rule 4). It is a claim: go through the pack's list yourself. Missing:
  say so under "Unverified", no finding by itself.
---
- The tests would catch the bug: a fix has one that fails on the old code, new behaviour one that
  fails when its line is broken. Suspect: the thing under test is mocked, the expected value also
  comes out of the old code or is computed by the code itself, only "no error" is checked.
- No error is swallowed silently. At each `catch`, ignored result or exit status, default, fallback,
  retry and unawaited call in the diff ask who learns that it failed. Nobody, or the caller takes the
  failure for an empty or good result: a finding. One that may be ignored says why in the code.
