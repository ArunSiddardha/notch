---
name: notch-asana
description: Use whenever the job touches Asana: the user's assigned work, late items, a project's progress, what changed this week, new tasks, due dates, comments, or a status update ready to paste.
---

# Asana

Follow notch-connected-apps.

- Work lives in workspaces, then teams, projects and sections. A task can belong to several projects at once, so count it once.
- "My tasks" is its own list per user. Query by assignee = me with completed tasks excluded.
- Due dates are either a date (`due_on`) or a date and time (`due_at`, UTC). Show the right one in the user's zone.
- Custom fields (priority, effort, stage) have ids and option ids. Read the project's fields before filtering or setting them.
- Subtasks are tasks with a parent. Fetch them when progress depends on them.
- Results are paged with an offset token. Page to the end before counting.
- Assigning, commenting and @mentioning notify people. Do them only when asked and allowed; otherwise propose them.
- Completing a task is the way to close it. Never delete.

Hand back: task names with links, assignee, due date in local time, project and section.
