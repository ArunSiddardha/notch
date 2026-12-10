# Human watch: notch-demo-v2.mp4 (158 s, 10 Dec 2026)

Watched in full at 2 s spacing (sheets in qc/v2 to v2e), checked the flow at 6 s, and listened with claude-ears on 10-50 s.

## Fixed during the watch
- zoompan jitter | the card jumped between positions | replaced with fixed crops and the framed notch close-up
- chapter strip covered the card, the dock and captions | moved bottom-left and made compact
- typing shots showed long chat history | <newchat> before each chapter
- agent finish text "couldn't open it in the browser" | prompt fix, then a new take
- overlapping segments 68-90 and 86.5 | trimmed to 86
- yellow sticky notes carried across chapters | clearAll and a no-stickies rule
- audio: voice masked by the music (+0.4 LU) | music gain 0.30 to 0.07, highpass 70 Hz, low-shelf cut, stronger sidechain ducking. The listening check now says "voice clear, music a subtle underscore"

## Known, not fixed (app-level; needs a new take)
- ~1:52 | the finish card header sits under the jet peek card | JobCards should sit below an open peek
- ~2:30 | the jet peek card covers the top of the bakery page | dismiss the peek before <open-agent>
- Vibrance shot | a small chip reads "Fix the permission popup" (the model saw a macOS dialog on screen) | close the dialogs, then re-take
