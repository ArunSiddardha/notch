---
name: notch-jira
description: Use whenever the job touches Jira: the user's assigned work, current sprint scope, raising a new bug, progressing an issue through its workflow, comments, ownership, history and links.
---

# Jira

Follow notch-connected-apps.

## JQL that works everywhere
- `assignee = currentUser() AND statusCategory != Done ORDER BY updated DESC`. Status categories (To Do, In Progress, Done) work across projects; status names do not.
- Quote values with spaces. `text ~ "login error"` searches summary, description and comments. A query that only has ORDER BY is rejected.
- `sprint in openSprints()` gives the current sprint. Epics are linked through the parent field on newer sites (older ones use "Epic Link").
- Relative dates (`-7d`, `startOfWeek()`) use the user's Jira profile zone.

## Reading and writing
- Searches are paged by token. For a count, use the count endpoint or page to the end.
- Descriptions and comments are structured documents (nested nodes). Walk all of the text, not only the first paragraph.
- People are account ids, and emails are often hidden. Projects are keys. Custom fields are named customfield_12345; read the field list to know which is which. Required fields and priorities differ by project and issue type, so read the create metadata before filing.
- Status moves only through workflow transitions, and the available transitions depend on the current status. Finishing an issue means moving it to a done state; removing it is never the answer.
- Labels and other list fields are replaced on edit unless you use add/remove operations.
- Link direction is easy to flip: "A blocks B" is outward on A.
- Assignees and watchers get emails, and mentions notify. Notch proposes those changes unless the user asked.
- Jira Cloud and Data Center differ (ids, APIs). Note which one if something fails.

Hand back: key, title, status, assignee and the browse link, read back after any change.
