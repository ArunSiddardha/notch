//
//  CodeSessionsModule.swift
//  How the user's Claude Code sessions are doing, in the notch: Working, Needs you, Done, Stopped.
//  Reads, and only when the user asks, types into a session's Terminal tab (code.send / code.ask). It reads the tail (last 64 KB) of recently active transcripts under ~/.claude/projects and sees which
//  `claude` processes are running (and in which folder). It never writes there and never shows message bodies, only
//  a short title made from the first request. Cheap: a 5 s timer, files are re-read only when they change, and the
//  process list is refreshed every 30 s.
//

import AppKit
import SwiftUI

struct CodeSession: Identifiable, Equatable {
    enum State: Int { case needsYou = 0, working = 1, done = 2, stopped = 3 }
    let id: String               // session id
    var file: URL
    var project: String          // folder name of cwd
    var cwd: String
    var title: String
    var state: State
    var lastActivity: Date
    var model: String
    var background: Bool         // started by a script (claude -p), not an interactive chat
    var account: String? = nil   // for background runs: the seat/account and job that ran it ("seat2, research")
}

@MainActor
final class CodeSessionsModule: NotchModule {
    let id = "codesessions"
    let title = "Claude Code"
    let symbol = "terminal"
    @Published private(set) var sessions: [CodeSession] = []
    private var timer: Timer?
    /// What the transcript tail says (re-read only when the file changes).
    struct Facts { var lastRole = "", stop = "", pendingTool = "", lastText = "", bypass = false }
    private var cache: [String: (mtime: Date, session: CodeSession, facts: Facts)] = [:]
    /// How many `claude` processes run in each folder (several sessions can share one folder).
    private var liveCounts: [String: Int] = [:]
    private var lastProcScan = Date.distantPast
    /// Transcripts touched in the last 6 hours, from the last full scan. Every 5 s only these (and folders that
    /// changed) are checked; the full scan of every folder runs once a minute. With ~2,500 transcripts the old
    /// every-5-seconds full scan kept Notch at ~2% CPU while idle.
    private var recentFiles: Set<URL> = []
    private var dirMtimes: [URL: Date] = [:]
    private var lastFullScan = Date.distantPast
    private var lastAnnounce = Date.distantPast
    private var announce: ((String) -> Void)?

    init(announce: ((String) -> Void)? = nil) { self.announce = announce }

    var working: [CodeSession] { sessions.filter { $0.state == .working } }
    var needsYou: [CodeSession] { sessions.filter { $0.state == .needsYou } }
    var quiet: Bool { sessions.isEmpty }
    var livePriority: Int { !needsYou.isEmpty ? 5 : (!working.isEmpty ? 2 : 0) }
    var compactLeading: AnyView? {
        working.isEmpty && needsYou.isEmpty ? nil : AnyView(Image(systemName: "terminal.fill").font(.system(size: 11, weight: .bold))
            .foregroundStyle(needsYou.isEmpty ? NotchStyle.mint : Self.amber))
    }
    /// The closed notch: a count badge (amber = needs you).
    var compactTrailing: AnyView? {
        let w = working.count, n = needsYou.count
        guard w + n > 0 else { return nil }
        // no words in the closed notch: a badge with how many need you (amber), else how many are working
        return AnyView(NotchStyle.countBadge(n > 0 ? n : w, n > 0 ? Self.amber : Color.white.opacity(0.22))
            .help(n > 0 ? "\(n) need\(n == 1 ? "s" : "") you" : "\(w) working"))
    }
    var glanceLine: String? {
        let w = working.count, n = needsYou.count
        if n > 0 { return n == 1 ? "Claude Code needs you" : "\(n) Claude sessions need you" }
        return w == 1 ? "Claude Code is working" : "\(w) Claude sessions working"
    }
    static let amber = NotchStyle.amber
    var card: AnyView? { sessions.isEmpty ? nil : AnyView(CodeSessionsCard(module: self)) }
    var commands: [ModuleCommand] {
        [ModuleCommand(name: "code.sessions", help: "How the user's Claude Code sessions are doing (working / needs you / done), by project and title. args: none") { [weak self] _ in
            guard let self, !self.sessions.isEmpty else { return "No Claude Code sessions active in the last 6 hours." }
            return self.sessions.map { "\($0.project): \($0.title) — \(Self.word($0.state)), \(Self.ago($0.lastActivity))\($0.background ? " (background" + ($0.account.map { ", " + $0 } ?? "") + ")" : "")" }.joined(separator: "\n")
        },
        ModuleCommand(name: "code.send", help: "Type a message into one of the user's running Claude Code sessions and press Return (as if the user typed it). Use this, never screen clicks, whenever the user says tell / ask / send / paste something to a Claude Code session. args: \"<session name, title or folder> | <message>\" (leave the name empty when only one session runs)") { [weak self] a in
            guard let self else { return "" }
            return await self.send(a, wait: false)
        },
        ModuleCommand(name: "code.ask", help: "Like code.send, then wait (up to 2 min) for that session's answer and return it, so you can tell the user what it said. args: \"<session> | <question>\"") { [weak self] a in
            guard let self else { return "" }
            return await self.send(a, wait: true)
        },
        ModuleCommand(name: "code.reply", help: "The latest reply (and state) of one Claude Code session, read from its transcript. args: session name, title or folder") { [weak self] a in
            guard let self else { return "" }
            switch self.resolve(a) {
            case .failure(let e): return e.text
            case .success(let l): return self.lastReply(l)
            }
        }]
    }

    // MARK: talking to a session (only when the user asks)

    /// A running interactive session, from Claude Code's own ~/.claude/sessions/<pid>.json (read-only: pid, id, name,
    /// folder and kind only; the .key files beside them are never opened).
    struct LiveSession { let pid: Int32; let sessionId: String; let name: String; let cwd: String }
    struct ResolveError: Error { let text: String; init(_ t: String) { text = t } }

    static func liveSessions() -> [LiveSession] {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/sessions", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { f in
            guard let d = try? Data(contentsOf: f), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let pid = (j["pid"] as? NSNumber)?.int32Value, let sid = j["sessionId"] as? String,
                  (j["kind"] as? String ?? "interactive") == "interactive", kill(pid, 0) == 0 else { return nil }
            return LiveSession(pid: pid, sessionId: sid, name: j["name"] as? String ?? "", cwd: j["cwd"] as? String ?? "")
        }
    }

    func label(_ l: LiveSession) -> String {
        let t = sessions.first(where: { $0.id == l.sessionId })?.title
        let s = [l.name.isEmpty ? nil : l.name, t].compactMap { $0 }.joined(separator: ", ")
        return s.isEmpty ? "session in \(URL(fileURLWithPath: l.cwd).lastPathComponent)" : s
    }

    /// Pick the session the user means: by its name, its task title or its folder; ask back when it's unclear.
    func resolve(_ query: String) -> Result<LiveSession, ResolveError> {
        let live = Self.liveSessions()
        guard !live.isEmpty else { return .failure(ResolveError("No Claude Code session is running in a terminal right now.")) }
        let q = query.lowercased().replacingOccurrences(of: #"[^a-z0-9 ]"#, with: " ", options: .regularExpression)
        let stop: Set<String> = ["the", "session", "claude", "code", "chat", "terminal", "one", "my", "that", "in"]
        let words = Set(q.split(separator: " ").map(String.init).filter { $0.count > 1 && !stop.contains($0) })
        if words.isEmpty { return live.count == 1 ? .success(live[0]) : .failure(ResolveError(listing(live))) }
        func score(_ l: LiveSession) -> Int {
            let hay = (l.name + " " + (sessions.first(where: { $0.id == l.sessionId })?.title ?? "") + " " + URL(fileURLWithPath: l.cwd).lastPathComponent)
                .lowercased().replacingOccurrences(of: #"[^a-z0-9]"#, with: " ", options: .regularExpression)
            let have = Set(hay.split(separator: " ").map(String.init))
            return words.reduce(0) { n, w in
                if have.contains(w) { return n + 3 }
                return n + (have.contains { ($0.hasPrefix(w) || w.hasPrefix($0)) && min($0.count, w.count) > 2 } ? 1 : 0)
            }
        }
        let ranked = live.map { ($0, score($0)) }.sorted { $0.1 > $1.1 }
        guard let top = ranked.first, top.1 > 0 else { return .failure(ResolveError("I couldn't tell which session you mean. " + listing(live))) }
        if ranked.count > 1, ranked[1].1 == top.1 { return .failure(ResolveError("More than one session matches. " + listing(ranked.filter { $0.1 == top.1 }.map(\.0)))) }
        return .success(top.0)
    }
    private func listing(_ l: [LiveSession]) -> String { "Running sessions: " + l.map { "\"\(label($0))\"" }.joined(separator: ", ") + ". Ask the user which one." }

    private func send(_ args: String, wait: Bool) async -> String {
        let parts = args.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let (who, text) = parts.count == 2 ? (parts[0], parts[1]) : ("", parts.first ?? "")
        guard !text.isEmpty else { return "Nothing to send." }
        let l: LiveSession
        switch resolve(who) { case .failure(let e): return e.text; case .success(let s): l = s }
        // Enter on a waiting permission prompt would approve it: never type into a session that's asking.
        if let f = cache.values.first(where: { $0.session.id == l.sessionId })?.facts,
           f.lastRole == "assistant", !f.pendingTool.isEmpty, !f.bypass, f.pendingTool != "AskUserQuestion",
           sessions.first(where: { $0.id == l.sessionId })?.state == .needsYou {
            return "\(label(l)) is waiting on a permission prompt (\(f.pendingTool)). Typing now would answer it, so I didn't send. Ask the user to answer it first."
        }
        guard let tty = Self.tty(of: l.pid) else { return "Couldn't find the terminal for \(label(l))." }
        let script = """
        tell application "Terminal"
          repeat with w in windows
            repeat with t in tabs of w
              if tty of t is "\(tty)" then
                set selected of t to true
                set index of w to 1
                activate
                return "ok"
              end if
            end repeat
          end repeat
        end tell
        return "none"
        """
        var err: NSDictionary?
        let found = NSAppleScript(source: script)?.executeAndReturnError(&err).stringValue
        guard found == "ok" else {
            if let e = err {
                let code = (e[NSAppleScript.errorNumber] as? Int) ?? 0
                return code == -1743 || code == -1744
                    ? "macOS didn't let Notch control Terminal. The user can allow it in Notch Settings › Claude Code › Allow."
                    : "Couldn't reach Terminal (macOS error \(code))."
            }
            return "\(label(l)) isn't in a Terminal window I can reach."
        }
        // macOS may refuse a background app's activate; wait a little, then ask LaunchServices (which it honours)
        func terminalFront() async -> NSRunningApplication? {
            for _ in 0..<10 {
                if let a = NSWorkspace.shared.frontmostApplication, a.bundleIdentifier == "com.apple.Terminal" { return a }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            return nil
        }
        var termApp = await terminalFront()
        if termApp == nil, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
            let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: cfg)
            termApp = await terminalFront()
        }
        guard let term = termApp else { return "Terminal didn't come to the front, so I didn't type." }
        let before = lastReplyText(l)
        // paste (fast, exact, any language), then Return; the user's clipboard is put back afterwards
        let pb = NSPasteboard.general, saved = pb.string(forType: .string)
        pb.clearContents(); pb.setString(text, forType: .string)
        _ = MacStep.press("cmd+v", toPID: term.processIdentifier)
        try? await Task.sleep(nanoseconds: 350_000_000)
        _ = MacStep.press("return", toPID: term.processIdentifier)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if let saved { pb.clearContents(); pb.setString(saved, forType: .string) } }
        guard wait else { return "Sent to \(label(l)) in its Terminal tab." }
        // wait for a new reply: the transcript's last answer changes and the session goes quiet
        let t0 = Date()
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        while Date().timeIntervalSince(t0) < 120 {
            let now = lastReplyText(l), quiet = Date().timeIntervalSince(Self.mtime(transcript(for: l)) ?? .distantPast) > 6
            if now != before, !now.isEmpty, quiet { return "\(label(l)) answered:\n" + String(now.prefix(1500)) }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        return "Sent to \(label(l)); it's still working after 2 minutes. " + lastReply(l)
    }

    private static func tty(of pid: Int32) -> String? {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-o", "tty=", "-p", String(pid)]
        let o = Pipe(); p.standardOutput = o; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let t = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        p.waitUntilExit()
        return t.isEmpty || t.contains("?") ? nil : "/dev/" + t
    }

    private func transcript(for l: LiveSession) -> URL? {
        if let f = sessions.first(where: { $0.id == l.sessionId })?.file { return f }
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects", isDirectory: true)
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.map { $0.appendingPathComponent(l.sessionId + ".jsonl") }.first { FileManager.default.fileExists(atPath: $0.path) }
    }
    private static func mtime(_ f: URL?) -> Date? { f.flatMap { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date } }
    private func lastReplyText(_ l: LiveSession) -> String { transcript(for: l).map { Self.facts(Self.tail($0)).f.lastText } ?? "" }
    func lastReply(_ l: LiveSession) -> String {
        let st = sessions.first(where: { $0.id == l.sessionId }).map { Self.word($0.state) } ?? "running"
        let t = lastReplyText(l)
        return "\(label(l)) (\(st)). Last reply:\n" + (t.isEmpty ? "(none yet)" : String(t.suffix(1500)))
    }

    func start() {
        timer?.invalidate()
        let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        t.tolerance = 1.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
        refresh()
    }

    // MARK: scan

    private static let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")

    private func refresh() {
        if Date().timeIntervalSince(lastProcScan) > 30 { lastProcScan = Date(); scanProcesses() }
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-6 * 3600)
        var rows: [(CodeSession, Facts, Date)] = []
        let full = Date().timeIntervalSince(lastFullScan) > 60
        if full { lastFullScan = Date(); recentFiles = [] }
        let dirs = (try? fm.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for d in dirs {
            // a new transcript changes its folder's date; appending to one doesn't (recentFiles covers those)
            let dm = (try? d.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard full || dm != dirMtimes[d] else { continue }
            dirMtimes[d] = dm
            let files = (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
            for f in files where f.pathExtension == "jsonl" {
                if let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, m > cutoff { recentFiles.insert(f) }
            }
        }
        for f in recentFiles {
            do {
                var f = f; f.removeCachedResourceValue(forKey: .contentModificationDateKey)
                guard let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, m > cutoff else { recentFiles.remove(f); continue }
                let key = f.lastPathComponent
                if let c = cache[key], c.mtime == m { rows.append((c.session, c.facts, m)); continue }
                guard var sess = cache[key]?.session ?? Self.parse(f, mtime: m) else { continue }
                sess.lastActivity = m
                let facts = Self.facts(Self.tail(f))
                if !facts.model.isEmpty { sess.model = facts.model }
                cache[key] = (m, sess, facts.f)
                rows.append((sess, facts.f, m))
            }
        }
        // alive: if N claude processes run in a folder, the N most recently active sessions there are the live ones
        var byCwd: [String: [Int]] = [:]
        for (i, e) in rows.enumerated() { byCwd[e.0.cwd, default: []].append(i) }
        var alive = Set<Int>()
        for (cwd, idx) in byCwd {
            let n = liveCounts[cwd] ?? 0
            for i in idx.sorted(by: { rows[$0].2 > rows[$1].2 }).prefix(n) { alive.insert(i) }
        }
        var list: [CodeSession] = rows.enumerated().map { i, e in
            var s = e.0; s.state = Self.state(e.1, idle: Date().timeIntervalSince(e.2), alive: alive.contains(i))
            if s.background {
                let born = (try? s.file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? s.lastActivity
                s.account = SeatLabels.label(cwd: s.cwd, started: born, ended: s.lastActivity, opening: s.title)
            }
            return s
        }
        list.sort { ($0.background ? 1 : 0, $0.state.rawValue, -$0.lastActivity.timeIntervalSince1970) < ($1.background ? 1 : 0, $1.state.rawValue, -$1.lastActivity.timeIntervalSince1970) }
        let found = list
        // one line per flip into Needs you / Done (interactive sessions only), at most one every 2 minutes
        if !AppDelegate.devRun, let say = announce {
            let old = Dictionary(sessions.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
            for s in found where !s.background {
                guard let was = old[s.id], was != s.state, s.state == .needsYou || (s.state == .done && was == .working) else { continue }
                if Date().timeIntervalSince(lastAnnounce) > 120 {
                    lastAnnounce = Date()
                    say(s.state == .needsYou ? "Your Claude Code session in \(s.project) needs you: \(s.title)." : "Claude Code finished in \(s.project): \(s.title).")
                }
                break
            }
        }
        if full, ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("CODESESSIONS \(found.count) sessions, \(recentFiles.count) recent files") }
        if found != sessions { sessions = found }
    }

    /// Which folders have a running `claude` (interactive or script). Off the main thread; cheap (one lsof call).
    private func scanProcesses() {
        Task.detached(priority: .utility) {
            let ps = Process(); ps.executableURL = URL(fileURLWithPath: "/bin/ps"); ps.arguments = ["-axo", "pid=,comm="]
            let out = Pipe(); ps.standardOutput = out; ps.standardError = FileHandle.nullDevice
            guard (try? ps.run()) != nil else { return }
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); ps.waitUntilExit()
            let pids = text.split(separator: "\n").compactMap { line -> String? in
                let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { return nil }
                let c = parts[1]
                let isClaude = c == "claude" || c.hasSuffix("/bin/claude") || c.contains("/share/claude/versions/") || c.hasSuffix("MacOS/claude")
                return isClaude ? parts[0] : nil
            }
            var counts: [String: Int] = [:]
            if !pids.isEmpty {
                let ls = Process(); ls.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
                ls.arguments = ["-a", "-d", "cwd", "-p", pids.joined(separator: ","), "-F", "n"]
                let o = Pipe(); ls.standardOutput = o; ls.standardError = FileHandle.nullDevice
                if (try? ls.run()) != nil {
                    let t = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); ls.waitUntilExit()
                    for l in t.split(separator: "\n") where l.hasPrefix("n") { counts[String(l.dropFirst()), default: 0] += 1 }
                }
            }
            await MainActor.run { [counts] in self.liveCounts = counts; self.refresh() }
        }
    }

    // MARK: transcript reading (only the head for the title, only the tail for the state)

    private static func parse(_ f: URL, mtime: Date) -> CodeSession? {
        guard let h = try? FileHandle(forReadingFrom: f) else { return nil }
        defer { try? h.close() }
        let head = String(decoding: (try? h.read(upToCount: 120_000)) ?? Data(), as: UTF8.self)
        var cwd = "", sid = f.deletingPathExtension().lastPathComponent, first = "", owned = false
        for line in head.split(separator: "\n") {
            guard let j = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if cwd.isEmpty, let c = j["cwd"] as? String { cwd = c }
            if j["type"] as? String == "session-owner" { owned = true }     // the user's own chats and Claude app sessions
            if let s = j["sessionId"] as? String { sid = s }
            if first.isEmpty, j["type"] as? String == "user", let m = j["message"] as? [String: Any] {
                if let s = m["content"] as? String { first = s }
                else if let arr = m["content"] as? [[String: Any]], let t = arr.first(where: { $0["type"] as? String == "text" })?["text"] as? String { first = t }
            }
            if !cwd.isEmpty && !first.isEmpty && owned { break }
        }
        guard !cwd.isEmpty else { return nil }
        return CodeSession(id: sid, file: f, project: cwd == "/" ? "Mac" : URL(fileURLWithPath: cwd).lastPathComponent, cwd: cwd, title: Self.title(first),
                           state: .done, lastActivity: mtime, model: "", background: !owned)   // no owner line = a script / job-pool run
    }

    /// 3-6 words from the first request, without pasted blocks, tags or links.
    /// A short, readable task name from the first thing the user typed: first clause only, filler dropped,
    /// 2-5 real words ("Lets try to use rea for, the app" → "Use rea for the app").
    static func title(_ text: String) -> String {
        let outside = text.replacingOccurrences(of: #"<[^>]+>[\s\S]*?</[^>]+>"#, with: " ", options: .regularExpression)
        var t = (outside.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text : outside)
            .replacingOccurrences(of: #"<[^>]+>|https?://\S+|[`*#>\[\]()"]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        // first clause
        if let r = t.range(of: #"[.?!,;:\n]"#, options: .regularExpression), t.distance(from: t.startIndex, to: r.lowerBound) > 12 { t = String(t[..<r.lowerBound]) }
        var words = t.split(separator: " ").map(String.init)
        let filler: Set<String> = ["lets", "let's", "let", "us", "try", "to", "can", "could", "would", "you", "please", "pls", "yes", "yeah",
                                   "no", "ok", "okay", "so", "hey", "hi", "i", "think", "this", "is", "a", "want", "need", "we", "just",
                                   "like", "also", "and", "now", "right", "the", "do", "help", "me", "how", "are", "what", "about"]
        while let f = words.first, filler.contains(f.lowercased().trimmingCharacters(in: .punctuationCharacters)) { words.removeFirst() }
        words = Array(words.prefix(5))
        while let l = words.last, filler.contains(l.lowercased().trimmingCharacters(in: .punctuationCharacters)) { words.removeLast() }
        t = words.joined(separator: " ").trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
        if t.count < 4 { return "Session" }
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    private static func tail(_ f: URL) -> String {
        guard let h = try? FileHandle(forReadingFrom: f) else { return "" }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > 65_536 ? size - 65_536 : 0)
        return String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
    }

    /// Read the tail once per change: who spoke last, how the turn ended, any tool still waiting, the model.
    private static func facts(_ tail: String) -> (f: Facts, model: String) {
        var x = Facts(), model = ""
        for line in tail.split(separator: "\n") {
            guard let j = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if let pm = j["permissionMode"] as? String { x.bypass = pm == "bypassPermissions" }
            guard let type = j["type"] as? String, type == "user" || type == "assistant", let m = j["message"] as? [String: Any] else { continue }
            x.lastRole = type
            if type == "assistant" {
                x.stop = m["stop_reason"] as? String ?? x.stop
                if let md = m["model"] as? String { model = md }
                let content = m["content"] as? [[String: Any]] ?? []
                x.pendingTool = (content.last(where: { $0["type"] as? String == "tool_use" })?["name"] as? String) ?? ""
                if let tx = content.last(where: { $0["type"] as? String == "text" })?["text"] as? String { x.lastText = tx }
            } else if (m["content"] as? [[String: Any]] ?? []).contains(where: { $0["type"] as? String == "tool_result" }) {
                x.pendingTool = ""
            }
        }
        return (x, model)
    }

    /// Working / Needs you / Done / Stopped from the facts, how long the file has been quiet, and whether it's live.
    private static func state(_ x: Facts, idle: TimeInterval, alive: Bool) -> CodeSession.State {
        if x.pendingTool == "AskUserQuestion" { return alive ? .needsYou : .stopped }
        if idle < 20 { return .working }
        guard alive else { return .stopped }
        if x.lastRole == "assistant" && !x.pendingTool.isEmpty {       // a tool waiting: a permission prompt unless bypassed
            return x.bypass || idle < 30 ? .working : .needsYou
        }
        if x.lastRole == "user" { return idle < 120 ? .working : .done }
        if x.lastText.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") { return .needsYou }
        return idle > 60 ? .done : .working
    }

    static func word(_ s: CodeSession.State) -> String {
        switch s { case .needsYou: return "needs you"; case .working: return "working"; case .done: return "done"; case .stopped: return "stopped" }
    }
    static func ago(_ d: Date) -> String {
        let s = Int(Date().timeIntervalSince(d))
        return s < 60 ? "now" : s < 3600 ? "\(s / 60)m ago" : "\(s / 3600)h ago"
    }

    /// Bring the user to the session: the terminal or editor it likely runs in, else its folder.
    func open(_ s: CodeSession) {
        let hosts = ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
                     "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.anthropic.claudefordesktop"]
        if !s.background, let app = NSWorkspace.shared.runningApplications.first(where: { hosts.contains($0.bundleIdentifier ?? "") }) {
            app.activate(); return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: s.cwd)])
    }
}

/// Home card: up to 4 sessions, needs-you first, then working, then done; background runs folded into one line.
private struct CodeSessionsCard: View {
    /// " (seat2, seat3)" for the background footer: which seats are running them.
    static func seats(_ bg: [CodeSession]) -> String {
        // the seats the job manager has busy right now (read-only); per-session labels only when certain
        var seen = SeatLabels.runningSeats()
        for s in bg { if let a = s.account?.components(separatedBy: ", ").first, !seen.contains(a) { seen.append(a) } }
        return seen.isEmpty ? "" : " (" + seen.prefix(4).joined(separator: ", ") + ")"
    }
    @ObservedObject var module: CodeSessionsModule
    var body: some View {
        let open = module.sessions.filter { !$0.background && $0.state != .stopped }
        let needs = open.filter { $0.state == .needsYou }, working = open.filter { $0.state == .working }
        let done = open.filter { $0.state == .done }
        let bg = module.sessions.filter { $0.background && $0.state == .working }
        let shown = Array((needs + working).prefix(4))
        NotchStyle.card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    NotchStyle.heading("terminal", "Claude Code")
                    Spacer()
                    if !needs.isEmpty {
                        Text("\(needs.count) needs you").font(.notch(11, .semibold)).foregroundStyle(.black)
                            .padding(.horizontal, 7).padding(.vertical, 2).background(NotchCut().fill(CodeSessionsModule.amber))
                    }
                }
                if shown.isEmpty {
                    Text(done.isEmpty ? "No sessions running." : "All \(done.count) sessions are done.")
                        .font(.notch(12.5)).foregroundStyle(NotchStyle.secondary)
                }
                ForEach(shown) { s in row(s) }
                let extra = (needs.count + working.count) - shown.count
                let foot = [extra > 0 ? "\(extra) more working" : nil,
                            done.isEmpty ? nil : "\(done.count) done",
                            bg.isEmpty ? nil : "\(bg.count) in background" + Self.seats(bg)].compactMap { $0 }
                if !foot.isEmpty {
                    Text(foot.joined(separator: ", ")).font(.notch(11.5)).foregroundStyle(.white.opacity(0.42)).padding(.leading, 8)
                }
            }
        }
    }

    private func row(_ s: CodeSession) -> some View {
        let needs = s.state == .needsYou
        return Button { module.open(s) } label: {
            HStack(spacing: 10) {
                Group {
                    if needs { Image(systemName: "hand.raised.fill").font(.system(size: 10, weight: .semibold)).foregroundStyle(CodeSessionsModule.amber) }
                    else {
                        ZStack {
                            Circle().stroke(NotchStyle.mint.opacity(0.35), lineWidth: 1.5).frame(width: 13, height: 13)
                            Circle().fill(NotchStyle.mint).frame(width: 6, height: 6)
                        }
                    }
                }
                .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.title).font(.notch(13.5, .semibold)).foregroundStyle(.white).lineLimit(1)
                    Text(needs ? "\(s.project), \(CodeSessionsModule.ago(s.lastActivity))" : "\(s.project), working, \(CodeSessionsModule.ago(s.lastActivity))")
                        .font(.notch(11.5)).foregroundStyle(NotchStyle.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if needs {
                    Text("Open").font(.notch(11.5, .semibold)).foregroundStyle(CodeSessionsModule.amber)
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .background(NotchCut().fill(CodeSessionsModule.amber.opacity(0.14)))
                }
            }
            .padding(.vertical, needs ? 7 : 2).padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(needs ? CodeSessionsModule.amber.opacity(0.08) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    static func color(_ s: CodeSession.State) -> Color {
        switch s {
        case .needsYou: return CodeSessionsModule.amber
        case .working: return NotchStyle.mint
        case .done: return NotchStyle.mint         // mint
        case .stopped: return Color.white.opacity(0.3)
        }
    }
}
