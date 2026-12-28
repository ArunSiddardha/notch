# Notch: notes for AI agents

**Installing Notch for a user?** Follow [SETUP_FOR_AGENTS.md](SETUP_FOR_AGENTS.md). Don't build from source for that.

**Working on the code?**

- Native macOS app in Swift (SwiftUI and AppKit), macOS 14.2+, Apple silicon. `project.yml` is the source of the Xcode project: edit it and run `xcodegen generate`, never edit `Notch.xcodeproj` by hand. Run it after adding a file too.
- Build: `xcodebuild -project Notch.xcodeproj -scheme Notch -configuration Debug -derivedDataPath build build`. Set your own `DEVELOPMENT_TEAM` in `project.yml` first.
- Before a pull request, run `tools/qa.sh`. It builds Notch and tests an invisible, silent copy. It makes a few Claude calls on your own plan.
- Any `NOTCH_*` environment variable except `NOTCH_LOG` starts a test copy: hidden, silent, and it doesn't react to the talk keys. Use one so you never disturb the user's running Notch.
- `Notch/App/Agent.swift` holds the main loop and the prompts. The system prompt must stay the same for every question, because prompt caching depends on it. Anything that changes per question goes in the user message.
- `Notch/App/FastClicks.swift` is the optional click model. Its helper program lives in `NotchClick/` and is not needed to build Notch: run `NotchClick/build.sh` only if you want the feature in your build (it needs `xcodebuild -downloadComponent MetalToolchain`).
- `Notch/App/AgentBridge.swift` lets other agents use Notch over MCP (`Notch --mcp`). Every tool that reads or acts must go through its approval and off-limits checks.
- `Notch/App/Overlay.swift` draws on the screen, `NotchPanel.swift` is the notch itself, and `Notch/Modules` has one file per feature.
- Keep these promises: sending, paying, deleting, scripts and anything else that can't be undone always wait for the user's yes; screenshots are never written to disk; nothing goes through a server of ours.
