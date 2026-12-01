Packs: <the packs of profile section 6 that fit this unit, each as the absolute path of the
plugin's `references/packs/<name>.md`; or `none`>.
---
   Packs: before that report go through the "Checklist" of each pack on the Packs line with your
   own diff and fix what fails. The PR description gets one line per pack:
   `Pack check: <pack>: <what you fixed, or "nothing found">; UNVERIFIED: <items you could not check,
   or "none">`. Cannot open a pack: `UNVERIFIED` too. After fixes, again for what they touch.
---
<Pack rules that apply to this unit, one line each; not their checklists (rule 4).>
---
- Focus and keyboard, on each changed screen with something to press or type in:
  - Every action works without a mouse, in the order the eye reads; nothing traps focus except
    an open dialog.
  - The focused element is always visible, and not under a sticky bar.
  - A dialog, menu or drawer takes focus when it opens; Escape closes it and focus returns to what
    opened it. A dialog keeps focus inside and the page behind it out of reach.
  - Focus is not lost when its element goes away (delete, submit, next step, page change), and an
    update in the background does not move it or the cursor.
  - Enter does what the form suggests, once: not while an input method composes a word, not twice on
    a slow network. Shortcuts stay off while someone types.
  - Every control has a name, icon buttons too. An error is tied to its field, focus goes to the
    first wrong field, and a result shown without moving focus is announced.
---
- **Migrations:** the old and the new code both run on the schema during a deploy: add, backfill,
  switch, and drop or rename in a later release. A required column has a default or a finished
  backfill first. A backfill runs in batches, can be restarted and stays inside each tenant.
  Tried on a filled database of the previous release, with several tenants, empty values and duplicates.
- **Locks:** no statement blocks a large table while it scans or rewrites it (build an index
  without blocking writes, add a constraint unchecked and validate it later, set a lock timeout).
  No network call inside a transaction; rows are locked in one order everywhere. Read-then-write
  (stock, balance, seat, number) is guarded by a constraint, a lock or a conditional update. One
  tenant's bulk job does not hold up the others.
- **Data exposure:** responses, exports, search, live events and error texts name the fields the
  caller may see, never the whole record; lists have a limit. A new table, view, function or
  bucket has its tenant policy from its first migration; code that runs with higher rights filters
  by tenant itself. Links to files expire. A test asks as another tenant and as a lower role.
