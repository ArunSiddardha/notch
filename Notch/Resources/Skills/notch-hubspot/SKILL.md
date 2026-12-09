---
name: notch-hubspot
description: Use whenever the job touches HubSpot: find a person, company or deal, forecast the month, total the pipeline, record a note or call, set a follow-up, or advance a deal.
---

# HubSpot

Follow notch-connected-apps.

- Filter and read by internal property names (`dealname`, `closedate`, `amount`, `dealstage`, `hubspot_owner_id`), never the labels shown on screen. The property definitions list names and dropdown options.
- Search returns a few default properties unless you name the ones you need. Pages are small, up to 100, with a cursor. Never total from one page.
- Filters inside one group are AND; for OR use several groups. A contact can be fetched directly by email.
- Deal stages belong to a pipeline, and the same label can exist in several pipelines, so use stage ids. Owners have owner ids, which are not user ids.
- Dates filter as epoch milliseconds. Date-only fields sit at midnight UTC, so work out "this month" in the user's zone and convert.
- Notes, calls and tasks only show on a record when associated to it, and the association type depends on both objects. Check the record shows it afterwards.
- Lifecycle stage (lead → customer) is not the same as lead status. Duplicates are common: match on email or domain before creating anything.
- Logging a note or task notifies no one; changing an owner may. Never merge, archive or delete.

Hand back: totals with currency (and whether weighted by probability), records with links, and what was logged where.
