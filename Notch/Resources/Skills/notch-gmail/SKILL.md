---
name: notch-gmail
description: Use whenever the job touches the user's Gmail: triage the inbox, look something up, count messages, sum up a conversation, spot threads nobody answered, gather attachments, or prepare a draft.
---

# Gmail

Follow notch-connected-apps. Notch never sends Gmail: it leaves drafts.

## Searching well
- Gmail search syntax works in the query: `from:`, `to:`, `subject:`, `has:attachment`, `is:unread`, `in:sent`, `label:`, `-from:me`, exact phrases in quotes, `OR` in capitals.
- `after:` and `before:` with a date cover whole days, `before:` is exclusive, and the day boundary is not the user's zone. For an exact window ("since 9 am") use epoch seconds: `after:1765260000`.
- Results do not come back newest first. Sort by each message's internal date yourself.
- Ask for headers and snippets first. Open full bodies only for the few messages that matter, since big payloads are slow.
- Labels are not folders: one message can carry many. Promotions, Social and Updates are category tabs (`category:promotions`).
- The user may write from aliases (send-as addresses). Count those as "me" when checking replies.

## Useful judgements
- A thread "still needs a reply" when its latest inbound message is newer than the user's latest sent message in it.
- For "how many", page through everything, then count.

## Drafting
- A reply draft must be attached to the original thread (thread id) with the subject left as it is, so it stays "Re: ...".
- Changing a draft rebuilds it: resend every field, including the thread id.
- Write the way the user writes: borrow greeting, length and closing from their recent sent mail. If you offer meeting times, write them in the user's zone.

## Hand back
What you found, grouped by action needed / for info / can wait, and "Draft ready in Gmail, not sent" for anything written.
