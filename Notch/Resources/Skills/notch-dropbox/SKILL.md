---
name: notch-dropbox
description: Use whenever the job touches Dropbox: locate a file, browse a folder, read a document, store something Notch made, tidy names and locations, or roll a file back to an earlier version.
---

# Dropbox

Follow notch-connected-apps. Notch does not create share links, add members, or delete.

## Paths and finding
- Every path begins with `/` and never ends with one; the top folder is written as an empty string. Matching ignores case. File ids survive renames, so prefer them once you have them.
- Search covers names and contents but has no date filter. Filter on each file's server-modified time (UTC) yourself. Files uploaded a minute ago may not be searchable yet; list the folder instead.
- Listings and search are paged with a cursor; keep going to the end.
- Dropbox Paper and other cloud docs must be exported, not downloaded.
- Team accounts have team folders and separate namespaces; say which space you looked in.

## Saving and moving
- Upload modes matter: add fails if the name exists, autorename quietly makes "file (1)", overwrite replaces. Never overwrite unless asked. Simple uploads top out around 150 MB.
- If a folder already exists, creating it reports a conflict. That's fine: use it, don't make a renamed twin.
- Rename and move are the same action, and need the full destination path including the file name.
- Restoring a version replaces the current file. Name the version and date before doing it.

## Hand back
Full path, size, modified date, and what changed.
