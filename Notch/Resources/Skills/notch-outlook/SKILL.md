---
name: notch-outlook
description: Use whenever the job touches Outlook or Microsoft 365 mail or calendar: inbox triage, looking up a message, tidying folders and flags, preparing a draft, the day's schedule, open slots, or a proposed hold.
---

# Outlook mail and calendar

Follow notch-connected-apps. Notch does not send, forward, reply-and-send or invite people from Outlook; it prepares drafts and proposals.

## Mail
- Search the whole mailbox with KQL-style terms (`from:`, `subject:`, `received>=2026-12-01`) rather than listing a folder. Folder listings return small pages, and filtering a page client-side misses mail.
- Lists don't include bodies: open the message to read it.
- Well-known folders (Inbox, Sent Items, Drafts, Archive) have fixed names; custom folders need their id. Moving a message gives it a new id, so use the returned one.
- To draft a reply, use the id of the latest message in the conversation, not the conversation id. Reply and reply-all are separate actions.
- Bodies default to plain text: HTML written there shows as raw tags. Choose the HTML type when formatting matters.
- Setting recipients or categories replaces the whole list, so send the full list.
- Shared mailboxes and Focused / Other tabs exist; ask which mailbox when it is not obvious.

## Calendar
- Use the calendar view for a time window: it expands recurring meetings into real occurrences. A plain event list returns only the series.
- Event times come back with a separate time-zone field. Read them together and show the user's zone.
- Adding or changing attendees sends invites or updates, and cancelling a meeting the user organises cancels it for everyone. Notch only proposes such changes.

## Hand back
Times in the user's zone, links to messages or events, and "drafted, not sent" stated plainly.
