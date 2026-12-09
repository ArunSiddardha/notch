---
name: notch-slack
description: Use whenever the job touches Slack: recap channels or DMs the user missed, find who said what, pull decisions out of a long thread, gather links and files that were shared, or prepare a message for the user to post.
---

# Slack

Follow notch-connected-apps. Notch prepares Slack messages; the user posts them.

## Reading well
- Search supports `in:#channel`, `from:@person`, `after:2026-12-01`, `before:`, `has:link`, `is:thread` and quoted phrases. Narrow by channel and date first.
- A channel's history shows top-level messages. Replies live in threads: open the thread (by its parent timestamp) when the answer may be inside it.
- Message ids are timestamps like `1765262400.001200`. Keep them to link back to the exact message.
- People appear as user ids (U012AB3CD). Look names up once and reuse them.
- Times come back as Unix seconds. Turn them into local time first; only then decide what counts as "yesterday" or "this morning".
- Private channels and DMs only appear if the user's connection can see them. Say so when a channel is missing.

## Good outputs
- Catch-up: per channel, decisions made, questions waiting for the user, and links worth opening, each with a link to the message.
- Thread digest: the question, the options discussed, what was agreed, who owns the next step.
- Draft message: short, in the channel's tone, with @mentions only for people the user named.
