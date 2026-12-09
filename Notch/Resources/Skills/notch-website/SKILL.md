---
name: notch-website
description: Use when the task is to build a web page, landing page, portfolio, one-page app or prototype. Produces one polished, offline index.html with real copy.
---

# One-page website

## Before writing
- Decide who it is for and the one action the page should get (sign up, contact, buy, read).
- Write the real copy first: headline that says what it is, a line on who it is for, 3 benefits with proof, one call to action. No lorem ipsum.

## Build
- One index.html with inline CSS and JS. No external fonts, scripts, images or CDNs: use system fonts, inline SVG icons and CSS gradients.
- Layout: a clear hero, then sections that each make one point. Body text 16px or more, line length under 75 characters, generous spacing.
- Colour: one accent colour, neutral background, contrast that passes WCAG AA.
- Works at 390px and 1280px wide; buttons at least 44px tall; visible focus states.
- Forms do not post anywhere; show a friendly confirmation instead.

## Check before finishing
Re-read the HTML once: nothing overlaps or overflows, every link and button does something, no network requests, headings are in order.
