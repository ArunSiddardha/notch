---
name: notch-linear
description: Use whenever the job touches Linear: release blockers, where an issue stands, recent movement across a team, triage, cycles and projects, or a proposed reassignment or state change.
---

# Linear

Follow notch-connected-apps.

- Issues have readable keys (ENG-142) and internal ids. Updates need ids for the state and the assignee, not names, and workflow states belong to each team. Look them up first.
- "Blocked" lives in issue relations (blocks / blocked by), sometimes also in labels. Check both.
- Linear has no "what changed since" view. Compare against the last snapshot you saved in the job folder (save one if there is none), or use each issue's updated time.
- Cycles are time-boxed sprints. Projects have target dates. Triage is an inbox of unsorted issues. Sub-issues sit under a parent.
- Prefer the typed list, search and get tools. Use a raw GraphQL tool only when nothing else fits, with a small query.
- Change state, assignee or priority only when the user asked; never close or delete.

Hand back: key, title, state, assignee, link, and "no changes since <time>" when that's the answer.
