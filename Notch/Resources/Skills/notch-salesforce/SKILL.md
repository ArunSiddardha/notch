---
name: notch-salesforce
description: Use whenever the job touches Salesforce: forecast and pipeline numbers, who sits on an account and what is open there, opportunities near their close date, logging activity, or adding leads and contacts.
---

# Salesforce

Follow notch-connected-apps.

## SOQL that works
- Use API names. Custom fields end in `__c`; follow relationships with `__r` (`Account.Owner.Name`, `Custom__r.Name`).
- Aggregates (`SUM(Amount)`, `COUNT(Id)`) go with `GROUP BY`. Don't write `AS` aliases.
- Child records come through subqueries: `(SELECT Name FROM Contacts)`.
- Date literals (`THIS_QUARTER`, `NEXT_N_DAYS:30`) resolve in the user's Salesforce zone; datetimes come back in UTC. Date and datetime fields take different literal formats.
- Large results continue at a next-records URL. Follow it, then compute totals yourself.

## Things that surprise people
- An empty result can mean you can't see the field or the records, not that none exist. Say so.
- Stage and other picklist values depend on the record type.
- Id prefixes tell you the object: 001 account, 003 contact, 006 opportunity, 00Q lead, 500 case. On a task, "who" is a contact or lead and "what" is an account, opportunity or case.
- Writes can fail on validation rules or required fields. Report the rule's message as it is.
- Sandbox and production are different orgs. Name the one you used. Heavy looping can hit API limits, so query in bulk.
- Email from Salesforce goes out immediately, so Notch only drafts it.

Hand back: how many records the answer covers, totals with currency, and record links read back by id.
