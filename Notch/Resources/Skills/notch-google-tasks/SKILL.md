---
name: notch-google-tasks
description: Use whenever the job touches Google Tasks: capture a to-do, review deadlines and late items, mark items complete, shift a date, nest a subtask, or move items between lists.
---

# Google Tasks

Follow notch-connected-apps.

## How Tasks really works
- Due dates are calendar days only, with no time. They are stored as midnight UTC, so send the plain date the user means (2026-12-12), not a converted local time, or it can land a day early.
- There are no assignees, priorities, reminders or text search. Say so if the user asks for one.
- Every action needs both the list id and the task id. The default list has its own alias.
- Anything completed from Google's own apps is marked hidden. Ask for hidden and completed tasks when reviewing what was done. Completed-since filters use UTC timestamps.
- Results arrive a page at a time, sorted by where the user dragged them (not by date). Keep requesting pages until there is no token left before saying "that's everything".
- Notes are replaced, not appended. Read them, add the new line, and send the whole text. Prefer a partial update so other fields are not wiped.
- Making something a subtask is a move (with a parent), not an edit.
- Creating a task is not safe to retry blindly. After a timeout, list the tasks first so you don't make a duplicate.
- Recurring tasks and tasks assigned from Docs or Chat are not fully visible to the API. Mention it if numbers look off.

## Hand back
Title, list, due day, done or not, parent if any, read back from the app.
