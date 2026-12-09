//
//  ClaudeApprovals.swift
//  Approve Claude Code from the notch. When any Claude Code session on this Mac wants to run a command or edit a
//  file, the question slides out under the notch: which project, what exactly (the command, or the file and the
//  change), and Allow · Always · Deny. The terminal still asks too, and whichever answer comes first wins; if the
//  user answers in the terminal, the card disappears by itself (Claude Code ends the hook, the socket closes).
//
//  How: a PermissionRequest hook in ~/.claude/settings.json runs Notch's own binary with --claude-hook (no app
//  starts; it only passes the request to the running Notch over a private socket and waits for the answer). If
//  Notch isn't running, the hook says nothing and Claude Code asks in the terminal as usual.
//  The hook is only added when the user switches it on (Settings or "approve Claude from the notch"), the old
//  settings file is backed up first, only Notch's own entry is ever added or removed, and the result is re-read
//  to make sure the file is still valid. Silent: no voice. Our own design.
//

import AppKit
import SwiftUI

struct ClaudeAsk: Identifiable {
    let id = UUID()
    let fd: Int32
    let project: String
    let tool: String
    let detail: String            // the literal command, or file + change preview
    let suggestions: Any?         // permission_suggestions, passed back for "Always"
    let received = Date()
}

@MainActor
final class ClaudeApprovalsModule: NotchModule {
    static weak var shared: ClaudeApprovalsModule?
    let id = "claudeapprovals"
    let title = "Claude approvals"
    let symbol = "hand.raised"
    @Published private(set) var pending: [ClaudeAsk] = []
    @Published private(set) var decidedToday = 0
    private var listenFD: Int32 = -1

    init() { Self.shared = self }

    var livePriority: Int { pending.isEmpty ? 0 : 40 }
    var compactLeading: AnyView? {
        pending.isEmpty ? nil : AnyView(Image(systemName: "hand.raised.fill").font(.system(size: 11, weight: .semibold))
            .foregroundStyle(NotchStyle.amber))
    }
    var compactTrailing: AnyView? {
        pending.first.map { AnyView(NotchStyle.countBadge(pending.count, NotchStyle.amber).help($0.project)) }
    }
    var card: AnyView? { nil }
    var quiet: Bool { true }

    static var socketPath: String {
        if let p = ProcessInfo.processInfo.environment["NOTCH_APPROVAL_SOCK"] { return p }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Notch/claude.sock").path
    }

    func start() {
        // test copies never take the real socket; they use NOTCH_APPROVAL_SOCK
        if AppDelegate.devRun && ProcessInfo.processInfo.environment["NOTCH_APPROVAL_SOCK"] == nil { return }
        listen()
    }

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "claude.approvals", help: "Approve Claude Code permission questions from the notch. args: on | off | status. 'on' adds Notch's hook to ~/.claude/settings.json (backed up first).") { a in
                let w = a.lowercased()
                if w.contains("off") { return ClaudeHook.remove() }
                if w.contains("on") { return ClaudeHook.install() }
                return ClaudeHook.installed ? "On: Claude Code asks come to the notch (the terminal still asks too)." : "Off."
            },
        ]
    }

    // MARK: decisions

    func decide(_ a: ClaudeAsk, _ choice: AskCard.Answer) {
        var decision: [String: Any]
        switch choice {
        case .once: decision = ["behavior": "allow"]
        case .always:
            decision = ["behavior": "allow"]
            if let s = a.suggestions as? [Any], !s.isEmpty { decision["updatedPermissions"] = s }
        case .no: decision = ["behavior": "deny", "message": "The user said no from the Notch."]
        }
        let out: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]]
        if let d = try? JSONSerialization.data(withJSONObject: out) {
            d.withUnsafeBytes { _ = Darwin.write(a.fd, $0.baseAddress, d.count) }
        }
        Self.log("decided \(choice)")
        shutdown(a.fd, SHUT_RDWR)                 // the watcher wakes, sees the close and releases the socket
        pending.removeAll { $0.id == a.id }
        decidedToday += 1
        ApprovalPanel.shared.refresh(self)
    }

    /// The hook went away (answered in the terminal, or Claude Code stopped): drop the card.
    private func dropped(_ id: UUID, fd: Int32) {
        close(fd)                                 // only the watcher closes, so a reused fd number can't be hit
        guard pending.contains(where: { $0.id == id }) else { return }
        Self.log("dropped: answered elsewhere")
        pending.removeAll { $0.id == id }
        ApprovalPanel.shared.refresh(self)
    }

    private func received(_ j: [String: Any], fd: Int32) {
        guard (j["hook_event_name"] as? String) == "PermissionRequest" else { close(fd); return }
        let cwd = j["cwd"] as? String ?? ""
        let tool = j["tool_name"] as? String ?? "a tool"
        let input = j["tool_input"] as? [String: Any] ?? [:]
        let a = ClaudeAsk(fd: fd, project: URL(fileURLWithPath: cwd).lastPathComponent, tool: tool,
                          detail: Self.short(Self.describe(tool, input), cwd: cwd), suggestions: j["permission_suggestions"])
        pending.append(a)
        Self.log("received \(tool) in \(a.project): \(a.detail.prefix(60))")
        watchClose(a.id, fd: fd)
        ApprovalPanel.shared.refresh(self)
        if let auto = ProcessInfo.processInfo.environment["NOTCH_APPROVAL_AUTO"], AppDelegate.devRun {
            // test copies: render the card, then answer by themselves
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if let dir = ProcessInfo.processInfo.environment["NOTCH_APPROVAL_SNAP"] { ApprovalPanel.shared.snapshot(to: dir + "/approval.png") }
                self.decide(a, auto == "deny" ? .no : .once)
            }
        }
    }

    static func log(_ t: String) {
        if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" || AppDelegate.devRun { print("APPROVAL " + t); fflush(stdout) }
    }

    /// Paths inside the project read as ./file, the home folder as ~.
    static func short(_ s: String, cwd: String) -> String {
        var t = s
        if !cwd.isEmpty { t = t.replacingOccurrences(of: cwd + "/", with: "./") }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return t.replacingOccurrences(of: home + "/", with: "~/")
    }

    static func describe(_ tool: String, _ i: [String: Any]) -> String {
        if let c = i["command"] as? String { return c }
        let path = (i["file_path"] as? String ?? i["path"] as? String ?? i["notebook_path"] as? String).map { ($0 as NSString).abbreviatingWithTildeInPath }
        if let old = i["old_string"] as? String, let new = i["new_string"] as? String {
            return "\(path ?? "a file")\n− \(old.prefix(160))\n+ \(new.prefix(160))"
        }
        if let content = i["content"] as? String { return "\(path ?? "a file") (new, \(content.split(separator: "\n").count) lines)\n\(content.prefix(220))" }
        if let u = i["url"] as? String { return u }
        if let path { return path }
        let flat = (try? JSONSerialization.data(withJSONObject: i)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return String(flat.prefix(300))
    }

    // MARK: socket (one small background reader per request; nothing runs while idle)

    private func listen() {
        let path = Self.socketPath
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var addr = sockaddr_un(); addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { close(fd); return }
        withUnsafeMutableBytes(of: &addr.sun_path) { p in for (i, b) in bytes.enumerated() { p[i] = b } }
        let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard ok == 0, Darwin.listen(fd, 8) == 0 else { close(fd); return }
        chmod(path, 0o600)                                  // only this user can ask
        listenFD = fd
        Thread.detachNewThread { [weak self] in
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { if errno == EINTR { continue } else { return } }
                Self.readRequest(c) { j in
                    DispatchQueue.main.async { MainActor.assumeIsolated { if let j { self?.received(j, fd: c) } else { close(c) } } }
                }
            }
        }
    }

    nonisolated private static func readRequest(_ c: Int32, done: @escaping ([String: Any]?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var buf = Data(); var chunk = [UInt8](repeating: 0, count: 65536)
            var tv = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            while buf.count < 2_000_000 {
                let n = recv(c, &chunk, chunk.count, 0)
                if n <= 0 { break }
                buf.append(contentsOf: chunk[0..<n])
                if let j = try? JSONSerialization.jsonObject(with: buf) as? [String: Any] { done(j); return }
            }
            done((try? JSONSerialization.jsonObject(with: buf)) as? [String: Any])
        }
    }

    /// nc keeps its side open while it waits; when Claude Code ends the hook, the read returns 0.
    private func watchClose(_ id: UUID, fd: Int32) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var tv = timeval(tv_sec: 0, tv_usec: 0)                  // block until data or close
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var b: UInt8 = 0
            while true {
                let n = recv(fd, &b, 1, MSG_PEEK)
                if n == 0 || (n < 0 && errno != EINTR) { break }
                if n > 0 { _ = recv(fd, &b, 1, 0) }                 // stray bytes: ignore
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.dropped(id, fd: fd) } }
        }
    }
}

// MARK: - the hook in ~/.claude/settings.json

@MainActor
enum ClaudeHook {
    static let marker = "--claude-hook"
    static var command: String { "\"\(Bundle.main.executablePath ?? "/Applications/Notch.app/Contents/MacOS/Notch")\" \(marker)" }
    private static var file: URL {
        if let t = ProcessInfo.processInfo.environment["NOTCH_CLAUDE_SETTINGS"] { return URL(fileURLWithPath: t) }   // tests only
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }

    static var installed: Bool {
        guard let d = try? Data(contentsOf: file), let s = String(data: d, encoding: .utf8) else { return false }
        return s.contains(marker)
    }

    static func install() -> String {
        if installed { return "Already on." }
        var root: [String: Any] = [:]
        if let d = try? Data(contentsOf: file) {
            guard let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else {
                return "Your Claude Code settings file isn't valid JSON, so I left it alone."
            }
            root = j
            backup(d)
        }
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        var list = hooks["PermissionRequest"] as? [Any] ?? []
        list.append(["matcher": "*", "hooks": [["type": "command", "command": command, "timeout": 600]]])
        hooks["PermissionRequest"] = list
        root["hooks"] = hooks
        return write(root) ? "On. Claude Code asks will come to the notch too; the terminal still works as before." : "Couldn't update the settings file; nothing changed."
    }

    static func remove() -> String {
        guard let d = try? Data(contentsOf: file), var root = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return "Off." }
        guard var hooks = root["hooks"] as? [String: Any], let list = hooks["PermissionRequest"] as? [Any] else { return "Off." }
        backup(d)
        let kept = list.filter { entry in
            let s = (try? JSONSerialization.data(withJSONObject: entry)).map { String(decoding: $0, as: UTF8.self) } ?? ""
            return !s.contains(marker)
        }
        if kept.isEmpty { hooks.removeValue(forKey: "PermissionRequest") } else { hooks["PermissionRequest"] = kept }
        if hooks.isEmpty { root.removeValue(forKey: "hooks") } else { root["hooks"] = hooks }
        return write(root) ? "Off. Claude Code asks only in the terminal again." : "Couldn't update the settings file."
    }

    private static func backup(_ d: Data) {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Notch/backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? d.write(to: dir.appendingPathComponent("claude-settings-\(Int(Date().timeIntervalSince1970)).json"))
    }

    private static func write(_ root: [String: Any]) -> Bool {
        guard let d = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              (try? JSONSerialization.jsonObject(with: d)) != nil else { return false }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? d.write(to: file, options: .atomic)) != nil
    }
}

// MARK: - the card under the notch

@MainActor
final class ApprovalPanel {
    static let shared = ApprovalPanel()
    private var panel: NSPanel?
    private var host: NSHostingView<ClaudeAskView>?

    func refresh(_ m: ClaudeApprovalsModule) {
        guard let a = m.pending.first else { panel?.orderOut(nil); return }
        if panel == nil {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.level = .statusBar; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]; p.hidesOnDeactivate = false
            panel = p
        }
        let v = ClaudeAskView(ask: a, count: m.pending.count) { m.decide(a, $0) }
        let h = NSHostingView(rootView: v)
        h.frame.size = h.fittingSize
        host = h
        guard let panel, let screen = NSScreen.main else { return }
        panel.contentView = h
        let s = h.fittingSize
        let top = screen.frame.maxY - (screen.safeAreaInsets.top > 0 ? screen.safeAreaInsets.top : 24) - 8
        panel.setFrame(NSRect(x: screen.frame.midX - s.width / 2, y: top - s.height, width: s.width, height: s.height), display: true)
        if AppDelegate.devRun { panel.alphaValue = 0.01 }
        panel.orderFrontRegardless()
    }

    func snapshot(to path: String) {
        guard let h = host, let r = h.bitmapImageRepForCachingDisplay(in: h.bounds) else { return }
        h.cacheDisplay(in: h.bounds, to: r)
        try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}

struct ClaudeAskView: View {
    let ask: ClaudeAsk
    let count: Int
    let answer: (AskCard.Answer) -> Void
    private let amber = NotchStyle.amber
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                Image(systemName: "hand.raised.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, amber)
                    .font(.system(size: 20))   // macOS density
                VStack(alignment: .leading, spacing: 1) {
                    Text("Claude Code · \(ask.project)").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    Text(ask.tool == "Bash" ? "wants to run" : "wants to use \(ask.tool)").font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
                }
                Spacer()
                if count > 1 { Text("1 of \(count)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.5)) }
            }
            Text(ask.detail).font(.system(size: 11, design: .monospaced)).foregroundStyle(.white.opacity(0.9))
                .lineLimit(7).fixedSize(horizontal: false, vertical: true)
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.06)))
            HStack(spacing: 6) {
                pill("Allow", primary: true) { answer(.once) }
                if (ask.suggestions as? [Any])?.isEmpty == false { pill("Always", primary: false) { answer(.always) } }
                Spacer(minLength: 0)
                pill("Deny", primary: false) { answer(.no) }
            }
            Text("The terminal is asking too; answer either.").font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.4))
        }
        .padding(12)
        .frame(width: 340, alignment: .leading)
        .notchGlass(cornerRadius: 16)
        .padding(10)
    }

    private func pill(_ t: String, primary: Bool, _ act: @escaping () -> Void) -> some View {
        GlassPill(title: t, primary: primary, action: act)
    }
}

// MARK: - the hook side (runs as `Notch --claude-hook`, started by Claude Code, before any app code)

enum ClaudeHookClient {
    /// Pass the request to the running Notch and print its answer. Any problem: print nothing, so Claude Code
    /// simply asks in the terminal. If Claude Code ends this process (the user answered there), the socket
    /// closes and Notch drops its card.
    static func run() -> Never {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        let path = ProcessInfo.processInfo.environment["NOTCH_APPROVAL_SOCK"] ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Notch/claude.sock").path
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, !input.isEmpty else { exit(0) }
        var addr = sockaddr_un(); addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { exit(0) }
        withUnsafeMutableBytes(of: &addr.sun_path) { p in for (i, b) in bytes.enumerated() { p[i] = b } }
        let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard ok == 0 else { exit(0) }
        input.withUnsafeBytes { _ = write(fd, $0.baseAddress, input.count) }
        // keep our side open (Notch watches for the close) and wait for the answer
        var out = Data(); var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            out.append(contentsOf: chunk[0..<n])
        }
        FileHandle.standardOutput.write(out)
        exit(0)
    }
}

/// Settings row: one switch, with what it does in plain words.
struct ClaudeApprovalsSettings: View {
    @State private var on = ClaudeHook.installed
    @State private var note = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Answer Claude Code's questions from the notch", isOn: Binding(get: { on }, set: { v in
                note = v ? ClaudeHook.install() : ClaudeHook.remove()
                on = ClaudeHook.installed
            }))
            Text(note.isEmpty ? "Adds one hook to ~/.claude/settings.json (backed up first). The terminal still asks too; answer either." : note)
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}
