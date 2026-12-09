---
name: notch-google-sheets
description: Use whenever the job touches Google Sheets: read a sheet, answer questions from the numbers, build a summary or chart-ready table, clean up data, or add rows and formulas the user asked for.
---

# Google Sheets

Follow notch-connected-apps.

## Reading
- Ranges use A1 notation with the tab name: `'Sales 2026'!A1:F200`. List the tabs first, since the first tab is not always the data.
- Read values as shown (formatted) to report, and as raw values to calculate. Dates may come back as serial numbers counted from 30 Dec 1899.
- Find the header row before assuming columns. Real sheets often have a title or notes above it, merged cells and blank rows.

## Calculating
- Do the maths yourself in code or careful steps over the full range, and show the formula you would use so the user can check it in the sheet.
- Watch for totals rows inside the data, numbers stored as text, mixed currencies and hidden rows or filters.

## Writing
- Write only where the user said: a new tab named after the task is safest. Never overwrite cells that hold data or formulas unless asked.
- Appending rows puts them after the last row with data. Check that it lands in the right table.
- After writing, read the range back.

Hand back: the answer, the range it came from, and a link to the sheet and tab.
