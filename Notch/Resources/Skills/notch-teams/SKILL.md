---
name: notch-teams
description: Use whenever the job touches Microsoft Teams: recap a busy channel or chat, trace a person's messages, locate a meeting's chat or transcript, or prepare a message or thread reply for the user to post.
---

# Microsoft Teams

Follow notch-connected-apps. Notch prepares Teams messages for the user to post; it does not post them.

## Finding things
- Teams works with work or school accounts only.
- Teams and channels are found by id, not by name. List them and match the name first. Channel ids and chat ids are different kinds and cannot be swapped.
- One-to-one chats have no title. Find them by member, or by searching for a message from that person and taking the chat id from the hit.
- Search understands `from:`, `sent>=` and `AND`. Results are paged by offset, and the message id sits in the hit's resource.
- A channel list shows top-level posts only, ordered by latest activity. Expand replies to read a thread. Skip system messages (joins, renames).
- Meeting chats are separate from channels; private and shared channels may not appear in a plain channel list.
- Pages hold about 50 messages; times are UTC.

## Preparing a reply
- A reply belongs to the thread's root post. For a reply you found, its root is the post it replies to. Posting at the top of a channel starts a new thread; chats have no threads.
- Typing @Name does not notify anyone. A real mention needs the person's directory id. Only mention people the user asked to mention.
- Plain text is the default and HTML shows as raw tags, so choose the format on purpose.

## Hand back
Where the message would go (team, channel, thread or chat), the exact text, and "not posted".
