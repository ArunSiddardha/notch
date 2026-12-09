---
name: notch-clickup
description: Use whenever the job touches ClickUp: the user's assigned work, late items, new tasks, status changes, new dates, comments, checklists, custom fields and logged time.
---

# ClickUp

Follow notch-connected-apps.

- The hierarchy is workspace → space → folder (optional) → list, and tasks live in a list. The list id is in the list's URL.
- Statuses belong to each list and are case-sensitive. The "closed" one is marked by its type and may not be called Done. Read the list's statuses before moving a task.
- Priority is a number: 1 is the most urgent, 4 the least.
- Every timestamp is in milliseconds since 1970. For a date-only due date, send local noon of that day, not midnight UTC, or it can show a day off. Returned times are UTC.
- By default a query leaves out finished items, child items, archived items and items whose home is a different list. Turn those on when the question needs them. An inexact filter value gives an empty result with no error.
- There is no full-text search: filter by list, assignee, status and dates.
- Assignees are numeric user ids, changed with add/remove sets. Custom task ids need a flag plus the workspace id.
- Updates replace the fields you send. Adding to a description means fetching the current text first and sending old plus new.
- Assignees and watchers are notified. Close tasks through the closed status; never delete or archive.
- Time tracking and dependencies (waiting on / blocking) exist. Use them for "how long" and "what's blocked".

Hand back: for each task its name, home list, status, owners, link, and the due date shown in local time.
