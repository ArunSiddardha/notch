//
//  Instant.swift
//  Simple asks answered on the Mac in a few milliseconds, with no Claude call: timers, volume, music, focus,
//  opening an app, running one of the user's Shortcuts. The whole sentence must match a strict pattern; anything
//  else (a doubt, an extra clause, a question) goes to Claude as before. Each hit is counted in the usage log as
//  0 tokens (kind "instant"), so the user can see what it saved. English only for now. Our own design.
//

import AppKit

@MainActor
enum Instant {
    struct Hit {
        let command: String          // module command, or "app.open"
        let args: String
        let reply: (String) -> String
    }

    /// Off switch for testing or if a user prefers every ask to go through Claude.
    static var enabled: Bool { UserDefaults.standard.object(forKey: "instantCommands") as? Bool ?? true }

    static func match(_ raw: String) -> Hit? {
        guard enabled else { return nil }
        var t = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
        for p in ["hey notch, ", "hey notch ", "notch, ", "notch ", "please ", "can you ", "could you "] where t.hasPrefix(p) { t = String(t.dropFirst(p.count)) }
        if t.hasSuffix(" please") { t = String(t.dropLast(7)) }
        guard t.count <= 60, !t.contains(" and "), !t.contains(" then ") else { return nil }   // two things at once: Claude

        // timers: "set a timer for 10 minutes", "10 minute timer for tea", "timer 90 seconds"
        if let m = t.firstMatch(of: #/^(?:set |start )?(?:a |an )?(?:timer|countdown)(?: for)? (\d+) ?(seconds?|secs?|s|minutes?|mins?|m|hours?|hrs?|h)(?: (?:for|called|named) ([a-z0-9 ]{1,24}))?$/#)
            ?? t.firstMatch(of: #/^(?:set |start )?(?:a |an )?(\d+) ?(seconds?|secs?|s|minutes?|mins?|m|hours?|hrs?|h) timer(?: (?:for|called|named) ([a-z0-9 ]{1,24}))?$/#) {
            let unit = String(m.output.2).first == "s" ? "s" : String(m.output.2).first == "h" ? "h" : "m"
            let label = m.output.3.map { " " + String($0) } ?? ""
            return Hit(command: "timer.start", args: "\(m.output.1)\(unit)\(label)") { $0 }
        }
        if t.wholeMatch(of: #/(?:cancel|stop|clear) (?:the |my )?timer/#) != nil { return Hit(command: "timer.cancel", args: "") { $0 } }

        // volume
        if let m = t.firstMatch(of: #/^(?:set )?(?:the )?volume (?:to |at )?(\d{1,3})(?: ?%| percent)?$/#), let n = Int(m.output.1), n <= 100 {
            return Hit(command: "volume.set", args: "\(n)") { $0 }
        }
        if t.wholeMatch(of: #/mute(?: the)?(?: mac| sound| volume| audio)?/#) != nil { return Hit(command: "volume.mute", args: "") { $0 } }
        if t.wholeMatch(of: #/unmute(?: the)?(?: mac| sound| volume| audio)?/#) != nil { return Hit(command: "volume.unmute", args: "") { $0 } }

        // music (only when it would do what was asked: "pause" while already paused is left alone)
        let playing = ModuleCenter.shared.modules.compactMap { $0 as? NowPlayingModule }.first?.isPlaying
        if t.wholeMatch(of: #/(?:pause|stop)(?: the)?(?: music| song| track| spotify)?/#) != nil, playing == true {
            return Hit(command: "music.playpause", args: "") { _ in "Paused." }
        }
        if t.wholeMatch(of: #/(?:play|resume)(?: the)?(?: music| song| track| spotify)?/#) != nil, playing == false {
            return Hit(command: "music.playpause", args: "") { _ in "Playing." }
        }
        if t.wholeMatch(of: #/(?:next|skip)(?: (?:this )?(?:song|track))?|(?:play )?(?:the )?next (?:song|track)/#) != nil { return Hit(command: "music.next", args: "") { _ in "Next." } }
        if t.wholeMatch(of: #/(?:previous|last|go back a)(?: song| track)|(?:play )?(?:the )?previous (?:song|track)/#) != nil { return Hit(command: "music.previous", args: "") { _ in "Previous." } }
        if t.wholeMatch(of: #/what(?:'s| is) (?:playing|this song)|what song is (?:this|playing)/#) != nil { return Hit(command: "music.now", args: "") { $0 } }

        // lyrics of the song playing now
        if t.wholeMatch(of: #/(?:show (?:me )?)?(?:the )?lyrics(?: (?:of|for|to) (?:this|the) song)?/#) != nil {
            return Hit(command: "music.lyrics", args: "") { $0 }
        }

        // teleprompter with the copied script
        if t.wholeMatch(of: #/(?:open |start |show )?(?:the |my )?(?:teleprompter|prompter)(?: with (?:my |the )?(?:clipboard|script|copied text))?/#) != nil {
            return Hit(command: "prompter.start", args: "clipboard") { $0 }
        }
        if t.wholeMatch(of: #/(?:stop|close|hide) (?:the )?(?:teleprompter|prompter)/#) != nil { return Hit(command: "prompter.stop", args: "") { $0 } }

        // learning: quiz on what Notch explained before
        if t.wholeMatch(of: #/(?:quiz|test) me(?: (?:on|about) (?:what i (?:learned|learnt)|my lessons|it))?|(?:start )?(?:my )?review(?: my lessons)?|review (?:time|questions)/#) != nil {
            return Hit(command: "review.start", args: "") { $0 }
        }

        // mirror before a call
        if t.wholeMatch(of: #/(?:show (?:me )?)?(?:the |a )?(?:mirror|camera mirror)|how do i look|check my (?:face|hair|camera)/#) != nil {
            return Hit(command: "mirror.show", args: "") { $0 }
        }

        // focus
        // "focus", "focus 25", "start focus for 25 min", "focus for an hour", "start a pomodoro", "focus for half an hour"
        if let m = t.firstMatch(of: #/^(?:start |begin )?(?:a |an |my )?(?:focus(?: session| mode| timer)?|pomodoro)(?: for)?(?: (\d{1,3}) ?(?:minutes?|mins?|m)?| (?:an|1|one) ?(hour)| half an (hour))?$/#) {
            let mins = m.output.1.map(String.init) ?? (m.output.2 != nil ? "60" : m.output.3 != nil ? "30" : "25")
            return Hit(command: "focus.start", args: mins) { $0 }
        }
        if t.wholeMatch(of: #/(?:stop|end) (?:the )?focus(?: session| mode)?/#) != nil { return Hit(command: "focus.stop", args: "") { $0 } }
        if t.wholeMatch(of: #/(?:take|start) a (?:short )?break/#) != nil { return Hit(command: "focus.break", args: "5") { $0 } }

        // open an installed app by its exact name: "open safari", "launch final cut pro"
        if let m = t.firstMatch(of: #/^(?:open|launch|start) (?:the )?([a-z0-9 .\-]{2,40}?)(?: app)?$/#), let url = appURL(String(m.output.1)) {
            let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            return Hit(command: "app.open", args: url.path) { _ in "Opening \(name)." }
        }

        // one of the user's Shortcuts by its exact name: "run log water", "run the shortcut morning"
        if let m = t.firstMatch(of: #/^run (?:the |my )?(?:shortcut )?(.{2,50}?)(?: shortcut)?$/#), shortcutNames.contains(String(m.output.1)) {
            return Hit(command: "shortcut.run", args: String(m.output.1)) { $0 }
        }
        return nil
    }

    /// Runs a hit; returns the short reply to show and speak.
    static func run(_ h: Hit) async -> String {
        if h.command == "app.open" {
            let ok = await withCheckedContinuation { c in
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: h.args), configuration: NSWorkspace.OpenConfiguration()) { _, e in c.resume(returning: e == nil) }
            }
            return ok ? h.reply("") : "I couldn't open that."
        }
        return h.reply(await ModuleCenter.shared.run(h.command, args: h.args))
    }

    // MARK: lookups (cached; no polling)

    private static var apps: (map: [String: URL], at: Date)?
    private static func appURL(_ name: String) -> URL? {
        if apps == nil || Date().timeIntervalSince(apps!.at) > 600 {
            var map: [String: URL] = [:]
            let fm = FileManager.default
            for dir in ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                        fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path] {
                for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".app") {
                    map[String(f.dropLast(4)).lowercased()] = URL(fileURLWithPath: dir).appendingPathComponent(f)
                }
            }
            apps = (map, Date())
        }
        return apps?.map[name.trimmingCharacters(in: .whitespaces)]
    }

    /// Shortcut names, lowercased, read once in the background and refreshed every 10 minutes.
    private static var shortcutNames: Set<String> = { refreshShortcuts(); return [] }()
    private static var shortcutsAt = Date.distantPast
    private static func refreshShortcuts() {
        guard Date().timeIntervalSince(shortcutsAt) > 600 else { return }
        shortcutsAt = Date()
        DispatchQueue.global(qos: .utility).async {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts"); p.arguments = ["list"]
            let o = Pipe(); p.standardOutput = o; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return }
            let names = Set(String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
            DispatchQueue.main.async { MainActor.assumeIsolated { shortcutNames = names } }
        }
    }
    /// Call when Notch starts so the first "run …" can match.
    static func warm() { _ = shortcutNames; refreshShortcuts() }
}
