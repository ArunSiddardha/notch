---
name: notch-google-drive
description: Use whenever the job touches Google Drive: track down a file, see what changed in a folder, read PDFs and Office files stored there, compare several files, or save something Notch made.
---

# Google Drive

Follow notch-connected-apps. Notch does not share files, change permissions or move things to the bin.

- Drive search can filter by name, full text, type, owner, folder and modified time (`modifiedTime > '2026-12-01T00:00:00'`, `mimeType = 'application/pdf'`, `'<folderId>' in parents`). Combine them rather than listing everything.
- A file's id is in its link. Names are not unique: two files can share a name, so confirm by folder and date.
- Shared drives are separate from My Drive. Search them explicitly when the file belongs to a team.
- Google Docs, Sheets and Slides are read by exporting (text, CSV, PDF). Uploaded PDFs and Office files are downloaded and read.
- Shortcuts point to files elsewhere. Follow the target id.
- Times are UTC. Show them in the user's zone.

Hand back: file name, folder, owner, last modified (local time) and link for each file used.
