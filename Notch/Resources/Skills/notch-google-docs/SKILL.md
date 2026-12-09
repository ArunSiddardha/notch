---
name: notch-google-docs
description: Use whenever the job reads or writes Google Docs: summarise or quote a doc, start one from notes, append a section, or correct a sentence without disturbing the rest.
---

# Google Docs

Follow notch-connected-apps.

## Finding and reading
- A doc's id is the part of its URL between `/d/` and the next `/`.
- Docs can have tabs. Read every tab, not just the first. Comments and suggestions are separate from the body text.

## Editing without damage
- Positions are character indexes (UTF-16 units) and every paragraph has a start and end index. Read the structure before inserting anything.
- To add a paragraph after another, insert just before that paragraph's closing newline and include your own line break. Anywhere else lands mid-sentence.
- For a wording fix, use replace-all on the exact phrase rather than rewriting the paragraph.
- Never rewrite a whole document to change one part. If the user's doc uses suggestion mode, say that your edit is direct.

## New documents
Create it, then read it back: a doc created from formatted text can come out empty. Give it a clear title and a one-paragraph purpose at the top.

## Hand back
The link, what changed, and confirmation that the text around the edit is unchanged.
