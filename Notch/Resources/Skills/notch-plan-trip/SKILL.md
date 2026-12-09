---
name: notch-plan-trip
description: Use when the task is to plan a trip, a day out, a weekend, a food crawl or a route ("plan 5 days in Kerala", "what can I do in Lisbon on Saturday", "best route through these places"). Makes one offline index.html with a real map that points at every stop in order, day by day.
---

# Plan a trip with a map that points

The user wants to see where to go, in what order, and why. The map is the heart of the page, not decoration.

## 1. Get the plan right first
- Match the ask exactly: number of days, start point, dates, who is travelling, budget, pace.
- Pick fewer, better stops. 3 to 5 a day is plenty; a day with 2 hours of driving gets 2 or 3.
- Order stops so the route never doubles back. Group nearby places on the same day.
- Check what can break the day: opening days and hours, ticket booking, closed seasons, monsoon or heat, ferry and train times. Use WebSearch and note the date you checked.
- Give real travel times between stops (by road, walk or transit), not straight-line guesses.

## 2. Get real coordinates
For every stop, find latitude and longitude from a reliable page (official site, Wikipedia, OpenStreetMap). Write them into the page data. Never invent coordinates.

## 3. Draw the map as inline SVG (no tiles, no scripts from the internet)
- Project with a simple equirectangular fit: x = (lon - minLon) * scale, y = (maxLat - lat) * scale * 1.0, using the bounding box of all stops plus 12% padding. Keep the aspect ratio true.
- A soft land shape or coastline is optional; never leave an empty box.
- Route: one smooth curved path through the stops in visit order, one colour per day.
- Pins: numbered circles in visit order (1, 2, 3 ... across the whole trip), filled with the day colour, white number, thin dark outline.
- Labels: short place names beside each pin. Nudge labels apart so none overlap a pin or another label.
- Add a small legend (Day 1, Day 2 ... with colours) and a scale hint ("about 40 km across").

## 4. Make the map point
- Each day has a list of stop cards under the map: number, name, why it is worth it (one line), time to spend, opening hours, travel time to the next stop.
- Hovering or tapping a card makes its pin grow and pulse and draws a ring around it; tapping a pin scrolls to its card.
- A day selector (All, Day 1, Day 2 ...) dims the other days on the map.
- Each day gets an "Open this day in Apple Maps" button (the main one):
  `https://maps.apple.com/directions?source=<first>&waypoint=<a>&waypoint=<b>&destination=<last>&mode=driving`
  (`mode` is driving, walking, transit or cycling). Write each stop as its coordinate `lat,lon` from `place.pin`, not its
  name, so Maps lands on that exact place and not a namesake. Repeat `waypoint` once per stop, at most 14.
- Beside it, a smaller "Google Maps" link to the same day:
  `https://www.google.com/maps/dir/?api=1&origin=<lat,lon>&destination=<lat,lon>&waypoints=<lat,lon>|<lat,lon>&travelmode=driving`.
- To open the whole trip straight away, call `place.open` with `all` (Apple Maps) or `google`.

## 5. Finish
- Top of the page: the trip in one line ("5 days, 14 stops, mostly by car, best in Oct to Mar"), then the map.
- Practical box: where to stay each night, rough daily budget, what to book ahead.
- It must work opened as a local file with no internet, at 390px and 1280px wide.
- Re-read the page once: no overlapping labels, every pin has a card, numbers match the order.
