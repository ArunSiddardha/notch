---
name: notch-presentation
description: Use when the job is to make a presentation, pitch deck, lesson deck or slide summary. Produces one offline slides.html (arrow keys to move, prints to PDF) with real content and clear visuals.
---

# Slide deck

## Story first
- Write the deck as a list of headlines before designing anything. Each slide makes one point, and its headline is that point as a sentence ("Costs fell 40% after the switch", not "Costs").
- Order: the answer or ask first, then the reasons, then the proof, then the next step. 8 to 12 slides unless the user said otherwise.
- Numbers get their source and date in small text on the slide.

## Build
- One slides.html with inline CSS and JS, no network: 16:9 slides, left and right arrow keys and click to move, a slide counter, and a print stylesheet so "Save as PDF" gives one slide per page.
- Big type: headline 40px or more, body 24px or more, at most 3 bullets of under 10 words each.
- Visuals over text: simple inline SVG charts drawn from the real numbers, diagrams, one strong image idea per slide, consistent colours with one accent.
- Speaker notes as hidden text per slide, shown with the N key.

## Check
Click through every slide once in your head: nothing overflows, every number has a source, the last slide says what to do next.
