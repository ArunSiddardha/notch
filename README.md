# Notch

A native macOS assistant that lives in the notch. Talk or type, it sees your screen,
explains things by drawing over your apps, and does Mac actions only after you approve them.
It also carries everyday notch modules (now playing, calendar, timers, clipboard, shelf and more).

Working name. Status: early, built for macOS 14.2+ on Apple silicon.

## Build

Requires Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

    xcodegen generate
    xcodebuild -project Notch.xcodeproj -scheme Notch -derivedDataPath build build
    open build/Build/Products/Debug/Notch.app

Set your own signing team in `project.yml` (`DEVELOPMENT_TEAM`) before building.

## Models

- Default: your local Claude Code login (`claude -p`), so usage counts against your own Claude plan.
- Or your own Anthropic API key, stored in the macOS Keychain (Settings).

Nothing is sent anywhere except the model provider you choose.

## Permissions

Screen Recording (to see the screen), Microphone (voice), Accessibility (only when you
let it click or type for you). The menu bar item has "Grant permissions…".

## Use

- Hold Control+Option to talk, release to send. Click the notch to type.
- Control+Option+D: draw on screen and ask about what you circled.

## Layout

- `Notch/App`: app, notch panel, agent loop, overlay drawings and explainers
- `Notch/Modules`: notch modules (media, calendar, timers, clipboard, shelf, ...)
- `Notch/Reused`: MIT code adapted from Clicky (see `THIRD_PARTY_NOTICES.md`)
- `Notch/Resources`: bundled fonts and JS libraries with their licences

## Licence

MIT, see `LICENSE`. Third-party parts: `THIRD_PARTY_NOTICES.md`.
