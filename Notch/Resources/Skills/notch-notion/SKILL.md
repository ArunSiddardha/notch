---
name: notch-notion
description: Use whenever the job touches Notion: find a page, read and sum up docs or wikis, query a database (tasks, CRM, content calendar), add a page or rows the user asked for, or turn notes into a tidy page.
---

# Notion

Follow notch-connected-apps.

- Everything is a page or a database. Databases have typed properties (title, select, multi-select, date, people, relation, status). Read the schema before filtering or writing so you use exact property names and option values.
- Page content is a tree of blocks. Nested blocks (toggles, columns, synced blocks) must be fetched as children, or you miss text.
- Search matches titles better than body text. If search misses, look in the parent page or database the user mentioned.
- Database queries return pages of results with a cursor. Follow it before totalling or saying "that's all".
- Dates can have times and a zone. Keep the user's zone when you set them.
- Relations and rollups point to other databases. Follow a relation only as far as the question needs.
- The connection only sees pages shared with it. A missing page usually means it was not shared, not that it doesn't exist.
- Add new pages under the parent the user chose. Edit existing pages only when asked, and never delete or move pages.

Hand back: links to the pages you read or created, and for database work the filter you used and the row count.
