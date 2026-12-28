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
        // "search for pizza ovens", "search wikipedia for tides" stays with Claude (a site is named)
        if let m = t.wholeMatch(of: #/(?:search|look) (?:for )?(.{1,80})/#), !t.hasPrefix("look at"), !t.hasPrefix("look into"),
           !String(m.output.1).contains(" on "), !String(m.output.1).contains(" in "), !String(m.output.1).contains(" for ") {
            return Hit(command: "mac.search", args: String(m.output.1)) { $0 }
        }
        // "find refund policy on this page", "find shipping": the app's own find bar
        if let m = t.wholeMatch(of: #/find (?:the (?:word|words|text) )?(.{1,40}?)(?: on (?:this|the) page| here)?/#),
           m.output.1.split(separator: " ").count <= 4,
           !["me", "out", "a", "an", "some", "how", "what", "where", "why", "who", "which", "my", "the best", "cheap"].contains(where: { m.output.1.hasPrefix($0 + " ") || m.output.1 == $0 }) {
            return Hit(command: "mac.find", args: String(m.output.1)) { $0 }
        }
        // "type hello world": typed where the cursor is, only if that is a text field (checked when it runs)
        if t.hasPrefix("type ") && t.count > 5 && t.count <= 300, let r = raw.range(of: "type ", options: .caseInsensitive) {
            var text = String(raw[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.hasSuffix(".") && !text.hasSuffix("..") { text.removeLast() }      // speech adds a full stop
            return Hit(command: "mac.type", args: text) { _ in "Typed." }
        }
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

        // websites: "open github.com", "go to news.ycombinator.com", "visit youtube"
        if let m = t.wholeMatch(of: #/(?:open|go to|visit|take me to) ((?:[a-z0-9-]+\.)+[a-z]{2,12}(?:/\S*)?)/#) {
            return Hit(command: "web.open", args: "https://" + String(m.output.1)) { _ in "Opening \(m.output.1)." }
        }
        // folders: "open downloads", "show my documents folder"
        if let m = t.wholeMatch(of: #/(?:open|show|go to) (?:my |the )?(downloads|documents|desktop|home|applications|(?:music|movies|pictures) folder)(?: folder)?/#) {
            let name = String(m.output.1).replacingOccurrences(of: " folder", with: "")
            return Hit(command: "folder.open", args: name) { _ in "Opening \(name.capitalized)." }
        }
        // wi-fi on or off
        if let m = t.wholeMatch(of: #/(?:turn |switch )?(on|off) (?:the )?wi-?fi|(?:turn |switch )?(?:the )?wi-?fi (on|off)|(enable|disable) (?:the )?wi-?fi/#) {
            let w = String(m.output.1 ?? m.output.2 ?? m.output.3 ?? "")
            let on = w == "on" || w == "enable"
            return Hit(command: "mac.wifi", args: on ? "on" : "off") { $0 }
        }
        // switch to an app that is open: "switch to slack", "go to figma"
        if let m = t.wholeMatch(of: #/(?:switch|go|change) (?:over )?to (?:the )?([a-z0-9 .\-]{2,40}?)(?: app| window)?/#),
           let app = runningApp(String(m.output.1)) {
            return Hit(command: "app.activate", args: "\(app.processIdentifier)") { _ in "\(app.localizedName ?? "Done")." }
        }

        // open an installed app by its exact name: "open safari", "launch final cut pro"
        if let m = t.firstMatch(of: #/^(?:open|launch|start) (?:the )?([a-z0-9 .\-]{2,40}?)(?: app)?$/#), let url = appURL(String(m.output.1)) {
            let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            return Hit(command: "app.open", args: url.path) { _ in "Opening \(name)." }
        }

        // one of the user's Shortcuts by its exact name: "run log water", "run the shortcut morning"
        if let m = t.firstMatch(of: #/^run (?:the |my )?(?:shortcut )?(.{2,50}?)(?: shortcut)?$/#), shortcutNames.contains(String(m.output.1)) {
            return Hit(command: "shortcut.run", args: String(m.output.1)) { $0 }
        }
        // popular sites by name when no app has that name: "open youtube"
        if let m = t.wholeMatch(of: #/(?:open|go to|visit) ([a-z ]{1,20})/#), let site = sites[String(m.output.1)] {
            return Hit(command: "web.open", args: site) { _ in "Opening \(m.output.1)." }
        }
        // A short command that may be the name of a menu item ("export as pdf", "show sidebar", "new folder"):
        // pressed only if one menu item has exactly that name (checked when it runs); else Claude.
        let words = t.split(separator: " ")
        let asks: Set<String> = ["what", "whats", "how", "why", "who", "when", "where", "which", "is", "are", "can", "do", "does",
                                 "should", "tell", "explain", "i", "my", "draw", "show me", "summarize", "write", "make", "give", "help"]
        if (1...5).contains(words.count), !t.contains("?"), let first = words.first,
           !asks.contains(String(first).replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")) {
            return Hit(command: "menu.item", args: t) { $0 }
        }
        return nil
    }

    static let sites: [String: String] = [
        "youtube": "https://www.youtube.com", "gmail": "https://mail.google.com", "github": "https://github.com",
        "google": "https://www.google.com", "x": "https://x.com", "twitter": "https://x.com", "linkedin": "https://www.linkedin.com",
        "reddit": "https://www.reddit.com", "wikipedia": "https://www.wikipedia.org", "hacker news": "https://news.ycombinator.com",
        "google docs": "https://docs.google.com", "google drive": "https://drive.google.com", "google maps": "https://maps.google.com",
        "chatgpt": "https://chatgpt.com", "claude": "https://claude.ai", "product hunt": "https://www.producthunt.com",
        "amazon": "https://www.amazon.com", "netflix": "https://www.netflix.com"
    ]

    private static func runningApp(_ name: String) -> NSRunningApplication? {
        let n = name.trimmingCharacters(in: .whitespaces)
        return NSWorkspace.shared.runningApplications.first {
            $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier && ($0.localizedName?.lowercased() == n)
        }
    }

    /// Commands that try on the Mac first and hand the ask to Claude when they can't do it clearly.
    static let tryFirst: Set<String> = ["quick.click", "menu.item", "mac.search", "mac.find", "mac.type"]

    /// Runs a try-first command. nil = not done (Claude takes the ask); the reply otherwise.
    static func attempt(_ h: Hit, allowedToLook: Bool) async -> String? {
        let front = PersonalContext.visibleApp()
        guard let app = front, app.bundleIdentifier != Bundle.main.bundleIdentifier else { return nil }
        switch h.command {
        case "quick.click":
            if let r = QuickClick.tryClick(h.args) { return r }
            if let r = await TextClick.tryClick(h.args, allowedToLook: allowedToLook) { return r }
            return await FastClicks.tryClick(h.args, allowedToLook: allowedToLook)      // only if the user switched it on
        case "menu.item":
            return QuickClick.tryMenu(h.args)
        case "mac.search", "mac.find", "mac.type":
            guard MacStep.canControlInput else { return nil }
            MacStep.target = app
            let pid = app.processIdentifier
            if h.command == "mac.type" {
                guard QuickClick.focusTakesText(app) else { return nil }
                MacStep.type(h.args)
                return "Typed."
            }
            if h.command == "mac.find" {
                _ = MacStep.press("cmd+f", toPID: pid)
                try? await Task.sleep(nanoseconds: 180_000_000)
                _ = MacStep.press("cmd+a", toPID: pid)
                MacStep.type(h.args)
                try? await Task.sleep(nanoseconds: 60_000_000)
                _ = MacStep.press("return", toPID: pid)
                return "Finding \(h.args)."
            }
            // search: the window's own search box, else the browser's address bar
            if let field = QuickClick.searchField(of: app), QuickClick.focus(field) {
                try? await Task.sleep(nanoseconds: 80_000_000)
            } else if browsers.contains(app.bundleIdentifier ?? "") {
                _ = MacStep.press("cmd+l", toPID: pid)
                try? await Task.sleep(nanoseconds: 150_000_000)
            } else { return nil }
            _ = MacStep.press("cmd+a", toPID: pid)
            MacStep.type(h.args)
            try? await Task.sleep(nanoseconds: 60_000_000)
            _ = MacStep.press("return", toPID: pid)
            return "Searching for \(h.args)."
        default:
            return nil
        }
    }

    static let browsers: Set<String> = ["com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser", "org.mozilla.firefox",
                                        "com.brave.Browser", "com.microsoft.edgemac", "com.operasoftware.Opera", "com.vivaldi.Vivaldi"]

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
        if t.wholeMatch(of: #/close (?:this |the )?tab/#) != nil { return keys("cmd+w", "Closed the tab.") }
        if t.wholeMatch(of: #/(?:open )?(?:a )?new window/#) != nil { return keys("cmd+n", "New window.") }
        if t.wholeMatch(of: #/minimi[sz]e(?: (?:this|the))?(?: window)?/#) != nil { return keys("cmd+m", "Minimized.") }
        if t.wholeMatch(of: #/(?:make (?:it|this) )?full ?screen|(?:enter|exit|leave) full ?screen/#) != nil { return keys("ctrl+cmd+f", "Full screen.") }
        if t.wholeMatch(of: #/(?:scroll|go|jump) (?:to )?(?:the )?(top|bottom)(?: of (?:the|this) page)?/#) != nil {
            return t.contains("top") ? keys("cmd+up", "Top.") : keys("cmd+down", "Bottom.")
        }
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
            if msg.hasPrefix("NOT DONE") { return "The page didn't move. It may already be at the end." }
            let reply = h.reply("")
            lastStep = (h.args, reply, Date())
            return reply
        }
        if h.command == "web.open", let url = URL(string: h.args) {
            return NSWorkspace.shared.open(url) ? h.reply("") : "I couldn't open that."
        }
        if h.command == "folder.open" {
            let fm = FileManager.default
            let url: URL? = switch h.args {
            case "home": fm.homeDirectoryForCurrentUser
            case "applications": URL(fileURLWithPath: "/Applications")
            case "downloads": fm.urls(for: .downloadsDirectory, in: .userDomainMask).first
            case "documents": fm.urls(for: .documentDirectory, in: .userDomainMask).first
            case "desktop": fm.urls(for: .desktopDirectory, in: .userDomainMask).first
            case "music": fm.urls(for: .musicDirectory, in: .userDomainMask).first
            case "movies": fm.urls(for: .moviesDirectory, in: .userDomainMask).first
            case "pictures": fm.urls(for: .picturesDirectory, in: .userDomainMask).first
            default: nil
            }
            guard let url else { return "I couldn't find that folder." }
            return NSWorkspace.shared.open(url) ? h.reply("") : "I couldn't open that folder."
        }
        if h.command == "app.activate", let pid = pid_t(h.args), let app = NSRunningApplication(processIdentifier: pid) {
            return app.activate() ? h.reply("") : "I couldn't switch to it."
        }
        if h.command == "mac.wifi" { return await wifi(on: h.args == "on") }
        if h.command == "app.open" {
            let ok = await withCheckedContinuation { c in
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: h.args), configuration: NSWorkspace.OpenConfiguration()) { _, e in c.resume(returning: e == nil) }
            }
            return ok ? h.reply("") : "I couldn't open that."
        }
        return h.reply(await ModuleCenter.shared.run(h.command, args: h.args))
    }

    /// Wi-Fi power with macOS's own networksetup (no admin rights needed for this).
    static func wifi(on: Bool) async -> String {
        await Task.detached { () -> String in
            func run(_ args: [String]) -> (Int32, String) {
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup"); p.arguments = args
                let o = Pipe(); p.standardOutput = o; p.standardError = o
                guard (try? p.run()) != nil else { return (-1, "") }
                let s = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                p.waitUntilExit(); return (p.terminationStatus, s)
            }
            let ports = run(["-listallhardwareports"]).1.components(separatedBy: "\n")
            guard let i = ports.firstIndex(where: { $0.contains("Wi-Fi") || $0.contains("AirPort") }), i + 1 < ports.count,
                  let dev = ports[i + 1].components(separatedBy: "Device: ").last?.trimmingCharacters(in: .whitespaces), !dev.isEmpty
            else { return "This Mac has no Wi-Fi." }
            let (code, out) = run(["-setairportpower", dev, on ? "on" : "off"])
            return code == 0 && !out.lowercased().contains("error") ? (on ? "Wi-Fi is on." : "Wi-Fi is off.") : "macOS didn't let me change Wi-Fi."
        }.value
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
