//
//  AgentBridge.swift
//  Other agents use Notch: Hermes, Claude Code, Codex, Cursor or anything that speaks MCP (the Model Context
//  Protocol) can ask Notch to look at the front window, click, type, press keys, run an instant command, show a
//  message in the notch, or ask the user a yes/no question there.
//
//  How: the agent starts `Notch --mcp` (Notch's own binary, no second app). That process speaks MCP on
//  stdin/stdout and passes each call to the running Notch over a private socket only this user can open
//  (Application Support/Notch/agent.sock, mode 0600), the same pattern as the Claude Code approvals hook.
//
//  The user stays in charge:
//   - The first time an agent wants to read or act in an app, the notch asks: Allow (for this app, until Notch
//     quits) or Not now. Reading the screen counts, because what an agent reads goes wherever the agent sends it.
//   - A click on something risky (send, pay, delete, post...) always asks, every time. So do Return in a text
//     field, typing several lines, running a Shortcut and changing Wi-Fi.
//   - The app is checked again after every card: if the user switched apps meanwhile, nothing is done.
//   - The agent's name is what the agent calls itself; the socket is open to this user's own programs only.
//   - Off limits whatever is allowed: private apps, terminals, System Settings, password managers, Notch itself.
//   - The switch "Let other agents use Notch" (Settings) turns all of it off.
//  Our own design.
//

import AppKit
import SwiftUI

// MARK: - the tools (one list for both sides)

enum AgentTools {
    static let list: [[String: Any]] = [
        tool("notch_status", "What is on screen now: the front app, its window title, and whether Notch may read or act there. Call this first.", [:], []),
        tool("notch_look", "The front window's controls (buttons, fields, links, tabs) with their names, its menu items, and the text on screen. The user is asked once per app before an agent may read it.",
             ["text": ["type": "boolean", "description": "Also read the words on screen (default true)."]], []),
        tool("notch_click", "Click a control by its name or visible words, e.g. 'Sign in', 'Export as PDF…'. Tries the Accessibility list, then menu items, then words read on screen. Risky ones (send, pay, delete…) ask the user every time.",
             ["target": ["type": "string", "description": "The name or words of what to click."]], ["target"]),
        tool("notch_type", "Type text where the cursor is (must be a text field), or into the window's search box with into='search' (then press Return yourself with notch_keys if needed).",
             ["text": ["type": "string"], "into": ["type": "string", "enum": ["focus", "search"], "description": "default focus"]], ["text"]),
        tool("notch_keys", "Press keys in the front app: a shortcut like 'cmd+f', 'cmd+shift+t', or a sequence like 'down,down,return'.",
             ["keys": ["type": "string"]], ["keys"]),
        tool("notch_do", "Run one of Notch's instant commands in plain words, done on the Mac with no model: 'scroll down', 'next tab', 'search for pizza ovens', 'find refund policy', 'open github.com', 'open downloads', 'set a timer for 10 minutes', 'next song', 'switch to Slack'.",
             ["command": ["type": "string"]], ["command"]),
        tool("notch_notify", "Show a short message under the notch (and speak it if the user has voice on). For progress or results the user should see.",
             ["message": ["type": "string"]], ["message"]),
        tool("notch_confirm", "Ask the user a yes/no question in the notch and wait up to 60 s. Returns 'yes' or 'no' (no answer = 'no').",
             ["question": ["type": "string"], "detail": ["type": "string"]], ["question"]),
    ]

    private static func tool(_ name: String, _ desc: String, _ props: [String: Any], _ required: [String]) -> [String: Any] {
        ["name": name, "description": desc, "inputSchema": ["type": "object", "properties": props, "required": required]]
    }
}

// MARK: - Notch side: the socket and the tool handlers

@MainActor
final class AgentBridge {
    static let shared = AgentBridge()
    private var listenFD: Int32 = -1
    /// "agent|bundle id" pairs the user allowed, until Notch quits.
    private var allowed: Set<String> = []

    static var enabled: Bool { UserDefaults.standard.object(forKey: "agentBridge") as? Bool ?? true }

    static var socketPath: String {
        if let p = ProcessInfo.processInfo.environment["NOTCH_AGENT_SOCK"] { return p }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Notch/agent.sock").path
    }

    static let offLimits: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty", "io.alacritty", "com.apple.systempreferences", "com.apple.Settings", "com.apple.keychainaccess",
        "com.apple.Passwords", "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop", "com.dashlane.dashlanephonefinal",
        "org.keepassxc.keepassxc"]

    func start() {
        // test copies never take the real socket; they use NOTCH_AGENT_SOCK
        if AppDelegate.devRun && ProcessInfo.processInfo.environment["NOTCH_AGENT_SOCK"] == nil { return }
        listen()
    }

    // MARK: handling one call

    func handle(_ req: [String: Any]) async -> [String: Any] {
        guard Self.enabled else { return err("The user has turned off 'Let other agents use Notch' in Notch's settings.") }
        let tool = req["tool"] as? String ?? ""
        let args = req["args"] as? [String: Any] ?? [:]
        let agent = ((req["agent"] as? String) ?? "An agent").trimmingCharacters(in: .whitespaces)
        let name = agent.isEmpty ? "An agent" : String(agent.prefix(40))
        func s(_ k: String) -> String { (args[k] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

        switch tool {
        case "notch_notify":
            let m = s("message"); guard !m.isEmpty else { return err("message is empty") }
            guard let a = Agent.current else { return err("Notch isn't ready yet.") }
            a.lines.append(ChatLine(role: .assistant, text: "\(name): \(String(m.prefix(600)))"))
            if a.voiceOn { a.narrator.speak(String(m.prefix(300))) }
            return ok("Shown in the notch.")

        case "notch_confirm":
            let q = s("question"); guard !q.isEmpty else { return err("question is empty") }
            let yes = await ask(title: "\(name) asks: \(String(q.prefix(160)))", detail: String(s("detail").prefix(400)))
            return ok(yes ? "yes" : "no")

        case "notch_status":
            guard let app = front() else { return ok("Front app: none (Notch itself or nothing).") }
            let id = app.bundleIdentifier ?? ""
            let state = blocked(app).map { "off limits (\($0))" } ?? (allowed.contains("\(name)|\(id)") ? "allowed for \(name)" : "not yet allowed (the user is asked on first use)")
            return ok("Front app: \(app.localizedName ?? id) (\(id))\nWindow: \(windowTitle(app) ?? "-")\nAgent access here: \(state)\nNotch can control input: \(MacStep.canControlInput)")

        case "notch_look", "notch_click", "notch_type", "notch_keys", "notch_do":
            guard let app = front() else { return err("No app is in front (only Notch itself).") }
            if let why = blocked(app) { return err("Notch won't let agents use \(app.localizedName ?? "this app"): \(why).") }
            guard MacStep.canControlInput || tool == "notch_look" else { return err("Notch doesn't have Accessibility permission yet.") }
            let key = "\(name)|\(app.bundleIdentifier ?? "")"
            if !allowed.contains(key) {
                let what: String = switch tool {
                case "notch_look": "read what's on screen"
                case "notch_click": "click \"\(s("target").prefix(60))\""
                case "notch_type": "type \"\(s("text").prefix(60))\""
                case "notch_keys": "press \(s("keys").prefix(40))"
                default: "\(s("command").prefix(60))"
                }
                guard await ask(title: "\(name) wants to use \(app.localizedName ?? "this app")",
                                detail: "First step: \(what). Allow lets \(name) read and act in this app until Notch quits. Risky clicks still ask each time.") else {
                    return err("The user said not now.")
                }
                allowed.insert(key)
            }
            if let why = await extraConfirm(tool, args, app, name) { return err(why) }
            // The user may have switched apps while a card was open: never act in an app that wasn't approved.
            guard await settledFront(app) else { return err("The front app changed, so nothing was done. Call notch_status and try again.") }
            return await act(tool, args, app, name)

        default:
            return err("Unknown tool \(tool).")
        }
    }

    /// Steps that can send, submit or change the Mac ask every time, whatever is allowed. nil = go ahead.
    private func extraConfirm(_ tool: String, _ args: [String: Any], _ app: NSRunningApplication, _ name: String) async -> String? {
        let place = app.localizedName ?? "this app"
        var title: String?, detail = ""
        switch tool {
        case "notch_keys":
            let combos = Self.combos(args["keys"] as? String ?? "")
            if combos.contains(where: { $0.contains("q") && $0.contains("cmd") }) || combos.contains(where: { $0.contains("escape") && $0.contains("cmd") }) {
                return "Quitting apps and logging out aren't allowed."
            }
            let submits = combos.contains { $0.contains("return") && ($0.count > 1 || QuickClick.focusTakesText(app)) }
            let deletes = combos.contains { $0.contains("delete") && $0.contains("cmd") }
            if submits || deletes {
                title = "\(name) wants to press \((args["keys"] as? String ?? "").prefix(40)) in \(place)"
                detail = submits ? "Return can send or submit what is typed." : "This can delete things."
            }
        case "notch_type":
            let text = args["text"] as? String ?? ""
            if text.contains(where: \.isNewline) {
                title = "\(name) wants to type several lines in \(place)"
                detail = "A new line can send the message in some apps. Text: \(text.prefix(200))"
            }
        case "notch_do":
            let c = args["command"] as? String ?? ""
            guard let h = Instant.match(c) else { return nil }
            if h.command == "mac.keys" { return await extraConfirm("notch_keys", ["keys": h.args], app, name) }
            if ["shortcut.run", "mac.wifi"].contains(h.command) {
                title = "\(name) wants to: \(c.prefix(60))"
                detail = h.command == "mac.wifi" ? "This changes your Mac's connection." : "This runs one of your Shortcuts."
            }
        default: break
        }
        guard let title else { return nil }
        return await ask(title: title, detail: detail) ? nil : "The user said no."
    }

    /// "Command+Shift+Q, enter" -> [{cmd, shift, q}, {return}]: one spelling for each key, so the checks can't be dodged.
    static func combos(_ keys: String) -> [Set<String>] {
        let same = ["command": "cmd", "⌘": "cmd", "enter": "return", "↩": "return", "esc": "escape", "backspace": "delete", "⌫": "delete",
                    "option": "opt", "alt": "opt", "⌥": "opt", "control": "ctrl", "⌃": "ctrl", "⇧": "shift"]
        return keys.lowercased().split(separator: ",").map { c in
            Set(c.split(separator: "+").map { let k = $0.trimmingCharacters(in: .whitespaces); return same[k] ?? k })
        }
    }

    /// True when the approved app is in front (a moment is given for focus to come back from the notch).
    private func settledFront(_ app: NSRunningApplication) async -> Bool {
        for _ in 0..<5 {
            if front()?.processIdentifier == app.processIdentifier { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }

    private func act(_ tool: String, _ args: [String: Any], _ app: NSRunningApplication, _ name: String) async -> [String: Any] {
        func s(_ k: String) -> String { (args[k] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        MacStep.target = app
        let pid = app.processIdentifier
        switch tool {
        case "notch_look":
            var out = "App: \(app.localizedName ?? "") — window: \(windowTitle(app) ?? "-")\n\nControls:\n"
            let controls = QuickClick.controls(of: app, budget: 0.25, limit: 4000)
            var seen = Set<String>()
            for c in controls where seen.insert(c.label + c.role).inserted {
                out += "- \(c.label) [\(c.role.replacingOccurrences(of: "AX", with: ""))]\n"
                if seen.count >= 150 { out += "- …\n"; break }
            }
            let menus = QuickClick.menuItems(of: app, keepStale: true)
            out += "\nMenu items (\(menus.count)): " + menus.prefix(120).map(\.path).joined(separator: "; ") + "\n"
            if (args["text"] as? Bool) != false, let (png, _, _) = await TextClick.captureFrontWindow(app),
               let lines = await ScreenText.wordsViaHelper(png, cap: 4) {
                out += "\nText on screen:\n" + lines.prefix(200).map(\.text).joined(separator: "\n")
            }
            return ok(String(out.prefix(24_000)))

        case "notch_click":
            let t = s("target"); guard !t.isEmpty else { return err("target is empty") }
            let risky = QuickClick.risky.contains { t.lowercased().contains($0) }
            if risky, !(await ask(title: "\(name) wants to click \"\(t.prefix(60))\" in \(app.localizedName ?? "this app")", detail: "This looks like it sends, pays, deletes or posts something.")) {
                return err("The user said no.")
            }
            guard await settledFront(app) else { return err("The front app changed, so nothing was clicked.") }
            if let r = QuickClick.tryClick(t, allowRisky: risky) { return ok(r) }
            if let r = await TextClick.tryClick(t, allowedToLook: true, allowRisky: risky) { return ok(r) }
            if !risky, let r = await FastClicks.tryClick(t, allowedToLook: true) { return ok(r) }
            return err("No clear match for \"\(t)\". Call notch_look to see the names on screen.")

        case "notch_type":
            let text = args["text"] as? String ?? ""
            guard !text.isEmpty, text.count <= 5000 else { return err("text is empty or too long") }
            if s("into") == "search" {
                guard let f = QuickClick.searchField(of: app), QuickClick.focus(f) else { return err("No search box found in this window.") }
                try? await Task.sleep(nanoseconds: 80_000_000)
                _ = MacStep.press("cmd+a", toPID: pid)
            } else if !QuickClick.focusTakesText(app) {
                return err("The cursor isn't in a text field. Click one first (notch_click).")
            }
            MacStep.type(text)
            return ok("Typed \(text.count) characters.")

        case "notch_keys":
            let k = s("keys").lowercased(); guard !k.isEmpty, k.count <= 200 else { return err("keys is empty") }
            for part in k.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !part.isEmpty {
                guard MacStep.press(part, toPID: pid) else { return err("Unknown key '\(part)'. Keys before it were pressed.") }
                try? await Task.sleep(nanoseconds: 45_000_000)
            }
            return ok("Pressed \(k).")

        case "notch_do":
            let c = s("command")
            guard let h = Instant.match(c) else { return err("Not one of Notch's instant commands. Use notch_click, notch_type or notch_keys.") }
            if Instant.tryFirst.contains(h.command) {
                return await Instant.attempt(h, allowedToLook: true).map(ok) ?? err("Couldn't do \"\(c)\" clearly here.")
            }
            let r = await Instant.run(h)
            return ok(r.isEmpty ? "Done." : r)

        default:
            return err("Unknown tool \(tool).")
        }
    }

    // MARK: helpers

    private func front() -> NSRunningApplication? {
        guard let a = PersonalContext.visibleApp(), a.bundleIdentifier != Bundle.main.bundleIdentifier else { return nil }
        return a
    }

    private func blocked(_ app: NSRunningApplication) -> String? {
        if Privacy.isPrivate(app) { return "the user marked it private" }
        if Self.offLimits.contains(app.bundleIdentifier ?? "") { return "terminals, System Settings and password apps are off limits" }
        return nil
    }

    private func windowTitle(_ app: NSRunningApplication) -> String? {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        var w: AnyObject?, t: AnyObject?
        guard AXUIElementCopyAttributeValue(root, kAXFocusedWindowAttribute as CFString, &w) == .success, let win = w,
              AXUIElementCopyAttributeValue(win as! AXUIElement, kAXTitleAttribute as CFString, &t) == .success else { return nil }
        return t as? String
    }

    /// The notch's approval card. One question at a time; if one is already showing, this one is "no".
    private func ask(title: String, detail: String) async -> Bool {
        guard let a = Agent.current, a.approval == nil else { return false }
        if ProcessInfo.processInfo.environment["NOTCH_AGENT_AUTO_ALLOW"] == "1" && AppDelegate.devRun { return true }   // tests only
        return await withCheckedContinuation { cont in
            let card = PendingApproval(title: title, detail: detail, continuation: cont, expires: Date().addingTimeInterval(60))
            a.approval = card
            Task { @MainActor [weak a] in                    // silence is a no: never act on it, never hang the agent
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                if let a, a.approval?.id == card.id { a.resolveApproval(false) }
            }
        }
    }

    private func ok(_ t: String) -> [String: Any] { ["text": t, "isError": false] }
    private func err(_ t: String) -> [String: Any] { ["text": t, "isError": true] }

    // MARK: socket (one reader per connection; nothing runs while idle)

    private func listen() {
        let path = Self.socketPath
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var addr = sockaddr_un(); addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { close(fd); return }
        withUnsafeMutableBytes(of: &addr.sun_path) { p in for (i, b) in bytes.enumerated() { p[i] = b } }
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard bound == 0, Darwin.listen(fd, 8) == 0 else { close(fd); return }
        chmod(path, 0o600)                                   // only this user
        listenFD = fd
        Thread.detachNewThread {
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { if errno == EINTR { continue } else { return } }
                DispatchQueue.global(qos: .userInitiated).async {
                    guard let req = AgentWire.readJSON(c) else { close(c); return }
                    Task { @MainActor in
                        let res = await AgentBridge.shared.handle(req)
                        AgentWire.writeJSON(c, res)
                        close(c)
                    }
                }
            }
        }
    }
}

// MARK: - wire helpers (both sides)

nonisolated enum AgentWire {
    /// One JSON object per connection, ended by a newline.
    static func readJSON(_ c: Int32, timeout: Int = 10) -> [String: Any]? {
        var tv = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var buf = Data(); var chunk = [UInt8](repeating: 0, count: 65536)
        while buf.count < 4_000_000 {
            let n = recv(c, &chunk, chunk.count, 0)
            if n <= 0 { break }
            buf.append(contentsOf: chunk[0..<n])
            if buf.last == 0x0A, let j = try? JSONSerialization.jsonObject(with: buf) as? [String: Any] { return j }
        }
        return (try? JSONSerialization.jsonObject(with: buf)) as? [String: Any]
    }

    static func writeJSON(_ c: Int32, _ obj: [String: Any]) {
        guard var d = try? JSONSerialization.data(withJSONObject: obj) else { return }
        d.append(0x0A)
        d.withUnsafeBytes { p in
            var off = 0
            while off < d.count { let n = write(c, p.baseAddress! + off, d.count - off); if n <= 0 { break }; off += n }
        }
    }
}

// MARK: - MCP side (runs as `Notch --mcp`, started by the agent, before any app code)

enum AgentMCPServer {
    static func run() -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        var clientName = "An agent"
        while let line = readLine(strippingNewline: true) {
            guard !line.isEmpty, let d = line.data(using: .utf8),
                  let msg = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
            let id = msg["id"]
            let method = msg["method"] as? String ?? ""
            let params = msg["params"] as? [String: Any] ?? [:]
            if id == nil { continue }                     // notifications (initialized, cancelled): nothing to answer
            switch method {
            case "initialize":
                if let ci = params["clientInfo"] as? [String: Any], let n = ci["name"] as? String, !n.isEmpty { clientName = pretty(n) }
                let v = params["protocolVersion"] as? String ?? "2025-06-18"
                reply(id, ["protocolVersion": v, "capabilities": ["tools": ["listChanged": false]],
                           "serverInfo": ["name": "notch", "title": "Notch", "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"],
                           "instructions": "Notch is the user's Mac assistant in the notch. Use notch_status first, notch_look to see names, then notch_click / notch_type / notch_keys / notch_do. The user approves each app once; risky clicks ask every time. Use notch_notify for results and notch_confirm before anything the user should decide."])
            case "ping":
                reply(id, [:])
            case "tools/list":
                reply(id, ["tools": AgentTools.list])
            case "tools/call":
                let name = params["name"] as? String ?? ""
                let args = params["arguments"] as? [String: Any] ?? [:]
                let res = call(["tool": name, "args": args, "agent": clientName])
                let text = res?["text"] as? String ?? "Notch isn't running. Open Notch (it lives in the notch), then try again."
                let isErr = res == nil || (res?["isError"] as? Bool ?? true)
                reply(id, ["content": [["type": "text", "text": text]], "isError": isErr])
            default:
                write(["jsonrpc": "2.0", "id": id!, "error": ["code": -32601, "message": "Method not found: \(method)"]])
            }
        }
        exit(0)
    }

    /// "hermes-agent" -> "Hermes Agent", "claude-code" -> "Claude Code"
    private static func pretty(_ n: String) -> String {
        n.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
            .split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    private static func call(_ req: [String: Any]) -> [String: Any]? {
        let path = ProcessInfo.processInfo.environment["NOTCH_AGENT_SOCK"] ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Notch/agent.sock").path
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var addr = sockaddr_un(); addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { p in for (i, b) in bytes.enumerated() { p[i] = b } }
        let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard ok == 0 else { return nil }
        AgentWire.writeJSON(fd, req)
        return AgentWire.readJSON(fd, timeout: 150)          // a question to the user may wait up to 60 s
    }

    private static func reply(_ id: Any?, _ result: [String: Any]) { write(["jsonrpc": "2.0", "id": id!, "result": result]) }
    private static func write(_ obj: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: d, encoding: .utf8) else { return }
        print(s); fflush(stdout)
    }
}

// MARK: - Settings row

struct AgentBridgeSettings: View {
    @State private var on = AgentBridge.enabled
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Let other agents use Notch", isOn: Binding(get: { on }, set: { v in
                UserDefaults.standard.set(v, forKey: "agentBridge"); on = v
            }))
            Text("Hermes, Claude Code, Codex or any MCP agent can look, click and type through Notch, show you messages and ask you questions here. You allow each agent once per app; risky clicks ask every time. Add it to an agent with: \(Bundle.main.executablePath ?? "/Applications/Notch.app/Contents/MacOS/Notch") --mcp")
                .font(.notch(11)).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }
}
