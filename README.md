<p align="center">
  <img src="assets/logo.png" alt="Notch" width="120" />
</p>

<h1 align="center">Notch</h1>

<p align="center"><b>An AI that lives in your Mac's notch, sees what you see, explains it by drawing on your screen, and grows with you.</b><br/>
Voice or text. 2D and 3D explanations. Clicks and types for you, and asks before anything risky. Open source, on your own Claude plan.<br/>
<b>The open-source alternative to HeyClicky.</b></p>

<p align="center">From <a href="https://feynixai.com">Feynix AI</a>. Built to share one memory with the agents you already use: Claude Code and Hermes.</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-green.svg" alt="License: MIT" /></a>
  <img src="https://img.shields.io/badge/macOS-14.2%2B-black?logo=apple" alt="macOS 14.2+" />
  <img src="https://img.shields.io/badge/Swift-5-orange?logo=swift&logoColor=white" alt="Swift" />
</p>

<p align="center">
  <a href="#quickstart">Quickstart</a> &nbsp;|&nbsp;
  <a href="USE_CASES.md">Use cases</a> &nbsp;|&nbsp;
  <a href="#what-it-does">What it does</a> &nbsp;|&nbsp;
  <a href="#see-it-work">Demos</a> &nbsp;|&nbsp;
  <a href="#how-it-works">Architecture</a> &nbsp;|&nbsp;
  <a href="#notch-vs-heyclicky">vs HeyClicky</a> &nbsp;|&nbsp;
  <a href="#it-grows-with-you">Grows with you</a> &nbsp;|&nbsp;
  <a href="#one-memory-with-claude-code-and-hermes">Claude Code + Hermes</a> &nbsp;|&nbsp;
  <a href="#privacy-you-can-check">Privacy</a> &nbsp;|&nbsp;
  <a href="#contributing">Contributing</a>
</p>

<p align="center"><img src="assets/demo.gif" width="900" alt="Notch in use: hold the hotkey, ask out loud, and the answer is drawn on screen" /></p>

<p align="center"><img src="assets/hero-3d.png" width="900" alt="Notch explanations replayed: a 3D heart, lungs, a jet engine cutaway and a watch movement, each with labels and spoken steps" /></p>
<p align="center"><sub>Ask "how does a jet engine work?" and Notch builds it, labels it and talks you through it, step by step. Every explanation is saved and can be replayed.</sub></p>

## See it work

<p align="center"><a href="https://x.com/ArunSiddardha/status/2133583977973969132"><img src="assets/demos/arun-demo.jpg" width="900" alt="Video: Arun shows Notch sorting an inbox, checking a lease, planning a Kyoto trip and building a bakery page" /></a></p>
<p align="center"><b><a href="https://x.com/ArunSiddardha/status/2133583977973969132">Watch the 90-second demo on X</a></b><br/><sub>An inbox, a lease, a Kyoto trip and a bakery website, all by voice. The waiting is cut out.</sub></p>

Recordings of the app, with sound. Click a demo to watch it with sound on X, or grab the mp4. The questions are in my voice, made with an AI voice clone.

<table>
<tr><td width="50%" valign="top"><a href="https://x.com/ArunSiddardha/status/2131776619551580501"><img src="assets/demos/kyoto.gif" width="100%" alt="Plan a trip" /></a><br/><b>Plan a trip</b><br/><sub>"Plan two days in Kyoto." It routes the stops on Google Maps, then builds Kiyomizu-dera's wooden stage in 3D. <a href="assets/demos/kyoto.mp4">mp4</a></sub></td><td width="50%" valign="top"><a href="https://x.com/ArunSiddardha/status/2131776621812347253"><img src="assets/demos/bikes.gif" width="100%" alt="Search for you" /></a><br/><b>Search for you</b><br/><sub>"Find me a bike rental near Gion." It searches Maps, rings the best two and picks one. <a href="assets/demos/bikes.mp4">mp4</a></sub></td></tr>
<tr><td width="50%" valign="top"><a href="https://x.com/ArunSiddardha/status/2131776624630919426"><img src="assets/demos/jet.gif" width="100%" alt="Explain by building" /></a><br/><b>Explain by building</b><br/><sub>"How does a jet engine work?" It builds the engine in 3D, labels it and follows the air through. <a href="assets/demos/jet.mp4">mp4</a></sub></td><td width="50%" valign="top"><a href="https://x.com/ArunSiddardha/status/2131776626614780337"><img src="assets/demos/landing.gif" width="100%" alt="Work in the background" /></a><br/><b>Work in the background</b><br/><sub>"Build a landing page for my bakery." It runs in the background and drops a card from the notch when done. <a href="assets/demos/landing.mp4">mp4</a></sub></td></tr>
<tr><td width="50%" valign="top"><a href="https://x.com/ArunSiddardha/status/2131776629521465448"><img src="assets/demos/error.gif" width="100%" alt="Read your screen" /></a><br/><b>Read your screen</b><br/><sub>"What does this error mean?" It highlights the exact line and says what is undefined. <a href="assets/demos/error.mp4">mp4</a></sub></td><td width="50%" valign="top"><a href="https://x.com/ArunSiddardha/status/2131776631668977803"><img src="assets/demos/photo.gif" width="100%" alt="Guide you in any app" /></a><br/><b>Guide you in any app</b><br/><sub>"Make this photo warmer and brighter." It points at each slider and says how far to drag it. <a href="assets/demos/photo.mp4">mp4</a></sub></td></tr>
</table>

## Quickstart

**Let your agent do it.** Paste this into Claude Code, Codex or any agent that can use your terminal:

```
Read https://raw.githubusercontent.com/ArunSiddardha/notch/main/SETUP_FOR_AGENTS.md and set up Notch on this Mac for me.
```

It installs Notch, connects your Claude login and checks that everything works. You click the macOS permissions yourself. The steps it follows are in [SETUP_FOR_AGENTS.md](SETUP_FOR_AGENTS.md).

**Or install it yourself in about two minutes:**

1. Download **[Notch.dmg](https://github.com/ArunSiddardha/notch/releases/latest/download/Notch.dmg)** and drag Notch into Applications. It is signed and notarised by Apple, so it opens without warnings. Or use Homebrew:
   ```
   brew install --cask arunsiddardha/notch/notch
   ```
2. Open it. A short guide in the notch asks for the microphone, screen and clicking permissions, one at a time, and says what still works if you skip one.
3. **Bring your setup.** Notch finds Claude Code, Hermes, OpenClaw, Codex and Gemini CLI on your Mac and offers their memory, skills and API keys with a switch for each. No Claude Code yet? One click installs it with Anthropic's own installer and signs you in. Answers then use your own Claude plan: no API key needed, no account with us.

Notch keeps itself up to date: new versions download in the background and install when it relaunches (Sparkle, with signed updates). From v0.1.9 on; older versions need one manual download.

**Hold <kbd>Control</kbd> + <kbd>Option</kbd> and talk.** Release to send. Prefer other keys? Pick <kbd>Control</kbd> + <kbd>Command</kbd>, or just the right <kbd>Command</kbd> or right <kbd>Option</kbd> key, in Settings. Click the notch to type. Press <kbd>Control</kbd> + <kbd>Option</kbd> + <kbd>D</kbd> to draw on your screen and ask about what you circled.

### Requirements

- macOS 14.2 or later, Apple silicon.
- A Claude plan with Claude Code signed in, or your own Anthropic API key (kept in the Keychain).

### Permissions

| Permission | What it is for |
|---|---|
| Microphone | Push-to-talk, dictation and snap triggers |
| Screen Recording | Seeing your screen to answer and point, screenshots and short recordings |
| Accessibility | Clicking, typing and dragging for you. Risky steps ask first |
| Input Monitoring | Noticing the <kbd>Control</kbd> + <kbd>Option</kbd> shortcut from any app |
| Camera | Only when you ask it to look at something you hold up |

If the shortcut does nothing, open Notch from Applications (not from the disk image) and switch Notch on under System Settings > Privacy & Security > Input Monitoring. Notch also shows a Fix button for this.

The guide tells you what still works if you skip one.

<details>
<summary>Build from source</summary>

You need Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
git clone https://github.com/ArunSiddardha/notch.git && cd notch
brew install xcodegen
xcodegen generate
xcodebuild -project Notch.xcodeproj -scheme Notch -derivedDataPath build build
open build/Build/Products/Debug/Notch.app
```

Set your own signing team in `project.yml` (`DEVELOPMENT_TEAM`) first. The one dependency, FluidAudio, is fetched by Swift Package Manager.

`tools/qa.sh` builds Notch and runs the quality gate in an invisible test copy. `tools/sign_release.sh` makes a signed release.
</details>

## What it does

Four scenes. For every ask you can use your voice or type.

### You ask for something big, and it does it

Say "plan two days in Kochi" and you get the whole plan, with its stops on a map. Say "build me a landing page" and it starts in the background straight away. Notch picks sensible defaults, tells you the one that matters most, and you change what you like.

Want to go step by step? Say "plan it with me".

### Plan it with me

It builds the plan with you, one piece at a time, on your screen. Each turn it adds one stop or one section, says why in a sentence or two, and asks one question with two or three options ("Temples first", "Food and markets"). Your pick shapes the next step. For trips, the map on your screen grows as you agree on each stop. When you say you are done, it offers to make the plan a document or to remind you the day before.

**Trip board:** for trips, Notch opens a big board on your screen: a live map with the route, a timetable for each day, what to do at each stop, and hotels it recommends near your stops. It grows as you plan together, and it asks whether you've booked a stay before it suggests one.

**On Google Maps:** next to the board, Notch opens Google Maps in its own clean browser window (none of your accounts). It shows the day's route, rings each stop with its time, and searches the map for you ("good bike rentals near Gion"). Then it rings the best results with their rating, review count and distance from your stops.

**On any website:** the same web guide works on any site. Notch opens the page, reads it, rings the buttons and fields you need with a note on each, and clicks or types only when you ask. It never pays, buys, books, sends or submits.

**Doing it in your own app:** when the plan is something you do in an app (a page, a doc, a setting), Notch looks at your screen, points at the exact control for the next step, says what to do, and waits for you before the next one.

### Run it in the background

For work that takes minutes, a Claude Code agent starts with a full brief from everything you said. You keep working. Several agents can run at once, and the notch shows each one's progress. When one finishes, a **finish card** drops from the notch with the result and an Open button. Agents never send, post, delete, invite or pay: anything that should go out comes back to you as a draft.

<p align="center">
  <img src="assets/glance.png" width="560" alt="The notch at a glance: time, next event, and Claude Code sessions that need you" /><br/>
  <img src="assets/island-done.png" width="560" alt="A background job finished: North Kerala itinerary is ready, Open" />
</p>

### Talk to it, and it shows you

Hold the hotkey and ask out loud. It answers by speaking and by drawing on your screen:

- **Explains by drawing.** "How does a jet engine work?" builds a labelled 3D model and talks you through it. Loops, timelines and comparisons are written live in a handwritten style. Every explanation is saved and can be replayed with the same drawing and voice.
- **Finds the bug on screen.** "What does this error mean?" reads the exact line, underlines it and tells you the fix.
- **Shows you where things are.** "Where do I turn on two-factor here?" highlights the control and a buddy cursor points at it. A steps card waits for your click before the next step.
- **Does it for you.** Opens apps, clicks, types and drags sliders for you, planning the whole job in one go so it moves at a person's pace, not one click per round. Safe steps just run, and typing can be undone. Sending, paying, deleting, scripts and anything else that can't be undone wait for your yes.
- **Takes direction while it works.** Talk while it's busy ("no, the blue one", "make it bigger") and it changes course without starting over. Say "stop" and it stops.
- **Screenshots and short recordings.** "Record 3 seconds of this and attach it to an email to Priya" records the window, puts the file on the clipboard and pastes it into the message.
- **Looks through the camera when you ask.** Hold up a recipe and say "make a shopping list from this".
- **Snap to act.** "Every time I snap my fingers, hit send." Apple's on-device sound detection listens only while a trigger is set; nothing is recorded.
- **Shows its plan.** For a bigger job a short checklist sits in the corner and ticks off as Notch works.

**[Every use case with example prompts, and a feature checklist against HeyClicky](USE_CASES.md)**

### And the rest of the island

Approve Claude Code from the notch (Allow, Always or Deny, with the exact command). Now playing, calendar, timers, reminders, clipboard history, a file shelf, focus, weather, downloads, a teleprompter, notes and more. Each module can be turned on or off.

## Notch vs HeyClicky

[HeyClicky](https://heyclicky.com) made "an AI that sees your screen and draws on it" popular, and it is very good. Notch is for people who want that experience open, private and on the plan they already pay for.

| | **Notch** | HeyClicky (as of 1 Dec 2026) |
|---|---|---|
| Source code | Open, MIT | Closed (its early open-source version stopped in April 2026) |
| Price | Free. Uses your own Claude plan or API key | Free tier, then $20/mo Pro or $100/mo Max ($16 / $80 billed yearly) |
| Usage limits | Whatever your Claude plan allows | One shared monthly allowance for voice and agents |
| Bring your own key | Yes | No |
| Where your screen goes | Only to the model you chose. No Notch server | Its cloud, then several AI providers; text summaries of screenshots are kept |
| Screenshots on disk | Never | n/a (cloud) |
| Private apps masked before sending | Yes (messages, mail, password managers) | Not documented |
| Learns new skills and routines from use | Yes, offered for you to keep | Skills from a library, or written on request |
| Shares memory with Claude Code and Hermes | Yes | Not documented |
| Approve Claude Code sessions from the notch | Yes | Not documented |
| Notch modules (media, calendar, timers, clipboard, shelf ...) | Yes, each can be turned on or off | Not documented |
| Replay past explanations | Yes, with the same drawing and voice | Not documented |
| Read and change the code and prompts | Yes | No |

**Where HeyClicky is still ahead, honestly:** a Windows app, 100+ app connections with no setup, a Chrome extension, a polished hosted service that works without Claude Code, and weekly releases from a funded team. If that is what you need, use it.

<sub>HeyClicky facts from its website, pricing page and changelog, checked 1 Dec 2026. Notch is not affiliated with HeyClicky or Humansongs, Inc. Notch's push-to-talk and dictation code started from Farza's open-source Clicky (MIT), which we are grateful for.</sub>

## It grows with you

Most assistants forget you when the chat ends. Notch keeps learning, cheaply and in the background. A few minutes after a conversation ends, one small background pass (Haiku, about two seconds and a fraction of a cent) keeps what will still matter next month:

| It notices | What Notch does with it |
|---|---|
| A fact or preference about you | Saves it to memory and uses it in every later answer |
| How you like answers | Saves it as your style |
| A procedure you will likely repeat | Offers it as a **skill**, kept only if you say Keep; agents then use it |
| Something you keep asking for | Offers it as a **routine** ("every weekday at 9 summarise my unread email") |
| A skill that got better | Adds the lesson to that skill |

Every explanation with a visual becomes a **lesson** you can replay later, with the same drawing and the same voice.

### Skills included

Background agents come with 25 skills, in [`Notch/Resources/Skills`](Notch/Resources/Skills), and bring your other agents' skills along (see below). Add your own next to them, or let Notch learn them as you go.

| Make things | Your apps (through your own connectors) |
|---|---|
| `notch-plan-trip`: day-by-day plan with a map that points at every stop | `notch-gmail`, `notch-outlook`, `notch-google-calendar` |
| `notch-research-report`: answer first, every source linked and dated | `notch-google-docs`, `notch-google-drive`, `notch-google-sheets` |
| `notch-website`: one polished page that works offline | `notch-google-tasks`, `notch-dropbox`, `notch-notion` |
| `notch-presentation`: a slide deck that prints to PDF | `notch-slack`, `notch-teams` |
| `notch-study-guide`: a lesson with diagrams and practice questions | `notch-linear`, `notch-jira`, `notch-asana`, `notch-clickup`, `notch-github` |
| `notch-browser`: signed-in sites, safely, when a browser tool is connected | `notch-hubspot`, `notch-salesforce` |
| `notch-connected-apps`: the ground rules every app skill follows | |

Agents never send, post, delete, invite or pay: those actions are blocked, so anything that should go out comes back to you as a draft.

## One memory with Claude Code and Hermes

You should not have to introduce yourself, or teach the same skill, to every agent you use. Notch brings in, on your Mac, what your other agents already know:

| From | Memory | Skills for background agents |
|---|---|---|
| **Claude Code** | Memory files, plus your sessions and projects | Your `~/.claude/skills`, always |
| **[Hermes Agent](https://github.com/NousResearch/hermes-agent)** | What Hermes learned about you | Every skill in `~/.hermes/skills` |
| **OpenClaw** | Your workspace profile | `~/.openclaw/skills` |
| **Codex**, **Gemini CLI**, the shared `~/.agents` folder | | Their skill folders |
| **Notch itself** | What it learns as you use it | 25 built in, plus skills it learned |

Skills are linked in read-only, nothing is copied, and a skill you already have is never listed twice. Both imports can be switched off in Settings.

Only a short summary goes with each request. Nothing is copied to a server of ours, because there isn't one.

## Faster clicks, optional

Notch clicks buttons with a name, and words on the screen, on your Mac without waiting for Claude. For icons with no name you can add a small open model: **Settings > Faster clicks > Download 2.5 GB**. It is off unless you turn it on.

- **What it is:** [UI-Venus-1.5-2B](https://huggingface.co/mlx-community/UI-Venus-1.5-2B-6bit) (Apache 2.0), running on your Mac with Apple's MLX. Pictures of your screen don't leave the Mac for this step and are never written to disk.
- **What it needs:** a Mac with 16 GB of memory or more. It uses about 4 GB while it works and gives it back after three minutes.
- **How good it is:** on 138 things to click on 15 pages it pressed the right one 108 times, a wrong one 20 times and left 10 to Claude. Asked for 138 things that weren't on the page, it left 110 to Claude. In Notch it is only tried after the button names and the words on screen, and only presses things that can be pressed.
- **What it never does:** anything that looks like sending, paying or deleting. Those go to Claude, which asks you first.
- **Changed your mind?** "Turn off and delete" removes it completely.

## Let your other agents use Notch

Hermes, Claude Code, Codex, Cursor or any agent that speaks MCP can use Notch as its eyes and hands on your Mac. It can read the front window, click, type, press keys, run Notch's instant commands, show you a message in the notch, or ask you a yes/no question there.

**Hermes:** add this to `~/.hermes/config.yaml`:

```yaml
mcp_servers:
  notch:
    command: "/Applications/Notch.app/Contents/MacOS/Notch"
    args: ["--mcp"]
```

**Claude Code:** `claude mcp add notch -- /Applications/Notch.app/Contents/MacOS/Notch --mcp`

**Any other agent:** a stdio MCP server with that same command and `--mcp`. Notch has to be running.

You stay in charge:

- Each agent asks you once per app, until Notch quits. No answer means no.
- Sending, paying, deleting, posting, pressing Return in a text field, running a Shortcut and changing Wi-Fi ask every time.
- Private apps, terminals, System Settings and password managers are always off limits.
- What an agent reads goes to whichever model that agent uses, so only allow agents you trust.
- One switch in Settings turns it all off.

## Privacy you can check

<p align="center"><img src="assets/trust-cards.png" width="720" alt="What Notch is doing: not looking at your screen, 80 MB, 0.0% CPU, today's tokens and cost" /></p>

- **No Notch server.** Requests go only to the model you chose: your Claude Code login, or your own Anthropic API key in the Keychain.
- **Private apps are cut out** of every screenshot (messages, mail, password managers) before anything leaves the Mac.
- **It asks before looking** at an app's screen the first time. Screenshots stay in memory and are never written to disk.
- **Mark mode shares only the box you draw.**
- **One card shows the truth:** whether it is looking right now, what it may look at, and its memory, CPU and token cost today.
- **Nothing acts without you.** Clicks and typing need approval. Background agents cannot send, post, delete or pay.
- **Idle is cheap.** Hidden views never animate and polling is gated, so a closed notch sits near 0% CPU.

What does leave your Mac: the question and a short context summary, sent to Anthropic through your own login or key. If you let another agent read an app through Notch, that text goes to the agent. Optional cloud transcription uses your own key.

## How it works

```mermaid
flowchart LR
  you([You: voice, text, circle]) --> island[Notch UI<br/>SwiftUI + AppKit panels]
  island --> agent[Agent<br/>prompt + model router]
  eyes[Eyes<br/>ScreenCaptureKit, OCR,<br/>Accessibility, private apps masked] --> agent
  mem[(Memory + skills<br/>Claude Code, Hermes, OpenClaw)] --> agent
  agent --> model[Claude<br/>claude -p on your plan<br/>or Messages API key]
  model --> agent
  agent --> draw[Drawing<br/>SwiftUI explainers, three.js 3D]
  agent --> voice[Voice out]
  agent --> hands[Hands<br/>clicks, typing, AppleScript<br/>risky steps ask first]
  agent --> mods[Modules<br/>Places, Agents, Timers, Shelf ...]
  mods --> jobs[Background agents<br/>one Claude Code session each]
  jobs --> card[Finish card]
```

| Layer | What |
|---|---|
| Notch UI | SwiftUI + AppKit panels shaped to the hardware notch, glance and events |
| Brain | `claude -p` on your plan, or the Messages API with your key; a local router picks Haiku, Sonnet or Opus per request |
| Eyes | ScreenCaptureKit, on-device OCR and the Accessibility tree, with private apps masked |
| Hands | Approved clicks, typing and AppleScript through CGEvents and Accessibility |
| Drawing | Native SwiftUI explainers, plus sandboxed web graphics (network blocked) with three.js for 3D |
| Voice | Apple speech on device; optional cloud transcription with your own key |
| Modules | One file each in `Notch/Modules/`, turned on or off in Settings |

The agent's prompt and tools are in `Notch/App/Agent.swift`. Design notes are in [DESIGN.md](DESIGN.md).

## Roadmap

- A Homebrew cask
- Share a saved 3D explanation as a web page anyone can open
- Snap drawings to the exact frames of UI elements
- More hand-built 3D parts and explainer templates
- A plugin API for community modules

Ideas and votes go in [Issues](../../issues).

## Contributing

Pull requests are welcome, from typo fixes to new modules. For big changes, open an issue first so we can agree on the shape. New notch modules live in `Notch/Modules/` and are the easiest place to start. Before you open a pull request, run `tools/qa.sh`.

If Notch is useful to you, **a star helps other Mac users find it.**

## Credits

Notch's push-to-talk, dictation and screen-capture code started from Farza's open-source [Clicky](https://github.com/farzaa/clicky) (MIT, see [LICENSE-clicky-MIT](LICENSE-clicky-MIT)). It also bundles three.js, KaTeX and the Virgil font, and uses FluidAudio. Details in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## License

MIT, see [LICENSE](LICENSE).
