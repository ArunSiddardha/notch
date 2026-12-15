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
        // "left, down, left, up", "press enter three times", "space": arrow and key sequences pressed on the Mac at once
        if let seq = keySequence(t) { return Hit(command: "mac.keys", args: seq.joined(separator: ",")) { _ in "" } }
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

        // Acting on the app in front, with no screenshot and no Claude call (like typing a shortcut yourself).
        if let step = screenStep(t) { return step }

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

    // MARK: acting on the front app

    private static var lastStep: (args: String, reply: String, at: Date)?

    /// "scroll down", "next tab", "zoom in", "go back", "bold that", "undo", and "a bit more" to repeat the last one.
    private static func screenStep(_ t: String) -> Hit? {
        func keys(_ combo: String, _ reply: String) -> Hit { Hit(command: "mac.step", args: "press_keys|" + combo) { _ in reply } }
        if t.wholeMatch(of: #/(?:a )?(?:(?:little|bit|tiny bit) )?more|(?:a )?(?:little|bit) more|again|keep going|more please|once more|one more/#) != nil,
           let l = lastStep, Date().timeIntervalSince(l.at) < 15 {
            return Hit(command: "mac.step", args: l.args) { _ in l.reply }
        }
        // "click share", "press the export button", "tap library": tried on the front app's control list first
        if let m = t.wholeMatch(of: #/(?:click|press|tap|hit|push)(?: on)? (.{1,40})/#) {
            return Hit(command: "quick.click", args: String(m.output.1)) { $0 }
        }
        if let m = t.wholeMatch(of: #/(?:scroll|page|go) (down|up)(?: (?:a (?:bit|little)|a page|one page|the page))?/#) {
            let d = String(m.output.1)
            return Hit(command: "mac.step", args: "scroll|" + d) { _ in d == "up" ? "Up." : "Down." }
        }
        if t.wholeMatch(of: #/(?:go to (?:the )?)?next tab|(?:switch|move) to the next tab/#) != nil { return keys("ctrl+tab", "Next tab.") }
        if t.wholeMatch(of: #/(?:go to (?:the )?)?(?:previous|last) tab|(?:switch|move) to the previous tab|tab back/#) != nil { return keys("ctrl+shift+tab", "Previous tab.") }
        if t.wholeMatch(of: #/(?:open )?(?:a )?new tab/#) != nil { return keys("cmd+t", "New tab.") }
        if t.wholeMatch(of: #/reopen (?:the )?(?:last )?(?:closed )?tab/#) != nil { return keys("cmd+shift+t", "Reopened it.") }
        if t.wholeMatch(of: #/(?:go )?back(?: a page)?|previous page/#) != nil { return keys("cmd+[", "Back.") }
        if t.wholeMatch(of: #/(?:go )?forward(?: a page)?|next page/#) != nil { return keys("cmd+]", "Forward.") }
        if t.wholeMatch(of: #/(?:refresh|reload)(?: (?:the|this) page)?/#) != nil { return keys("cmd+r", "Reloaded.") }
        if t.wholeMatch(of: #/zoom in|make (?:it|this|the text) bigger|bigger text/#) != nil { return keys("cmd+=", "Zoomed in.") }
        if t.wholeMatch(of: #/zoom out|make (?:it|this|the text) smaller|smaller text/#) != nil { return keys("cmd+-", "Zoomed out.") }
        if t.wholeMatch(of: #/(?:reset (?:the )?zoom|actual size)/#) != nil { return keys("cmd+0", "Back to normal size.") }
        if let m = t.wholeMatch(of: #/(?:make )?(?:(?:the|this|that|it|the selection|the selected text) )?(bold|italic|italics|underlined?)(?: (?:the selection|this|that|it|the selected text))?/#) {
            let w = String(m.output.1)
            return w.hasPrefix("bold") ? keys("cmd+b", "Bold.") : w.hasPrefix("italic") ? keys("cmd+i", "Italic.") : keys("cmd+u", "Underlined.")
        }
        if t.wholeMatch(of: #/undo(?: that| it| this)?/#) != nil { return keys("cmd+z", "Undone.") }
        if t.wholeMatch(of: #/redo(?: that| it| this)?/#) != nil { return keys("cmd+shift+z", "Redone.") }
        if t.wholeMatch(of: #/select all|select everything/#) != nil { return keys("cmd+a", "Selected.") }
        if t.wholeMatch(of: #/copy(?: that| this| it| the selection)?/#) != nil { return keys("cmd+c", "Copied.") }
        if t.wholeMatch(of: #/paste(?: it| that| here)?/#) != nil { return keys("cmd+v", "Pasted.") }
        return nil
    }

    /// Runs a hit; returns the short reply to show and speak.
    /// Every word is a key name (with optional "press", "arrow", "and", "then", "N times"); nil if anything else is said.
    static func keySequence(_ t: String) -> [String]? {
        let names: [String: String] = ["left": "left", "right": "right", "up": "up", "down": "down", "enter": "return",
            "return": "return", "space": "space", "spacebar": "space", "tab": "tab", "escape": "escape", "esc": "escape",
            "backspace": "delete", "delete": "delete"]
        let counts: [String: Int] = ["once": 1, "twice": 2, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
            "eight": 8, "nine": 9, "ten": 10]
        let skip: Set<String> = ["press", "hit", "tap", "arrow", "key", "keys", "and", "then", "the", "go", "move", "times", "time"]
        let words = t.components(separatedBy: CharacterSet.letters.union(.decimalDigits).inverted).filter { !$0.isEmpty }
        guard !words.isEmpty, words.count <= 60 else { return nil }
        var out: [String] = []
        for w in words {
            if let k = names[w] { out.append(k); continue }
            if let n = counts[w] ?? Int(w), let last = out.last, (1...20).contains(n) { out += Array(repeating: last, count: n - 1); continue }
            if skip.contains(w) { continue }
            return nil
        }
        // a single "up"/"down" word alone is too easy to mishear; scrolling handles "go up/down"
        guard !out.isEmpty, out.count >= 2 || words.contains(where: { ["press", "hit", "tap"].contains($0) }) || ["return", "space", "escape", "tab"].contains(out[0]) else { return nil }
        return out
    }

    static func run(_ h: Hit) async -> String {
        if h.command == "mac.keys" {
            guard MacStep.canControlInput else { return "Notch isn't allowed to click and type yet. Turn it on in Privacy & Security, Accessibility." }
            let front = PersonalContext.visibleApp()
            let pid = (front?.bundleIdentifier != Bundle.main.bundleIdentifier) ? front?.processIdentifier : nil
            for k in h.args.split(separator: ",") {
                _ = MacStep.press(String(k), toPID: pid)
                try? await Task.sleep(nanoseconds: 45_000_000)
            }
            return ""
        }
        if h.command == "mac.step" {
            let parts = h.args.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2, let step = MacStep(["kind": parts[0], "value": parts[1]]) else { return "I couldn't do that." }
            guard MacStep.canControlInput else { return "Notch isn't allowed to click and type yet. Turn it on in Privacy & Security, Accessibility." }
            if let front = PersonalContext.visibleApp(), front.bundleIdentifier != Bundle.main.bundleIdentifier { MacStep.target = front }
            MacStep.keysInOrder = false
            let (msg, failed) = await step.perform(mapping: nil)
            if failed { return msg }
            let reply = h.reply("")
            lastStep = (h.args, reply, Date())
            return reply
        }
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
