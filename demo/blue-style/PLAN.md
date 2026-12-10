# Notch demo in the style of Blue's launch video

Reference: Blue, "The voice assistant your phone has been missing" (YouTube PJV27Nd9eiI, 1:59, 19 Aug 2025).

## How Blue's demo is built

- **A real person in a real moment.** A man drives on a freeway, hands on the wheel. He never touches the phone. That is the whole pitch: it works while your hands are busy.
- **One continuous conversation, no chapters.** It goes Slack catch-up, then reply to Peter, then share a doc in Google Docs, then back to Slack, then upload a receipt in Mercury. Each task leads into the next.
- **Natural speech.** He says "uh" and "um" and changes his mind mid-task ("share it, but don't give him edit access, make it comment access"). The assistant adapts. That correction is the strongest beat in the video.
- **The assistant confirms before risky actions.** "You're about to give decker@gmail.com edit access… should I share it now?"
- **Three shots on rotation:**
  1. his face as he talks;
  2. the phone in its dash mount;
  3. a side composite: him on the left, a clean screen recording of the phone on the right.
- **Silent work.** While the agent works there is no voiceover, only music (0:49-0:54, 1:13-1:17).
- **No captions, chapter pills or feature labels.** The look is a warm, cinematic film grade, shot in 4K.
- **The ending.** The logo appears on the car's own screen, then a black card reads "Early access at heyblue.com". It opens on Siri handing over: "Thanks, Siri. I'll take it from here."

## The Notch version

**Setting:** Arun at his Mac with his hands busy, for example eating lunch at his desk or packing a bag for the trip. He talks to the notch the whole time and never touches the keyboard or trackpad.

**One conversation, about 2 minutes:**
1. "Hey Notch, I'm off to Kyoto on the 18th. Can you plan two days?" Notch asks "Plan it with me?" and he says "Yeah, let's do it together."
2. The trip board opens, and the real Google Maps draws the Day 1 route with every stop ringed and its time.
3. **Correction beat (our version of Blue's "comment access"):** "Actually, skip Nishiki Market, it'll be packed. Something quieter for lunch?" Notch swaps the stop, and the route and board update.
4. "Find me a good bike rental near Gion for day two." Notch searches Google Maps itself and rings the best one with its rating, reviews and distance.
5. **Confirm before acting:** "Book it?" Notch says: "I can open their booking page and fill your dates, but you press Book." It stops there, since Notch never pays or books.
6. "Thanks, Notch." Hard cut to the logo, then a black card: "Notch. For Mac. github.com/ArunSiddardha/notch".

**Shots:**
- **A (face):** phone on a tripod, at 45° to him, at eye level, with window light.
- **B (screen in context):** the MacBook from behind his shoulder, notch visible, screen slightly soft.
- **C (composite):** him on the left, Notch's own 4K screen recording on the right. Built in the edit from A plus the screen take; the recorder already captures only Notch's windows.

**Rules carried over from Blue:** no chapter pills, no keyboard chips, no captions. Music under the silent work moments. A warm grade on A and B. The screen stays crisp.

## What is needed from Arun (only things I can't do)

1. **Footage** filmed on his phone, 4K, landscape:
   - **A:** him saying each of the six lines naturally, all six in one long take.
   - **B:** 10-15 s over-the-shoulder at the Mac.
   - **Extra:** a 5 s wide shot of the room.
2. **His voice** comes from shot A's audio, so it replaces the stand-in voice.
3. Whether he wants the correction beat (swap Nishiki) and the booking page beat (5). Each needs a small app change, about an hour of work.

## What I do (no footage needed)

- Make the app handle the correction ("skip X, something quieter") so it swaps the stop, re-routes and re-rings.
- Record the screen take with his real lines, timed to his footage.
- Build the edit:
  - A/B/C rotation;
  - the composite;
  - music that ducks under his voice;
  - the end card;
  - a 9:16 cut for X and LinkedIn.
