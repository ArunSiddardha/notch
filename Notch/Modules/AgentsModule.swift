//
//  AgentsModule.swift
//  Background Claude agents started from Notch: "build me a landing page for X",
//  "research Y and write a report". Each job is a Claude Code run (the user's own
//  subscription) in its own folder under ~/Notch Projects, allowed to search the web
//  and read/write files there (no shell). The notch shows live progress; when a job
//  finishes Notch says so and opens what it made. Several can run at once.
//

import AppKit
import SwiftUI

struct AgentJob: Identifiable, Equatable {
    enum State: Equatable { case running, done, failed, stopped }
    let id = UUID()
    let goal: String
    let title: String
    let folder: URL
    var state: State = .running
    var step = "Starting…"
    var stepCount = 0
    var result = ""
    var output: URL?
    let started = Date()
    /// What this job may do in the user's apps, e.g. "Gmail · read only, Calendar · edit" (shown on its card).
    var access = ""
    /// Tokens this job used (from Claude Code's result).
    var usage: TokenUsage? = nil
    /// The agent's own plan (from its todo list) and how much of it is done: "3 of 7".
    var plan: [String] = []
    var planDone = 0
    /// For the finish card: a short summary, the files it made, next steps, and anything it was blocked from.
    var summary = ""
    var files: [URL] = []
    var next: [String] = []
    var needs: String?
    var ended: Date?
}

@MainActor
final class AgentsModule: NotchModule {
    let id = "agents"
    let title = "Agents"
    let symbol = "sparkles.rectangle.stack"

    @Published private(set) var jobs: [AgentJob] = []
    /// Set by the app: tell the user a job finished (voice + chat).
    var onDone: ((AgentJob) -> Void)?
    private var processes: [UUID: Process] = [:]

    static let root: URL = {
        let u = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Notch Projects", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    var running: [AgentJob] { jobs.filter { $0.state == .running } }
    var livePriority: Int { running.isEmpty ? 0 : 6 }
    var compactLeading: AnyView? {
        running.isEmpty ? nil : AnyView(
            Image(systemName: "sparkles").font(.system(size: 12, weight: .bold)).foregroundStyle(NotchStyle.mint)
                .symbolEffect(.pulse))
    }
    var compactTrailing: AnyView? {
        guard let j = running.first else { return nil }
        let text = running.count > 1 ? "\(running.count) agents" : j.step
        return AnyView(Text(text).font(.notch(11.5, .medium)).foregroundStyle(.white.opacity(0.85))
            .lineLimit(1).frame(maxWidth: 140, alignment: .trailing))
    }
    var card: AnyView? { jobs.isEmpty ? nil : AnyView(AgentsCard(module: self)) }
    var quiet: Bool { jobs.isEmpty }

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "agent.start", help: "Start a background Claude agent for big work that takes minutes (build a website, landing page, app prototype, deep research report, a document, analysing files"
                          + (Connectors.shared.summary.isEmpty ? "" : ", or work in the user's connected apps: \(Connectors.shared.summary); it prepares drafts and never sends, deletes or pays")
                          + "). args = a full, specific brief. It works in its own folder and Notch tells the user when it's done.") { [weak self] a in
                guard let self else { return "" }
                return self.start(a)
            },
            ModuleCommand(name: "agent.list", help: "List background agents and their status.") { [weak self] _ in
                guard let self, !self.jobs.isEmpty else { return "No background agents." }
                return self.jobs.map { "\($0.title): \($0.state == .running ? $0.step : "\($0.state)")" }.joined(separator: "; ")
            },
            ModuleCommand(name: "agent.stop", help: "Stop all running background agents.") { [weak self] _ in
                self?.stopAll(); return "Stopped the background agents."
            },
        ]
    }

    func start() {}

    @discardableResult
    /// `in`: continue earlier work in its folder (next-step chips on the finish card).
    func start(_ goal: String, in existing: URL? = nil, title existingTitle: String? = nil) -> String {
        let brief = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !brief.isEmpty else { return "No brief given." }
        // First run on this Mac (or the app list is old): find the user's apps first, then start. Never runs on a guess.
        if Connectors.shared.needsScan && !AppDelegate.showcase {
            Connectors.shared.scan { [weak self] in self?.start(brief, in: existing, title: existingTitle) }
            return "Getting ready: checking which of your apps it may use, then it starts."
        }
        guard let cli = SubscriptionClient.cliPath else { return "Claude Code isn't installed on this Mac." }
        let title = existingTitle ?? Self.title(for: brief)
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HHmm"
        let folder = existing ?? Self.root.appendingPathComponent("\(df.string(from: Date())) \(title)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Self.installBundledSkills(into: folder)
        var job = AgentJob(goal: brief, title: title, folder: folder)
        job.step = "Planning…"
        job.access = AppDelegate.showcase ? "" : Connectors.shared.summary   // demo recordings never show or use personal apps
        jobs.insert(job, at: 0)

        let prompt = """
        You are a background agent started from Notch, a Mac assistant. Work only inside the current folder.
        Task: \(existing == nil ? brief : "Continue the earlier work in this folder: " + brief)
        Rules: do real, finished work, not a plan. A website or page = one polished, responsive index.html with inline
        CSS/JS (modern, premium design, real copy, no lorem ipsum) unless the task says otherwise. Research = report.md
        with a short summary first and every source linked. Check facts on the web when they matter.
        Pages must work when opened as a local file with no internet: no external scripts, fonts, map tiles or CDNs.
        For a map, draw the route yourself as an inline SVG (stops as numbered pins in order, roads as a curved line,
        place names as labels), never an empty map box. Layout: headings on their own line above the text (never in a
        narrow side column where long words overlap), body text 16px+, generous spacing, works at 390px and 1280px wide.
        Before finishing, read your HTML once and fix anything that could overlap, overflow or depend on the network.
        Match the task exactly (number of days, places, dates the user gave).
        Never try to open files, browsers or apps, and never mention that: Notch opens the result for the user.
        End with two plain sentences: what you made and the file to open. Then, as the very last line:
        NEXT: <a follow-up the user may want, 2-5 words> | <another>   (e.g. NEXT: Add a contact form | Make it dark)
        """ + (AppDelegate.showcase ? "" : Connectors.shared.agentRules)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cli)
        p.arguments = ["-p", prompt, "--verbose", "--output-format", "stream-json", "--model", "sonnet",
                       "--permission-mode", "acceptEdits",
                       // the user's own skills, and only the connector tools they allowed (Off / Read / Edit, never send)
                       "--allowedTools", (["Read", "Write", "Edit", "Glob", "Grep", "WebSearch", "WebFetch", "TodoWrite", "Skill"] + (AppDelegate.showcase ? [] : Connectors.shared.allowedTools)).joined(separator: ","),
                       // what actually enforces the levels: a deny beats the user's own allow rules and bypass mode
                       "--disallowedTools", Connectors.shared.disallowedTools.joined(separator: ","),
                       "--no-session-persistence"] + Self.jailSettings
                       // no apps turned on: start no tool servers at all (5x less memory, faster start); skills still load
                       + (Connectors.shared.summary.isEmpty || AppDelegate.showcase ? ["--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}"] : [])
        p.currentDirectoryURL = folder
        p.standardInput = FileHandle.nullDevice
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        let jid = job.id
        var buffer = Data()
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            buffer.append(d)
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<nl)
                buffer.removeSubrange(buffer.startIndex...nl)
                if let j = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                    Task { @MainActor in self?.handle(j, job: jid) }
                }
            }
        }
        p.terminationHandler = { [weak self] proc in
            let code = proc.terminationStatus
            Task { @MainActor in self?.finish(jid, exit: code) }
        }
        do { try p.run() } catch {
            update(jid) { $0.state = .failed; $0.step = "Couldn't start" }
            return "Couldn't start the agent."
        }
        processes[jid] = p
        AgentAwake.hold(jid)            // the Mac stays awake while an agent works
        return "Started a background agent: \(title). It's working in ~/Notch Projects; I'll tell you when it's done."
    }

    func stop(_ id: UUID) {
        processes[id]?.terminate()
        update(id) { $0.state = .stopped; $0.step = "Stopped" }
    }
    func stopAll() { running.forEach { stop($0.id) } }
    func open(_ j: AgentJob) { NSWorkspace.shared.open(j.output ?? j.folder) }

    // MARK: Progress

    private func handle(_ j: [String: Any], job id: UUID) {
        // First message: if a connected app shows up that the user hasn't set a level for, stop before any tool runs.
        if j["type"] as? String == "system", j["subtype"] as? String == "init" {
            let keys = Set((j["tools"] as? [String] ?? []).filter { $0.hasPrefix("mcp__") }.compactMap { $0.components(separatedBy: "__").dropFirst().first })
            if !keys.subtracting(Connectors.shared.knownKeys).isEmpty {
                processes[id]?.terminate()
                update(id) { $0.state = .stopped; $0.step = "Stopped: a new connected app appeared. Choose its access in Settings, then start again." }
                Connectors.shared.scan()
            }
            return
        }
        switch j["type"] as? String {
        case "assistant":
            let content = (j["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            for c in content where c["type"] as? String == "tool_use" {
                let input = c["input"] as? [String: Any] ?? [:]
                let file = ((input["file_path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent }) ?? ""
                let step: String
                switch c["name"] as? String ?? "" {
                case "WebSearch": step = "Searching: \(input["query"] as? String ?? "")"
                case "WebFetch": step = "Reading \(URL(string: input["url"] as? String ?? "")?.host ?? "a page")"
                case "Write": step = "Writing \(file)"
                case "Edit": step = "Polishing \(file)"
                case "Read": step = "Reading \(file)"
                case "TodoWrite":
                    let todos = input["todos"] as? [[String: Any]] ?? []
                    let plan = todos.compactMap { $0["content"] as? String }
                    let done = todos.filter { $0["status"] as? String == "completed" }.count
                    let now = todos.first { $0["status"] as? String == "in_progress" }
                    update(id) { $0.plan = plan; $0.planDone = done }
                    step = (now?["activeForm"] as? String) ?? (now?["content"] as? String) ?? "Planning the work"
                case "Skill": step = "Using your skill \(input["skill"] as? String ?? input["command"] as? String ?? "")"
                case let n where n.hasPrefix("mcp__"): step = Connectors.describe(tool: n)
                default: step = "Working…"
                }
                update(id) { $0.step = step; $0.stepCount += 1 }
            }
        case "result":
            let text = j["result"] as? String ?? ""
            let failed = j["is_error"] as? Bool ?? false
            let denied = (j["permission_denials"] as? [[String: Any]] ?? []).compactMap { $0["tool_name"] as? String }
            let used = TokenUsage(result: j)
            update(id) {
                $0.result = text; if failed { $0.state = .failed }
                if let used { $0.usage = used }
                let lines = text.components(separatedBy: "\n")
                if let n = lines.last(where: { $0.trimmingCharacters(in: .whitespaces).uppercased().hasPrefix("NEXT:") }) {
                    $0.next = n.trimmingCharacters(in: .whitespaces).dropFirst(5).split(separator: "|")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && $0.count <= 40 }
                }
                let body = lines.filter { !$0.trimmingCharacters(in: .whitespaces).uppercased().hasPrefix("NEXT:") }.joined(separator: " ")
                    .replacingOccurrences(of: "[*_#`]", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
                $0.summary = String(body.prefix(220))
                if !denied.isEmpty {
                    let apps = Set(denied.map { $0.hasPrefix("mcp__") ? Connectors.describe(tool: $0).components(separatedBy: ":").first ?? $0 : $0 })
                    $0.needs = "It wanted to use " + apps.sorted().joined(separator: ", ") + ", which isn't allowed. You can change that in Settings → Apps agents can use."
                }
            }
        default: break
        }
    }

    private func finish(_ id: UUID, exit: Int32) {
        processes[id] = nil
        AgentAwake.release(id)          // every exit path (done, failed, stopped) comes through here
        // once per job: a second exit/result event must never announce it again
        guard let i = jobs.firstIndex(where: { $0.id == id }), jobs[i].ended == nil, jobs[i].state == .running || jobs[i].state == .failed else { return }
        if jobs[i].state == .running { jobs[i].state = exit == 0 ? .done : .failed }
        jobs[i].step = jobs[i].state == .done ? "Done" : "Didn't finish"
        jobs[i].output = Self.mainOutput(in: jobs[i].folder)
        jobs[i].ended = Date()
        jobs[i].files = Self.madeFiles(in: jobs[i].folder, since: jobs[i].started)
        if let u = jobs[i].usage { UsageLog.shared.recordAgent(title: jobs[i].title, usage: u) }
        onDone?(jobs[i])
    }

    private func update(_ id: UUID, _ f: (inout AgentJob) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        f(&jobs[i])
    }

    /// Files this run made or changed (newest first, main output first), for the finish card.
    static func madeFiles(in folder: URL, since: Date) -> [URL] {
        let fm = FileManager.default
        let all = (fm.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])?.allObjects as? [URL] ?? [])
            .filter { !$0.hasDirectoryPath }
        func mod(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        var made = all.filter { mod($0) >= since.addingTimeInterval(-2) }.sorted { mod($0) > mod($1) }
        if let main = mainOutput(in: folder), let i = made.firstIndex(of: main) { made.remove(at: i); made.insert(main, at: 0) }
        return Array(made.prefix(6))
    }

    /// The file to open: index.html, else a report, else the newest file.
    static func mainOutput(in folder: URL) -> URL? {
        let fm = FileManager.default
        let files = (fm.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])?.allObjects as? [URL] ?? [])
            .filter { !$0.hasDirectoryPath }
        if let i = files.first(where: { $0.lastPathComponent == "index.html" }) { return i }
        if let r = files.first(where: { $0.pathExtension == "md" }) { return r }
        return files.max { (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast) ?? .distantPast
            < (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast) ?? .distantPast }
    }

    /// A short readable title: the subject plus what is being made ("Raspberry Pi 5 facts", "Bakery landing page").
    static func title(for goal: String) -> String {
        let g = goal.replacingOccurrences(of: "[\n\r]", with: " ", options: .regularExpression)
        let lower = g.lowercased()
        // what is being made (first match wins)
        let kinds = ["landing page", "website", "web page", "itinerary", "trip", "report", "summary", "comparison", "facts",
                     "plan", "deck", "slides", "document", "essay", "email", "list", "analysis", "prototype", "app", "page", "note"]
        let kind = kinds.first { lower.contains($0) } ?? ""
        // the subject: what follows about / on / for / of / comparing (until punctuation or a joining word)
        var subject = ""
        // skip people ("for Arun", "for me", "for my mum"): the title names the thing, not who it's for
        let people: Set<String> = Set(["me", "us", "myself", "you", "him", "her", "them", "mum", "mom", "dad", "wife", "husband",
                                       "friend", "friends", "family", "team", "boss", "kids", "son", "daughter", "parents"]
                                      + NSFullUserName().lowercased().split(separator: " ").map(String.init))
        var from = g.startIndex
        while subject.isEmpty,
              let r = g.range(of: #"\b(about|on|for|of|comparing|to|in)\s+(the\s+|a\s+|an\s+|my\s+|our\s+)?"#, options: [.regularExpression, .caseInsensitive], range: from..<g.endIndex) {
            let rest = g[r.upperBound...]
            let stop = rest.range(of: #"[,.;:!?]|\s(and|with|that|which|so|in\s+\d|using|including|for|to)\s"#, options: .regularExpression)?.lowerBound ?? rest.endIndex
            let cand = rest[..<stop].split(separator: " ").prefix(5).joined(separator: " ")
            let first = cand.split(separator: " ").first.map { String($0).lowercased().trimmingCharacters(in: .punctuationCharacters) } ?? ""
            if !cand.isEmpty, !people.contains(first), !people.contains(first.replacingOccurrences(of: "'s", with: "")) { subject = cand }
            from = r.upperBound
        }
        if subject.isEmpty {         // fallback: the first content words
            let skip: Set<String> = ["a", "an", "the", "me", "for", "and", "build", "make", "create", "please", "of", "to", "with", "my",
                                     "write", "one", "short", "quick", "markdown", "simple", "new", "some", "can", "you", "i", "need", "summarise", "summarize", "research", "plan"]
            subject = g.replacingOccurrences(of: "[^A-Za-z0-9 ]", with: " ", options: .regularExpression).split(separator: " ")
                .filter { !skip.contains($0.lowercased()) }.prefix(4).joined(separator: " ")
        }
        // "compare A and B" reads as "A vs B"
        if lower.hasPrefix("compare ") {
            let rest = g.dropFirst(8)
            let stop = rest.range(of: #"[,.;:!?]"#, options: .regularExpression)?.lowerBound ?? rest.endIndex
            subject = rest[..<stop].replacingOccurrences(of: #"^(the|my)\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: " and ", with: " vs ").split(separator: " ").prefix(6).joined(separator: " ")
        }
        // never end on a joining word ("EV battery recycling in", "unread emails every")
        let joiners: Set<String> = ["in", "on", "of", "for", "the", "a", "an", "and", "with", "to", "every", "at", "by", "from", "vs"]
        var w = subject.split(separator: " ").map(String.init)
        while let last = w.last, joiners.contains(last.lowercased()) { w.removeLast() }
        subject = w.joined(separator: " ")
        var t = subject
        if !kind.isEmpty && !subject.lowercased().contains(kind) && !kind.contains(subject.lowercased()) { t += " " + kind }
        t = t.trimmingCharacters(in: .whitespaces)
        if t.count > 40 { t = String(t.prefix(40)).trimmingCharacters(in: .whitespaces) }
        // capitalise the first letter, unless the word is styled already ("iPhone", "eBay")
        let first = t.split(separator: " ").first.map(String.init) ?? ""
        let styled = first.dropFirst().contains { $0.isUppercase }
        return t.isEmpty ? "Agent task" : (styled ? t : t.prefix(1).uppercased() + t.dropFirst())
    }
}

private struct AgentsCard: View {
    @ObservedObject var module: AgentsModule

    var body: some View {
        NotchStyle.card {
            VStack(alignment: .leading, spacing: 10) {
                NotchStyle.heading("sparkles.rectangle.stack", "Agents")
                ForEach(module.jobs.prefix(4)) { j in row(j) }
            }
        }
    }

    private func row(_ j: AgentJob) -> some View {
        HStack(spacing: 10) {
            Group {
                switch j.state {
                case .running: ProgressView().controlSize(.small)
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(NotchStyle.mint)
                case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(NotchStyle.amber)
                case .stopped: Image(systemName: "stop.circle").foregroundStyle(.white.opacity(0.5))
                }
            }
            .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(j.title).font(.notch(13.5, .semibold)).foregroundStyle(.white).lineLimit(1)
                Text(j.state == .running ? (j.plan.isEmpty ? "" : "\(min(j.planDone + 1, j.plan.count)) of \(j.plan.count) · ") + "\(j.step) · \(Int(Date().timeIntervalSince(j.started) / 60)) min" : j.step)
                    .font(.notch(11.5)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                if !j.access.isEmpty {
                    Label(j.access, systemImage: "link").font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
                        .help("Apps this agent may use. It prepares drafts; it never sends, deletes, posts or pays.")
                }
            }
            Spacer(minLength: 4)
            if j.state == .running {
                Button { module.stop(j.id) } label: { Image(systemName: "stop.fill").font(.system(size: 10, weight: .bold)) }
                    .buttonStyle(.plain).foregroundStyle(.white.opacity(0.6)).help("Stop this agent")
            } else {
                Button("Open") { module.open(j) }
                    .buttonStyle(.plain).font(.notch(12, .semibold)).foregroundStyle(NotchStyle.mint)
            }
        }
    }
}


// MARK: - Connected apps and skills (the user's own Claude Code setup)

/// The user's own Claude Code connectors (MCP servers, including claude.ai connectors) and skills.
/// Notch reads them from the first message of a short probe run (the init event lists every tool by name), then lets the
/// user choose per app what background agents may do: Off, Read only, or Edit (never send, delete, post, pay or share).
/// Agents get exactly those tool names in --allowedTools; nothing else from an app is allowed. The user's own Claude
/// settings (deny rules) still apply on top.
@MainActor
final class Connectors: ObservableObject {
    static let shared = Connectors()
    enum Level: String, CaseIterable, Identifiable { case off, read, edit
        var id: String { rawValue }
        var label: String { self == .off ? "Off" : self == .read ? "Read" : "Edit" }
    }
    struct Server: Codable, Identifiable, Equatable { var id: String { key }; let key: String; let name: String; let status: String; let tools: [String] }
    @Published private(set) var servers: [Server] = []
    @Published private(set) var skills: [String] = []
    @Published private(set) var scanning = false
    @Published private(set) var lastScan: Date?
    @Published private var levels: [String: String] = [:]

    private init() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: "notch.connectors.servers"), let v = try? JSONDecoder().decode([Server].self, from: data) { servers = v }
        skills = d.stringArray(forKey: "notch.connectors.skills") ?? []
        levels = d.dictionary(forKey: "notch.connectors.levels") as? [String: String] ?? [:]
        lastScan = d.object(forKey: "notch.connectors.lastScan") as? Date
    }

    func level(_ key: String) -> Level { Level(rawValue: levels[key] ?? "off") ?? .off }
    func setLevel(_ key: String, _ l: Level) {
        levels[key] = l.rawValue
        UserDefaults.standard.set(levels, forKey: "notch.connectors.levels")
    }

    // MARK: what a tool does, judged by its leading verb (tested on the real Gmail, Calendar, Drive, Docs tools)
    /// Verbs that send, share, delete, pay or otherwise reach other people: never allowed.
    private static let riskyVerbs: Set<String> = ["send", "delete", "trash", "untrash", "remove", "destroy", "post", "publish", "pay",
        "purchase", "buy", "order", "transfer", "archive", "share", "unshare", "invite", "forward", "reply", "merge", "deploy", "submit",
        "cancel", "unsubscribe", "mark", "unmark", "revoke", "approve", "certify", "uncertify", "execute", "run", "charge", "refund",
        "respond", "request", "schedule", "move", "kick", "leave", "join", "set"]
    /// verb + word pairs that notify other people (a new calendar event emails its guests; a reaction is public)
    private static let notifies: [(String, String)] = [("create", "event"), ("update", "event"), ("add", "reaction"),
        ("create", "conversation"), ("add", "comment"), ("create", "comment")]
    private static let readVerbs: Set<String> = ["get", "list", "search", "read", "query", "fetch", "find", "download", "describe", "view",
        "lookup", "check", "count", "export", "retrieve", "show", "browse", "suggest"]
    static func words(_ tool: String) -> [String] {
        tool.components(separatedBy: "__").dropFirst(2).joined(separator: "_").lowercased()
            .replacingOccurrences(of: "-", with: "_").split(separator: "_").map(String.init)
    }
    static func isRisky(_ tool: String) -> Bool {
        let w = words(tool); guard let v = w.first else { return true }
        return riskyVerbs.contains(v) || notifies.contains { $0.0 == v && w.contains($0.1) }
    }
    static func isRead(_ tool: String) -> Bool { !isRisky(tool) && readVerbs.contains(words(tool).first ?? "") }

    /// Exact tool names agents may use, from each app's level.
    var allowedTools: [String] {
        servers.flatMap { s -> [String] in
            switch level(s.key) {
            case .off: return []
            case .read: return s.tools.filter(Self.isRead)
            case .edit: return s.tools.filter { !Self.isRisky($0) }
            }
        }
    }
    /// Everything an agent must NOT use: apps set to Off (whole server), tools above each app's level, and the shell.
    /// A deny wins over the user's own allow rules and bypass mode (verified 3 Dec on a bypassPermissions setup), so this
    /// is what actually enforces the levels; the allow list only saves permission prompts.
    var disallowedTools: [String] {
        var d = ["Bash"]
        for s in servers {
            switch level(s.key) {
            case .off: d.append("mcp__\(s.key)")
            case .read where s.tools.isEmpty, .edit where s.tools.isEmpty: d.append("mcp__\(s.key)")   // still connecting at scan time: deny until rescanned
            case .read: d += s.tools.filter { !Self.isRead($0) }
            case .edit: d += s.tools.filter(Self.isRisky)
            }
        }
        return d
    }
    /// Server keys Notch knows about (a run that shows any other app is stopped at its first message).
    var knownKeys: Set<String> { Set(servers.map(\.key)) }
    /// "Gmail · read only, Calendar · edit" for the apps that are on.
    var summary: String {
        servers.filter { level($0.key) != .off && !$0.tools.isEmpty }
            .map { "\(Self.display($0.name)) · \(level($0.key) == .read ? "read only" : "edit")" }.joined(separator: ", ")
    }
    /// Extra rules for the agent's prompt.
    var agentRules: String {
        var r = ""
        if !summary.isEmpty {
            r += "\nConnected apps you may use (the user's own): \(summary). Never send, post, delete, pay or share anything; "
               + "prepare drafts or changes and say clearly what is ready for the user to review and send."
        }
        if !skills.isEmpty { r += "\nThe user's own skills are available (Skill tool); use one when it fits the task." }
        return r
    }
    static func display(_ name: String) -> String {
        name.replacingOccurrences(of: "claude.ai ", with: "").replacingOccurrences(of: "plugin:", with: "")
    }
    /// "Gmail: searching threads" for a progress line.
    static func describe(tool: String) -> String {
        let parts = tool.components(separatedBy: "__")
        let server = parts.count > 1 ? parts[1].replacingOccurrences(of: "claude_ai_", with: "").replacingOccurrences(of: "_", with: " ") : "an app"
        let what = words(tool).joined(separator: " ")
        return "\(server): \(what)"
    }

    // MARK: scan (a short probe run; stopped right after its first message, before any real work)
    /// Scan needed before an agent runs: never scanned, or the list is a day old (one try a minute at most).
    var needsScan: Bool {
        let stale = lastScan.map { Date().timeIntervalSince($0) > 86_400 } ?? true
        let triedRecently = lastAttempt.map { Date().timeIntervalSince($0) < 60 } ?? false
        return stale && !triedRecently
    }
    private var lastAttempt: Date?
    private var waiters: [() -> Void] = []
    private func finishWaiters() { let w = waiters; waiters = []; w.forEach { $0() } }
    func scan(then done: (() -> Void)? = nil) {
        if let done { waiters.append(done) }
        guard !scanning, let cli = SubscriptionClient.cliPath else { if !scanning { finishWaiters() }; return }
        scanning = true; lastAttempt = Date()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cli)
        p.arguments = ["-p", "Reply with OK.", "--output-format", "stream-json", "--verbose", "--max-turns", "1",
                       "--no-session-persistence", "--model", "haiku"]
        p.currentDirectoryURL = AgentsModule.root
        p.standardInput = FileHandle.nullDevice
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
        var buffer = Data(), done = false
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { return }
            buffer.append(d)
            while !done, let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<nl); buffer.removeSubrange(buffer.startIndex...nl)
                guard let j = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      j["type"] as? String == "system", j["subtype"] as? String == "init" else { continue }
                done = true
                h.readabilityHandler = nil
                if p.isRunning { p.terminate() }          // that's all we needed
                let tools = (j["tools"] as? [String] ?? []).filter { $0.hasPrefix("mcp__") }
                let mcp = (j["mcp_servers"] as? [[String: Any]] ?? []).map { ($0["name"] as? String ?? "", $0["status"] as? String ?? "") }
                let skills = (j["skills"] as? [String]) ?? []
                Task { @MainActor in self?.finishScan(tools: tools, servers: mcp, skills: skills) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in
            if p.isRunning { p.terminate() }
            if self?.scanning == true { self?.scanning = false; self?.finishWaiters() }
        }
        do { try p.run() } catch { scanning = false; finishWaiters() }
    }

    private func finishScan(tools: [String], servers mcp: [(String, String)], skills sk: [String]) {
        func key(_ n: String) -> String { String(n.map { $0.isLetter || $0.isNumber ? $0 : "_" }) }
        var list: [Server] = mcp.map { (name, status) in
            let k = key(name)
            return Server(key: k, name: name, status: status, tools: tools.filter { $0.hasPrefix("mcp__\(k)__") })
        }
        // tools whose server wasn't listed by name
        let known = Set(list.map(\.key))
        for k in Set(tools.compactMap { $0.components(separatedBy: "__").dropFirst().first }) where !known.contains(k) {
            list.append(Server(key: k, name: k.replacingOccurrences(of: "_", with: " "), status: "connected", tools: tools.filter { $0.hasPrefix("mcp__\(k)__") }))
        }
        servers = list.sorted { ($0.tools.isEmpty ? 1 : 0, $0.name) < ($1.tools.isEmpty ? 1 : 0, $1.name) }
        var names = sk
        if names.isEmpty {     // older Claude Code: read the skills folder
            let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/skills")
            names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        }
        skills = names
        lastScan = Date(); scanning = false
        defer { finishWaiters() }
        let d = UserDefaults.standard
        d.set(try? JSONEncoder().encode(servers), forKey: "notch.connectors.servers")
        d.set(skills, forKey: "notch.connectors.skills")
        d.set(lastScan, forKey: "notch.connectors.lastScan")
    }
}

/// Settings: what background agents may do in each of the user's connected apps.
struct ConnectorsSettings: View {
    @ObservedObject var c = Connectors.shared
    var body: some View {
        if c.scanning {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Looking for your Claude connectors…").foregroundStyle(.secondary) }
        } else if c.servers.isEmpty {
            Text("No connected apps found. Add them in Claude (Settings → Connectors) or with `claude mcp add`, then check again.")
                .font(.notch(11.5)).foregroundStyle(.secondary)
        }
        ForEach(c.servers) { s in
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(Connectors.display(s.name))
                    Text(s.tools.isEmpty ? (s.status == "connected" ? "no tools" : s.status.replacingOccurrences(of: "-", with: " ")) : "\(s.tools.count) tools")
                        .font(.notch(10.5)).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("", selection: Binding(get: { c.level(s.key) }, set: { c.setLevel(s.key, $0); c.objectWillChange.send() })) {
                    ForEach(Connectors.Level.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented).frame(width: 150).disabled(s.tools.isEmpty)
            }
        }
        if !c.skills.isEmpty {
            Text("Your skills agents can use: " + c.skills.prefix(8).joined(separator: ", ") + (c.skills.count > 8 ? " +\(c.skills.count - 8) more" : ""))
                .font(.notch(11.5)).foregroundStyle(.secondary)
        }
        HStack {
            Text("Agents prepare drafts and changes. They never send, delete, post or pay through your apps.")
                .font(.notch(10.5)).foregroundStyle(.secondary)
            Spacer()
            Button(c.lastScan == nil ? "Find my apps" : "Check again") { c.scan() }.disabled(c.scanning)
        }
        .onAppear { if c.lastScan == nil || Date().timeIntervalSince(c.lastScan!) > 86_400 { c.scan() } }
    }
}

extension AgentsModule {
    /// The jail: a check that runs before every file write (even when the user's Claude runs in bypass mode) and
    /// refuses any path outside the agent's own folder. Without it an agent could write anywhere on the Mac.
    /// Notch's own skills (trip plans with a pointing map, research, websites, email, calendar, docs, trackers, CRM)
    /// ship in the app and are copied into each job's .claude/skills, where Claude Code finds them as project skills.
    /// The user's global ~/.claude/skills is never touched; a skill already in the folder is left as it is.
    static func installBundledSkills(into folder: URL) {
        guard let src = Bundle.main.resourceURL?.appendingPathComponent("Skills", isDirectory: true) else { return }
        let fm = FileManager.default
        let dest = folder.appendingPathComponent(".claude/skills", isDirectory: true)
        try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
        for name in (try? fm.contentsOfDirectory(atPath: src.path)) ?? [] where name.hasPrefix("notch-") {
            let to = dest.appendingPathComponent(name)
            if !fm.fileExists(atPath: to.path) { try? fm.copyItem(at: src.appendingPathComponent(name), to: to) }
        }
        if importAgentSkills { linkOtherAgentSkills(into: dest) }
    }

    /// Skills from the user's other agents come along too (on by default; Settings key notch.import.agentSkills):
    /// Hermes, OpenClaw, Codex, Gemini CLI and the shared ~/.agents standard folder. They nest skills in category folders;
    /// Claude Code only looks one level deep, so each skill folder is linked in flat (a symlink: nothing copied, always
    /// current, and agents can't write through it). Earlier sources win on a name clash, and names the user already has in
    /// ~/.claude/skills or that Notch ships are skipped, so nothing is listed twice.
    nonisolated static let otherAgentSkillSources: [(name: String, path: String)] = [
        ("Hermes", ".hermes/skills"), ("OpenClaw", ".openclaw/skills"), ("Codex", ".codex/skills"),
        ("Gemini CLI", ".gemini/skills"), ("Agent Skills", ".agents/skills")]

    static var importAgentSkills: Bool {
        UserDefaults.standard.object(forKey: "notch.import.agentSkills") as? Bool ?? true
    }

    nonisolated static func skillFolders(under relative: String) -> [URL] {
        let fm = FileManager.default
        let root = fm.homeDirectoryForCurrentUser.appendingPathComponent(relative, isDirectory: true)
        guard fm.fileExists(atPath: root.path),
              let walker = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        var found: [URL] = []
        for case let url as URL in walker {
            if walker.level > 5 { walker.skipDescendants(); continue }
            if url.lastPathComponent == "SKILL.md" { found.append(url.deletingLastPathComponent()) }
            if found.count >= 500 { break }
        }
        return found
    }

    /// "Hermes 165 · OpenClaw 28 · Codex 25" for Settings (only sources that exist).
    nonisolated static var otherAgentSkillSummary: String {
        otherAgentSkillSources.compactMap { src in
            let n = skillFolders(under: src.path).count
            return n > 0 ? "\(src.name) \(n)" : nil
        }.joined(separator: " · ")
    }

    static func linkOtherAgentSkills(into dest: URL) {
        let fm = FileManager.default
        let mine = Set((try? fm.contentsOfDirectory(atPath: fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/skills").path)) ?? [])
        var taken = Set((try? fm.contentsOfDirectory(atPath: dest.path)) ?? []).union(mine)
        for src in otherAgentSkillSources {
            for dir in skillFolders(under: src.path) {
                let name = dir.lastPathComponent
                guard !name.isEmpty, !name.hasPrefix("."), !taken.contains(name) else { continue }
                taken.insert(name)
                try? fm.createSymbolicLink(at: dest.appendingPathComponent(name), withDestinationURL: dir)
            }
        }
    }

    static var jailSettings: [String] {
        guard let js = Bundle.main.url(forResource: "agent-jail", withExtension: "js")?.path else { return [] }
        let hook: [String: Any] = ["hooks": ["PreToolUse": [["matcher": "Write|Edit|MultiEdit|NotebookEdit",
                                                           "hooks": [["type": "command", "command": "/usr/bin/osascript -l JavaScript '\(js)'"]]]]]]
        guard let d = try? JSONSerialization.data(withJSONObject: hook), let str = String(data: d, encoding: .utf8) else { return [] }
        return ["--settings", str]
    }
}


/// Settings row: bring skills from the user's other agents (Hermes, OpenClaw, Codex, Gemini CLI, ~/.agents) into agent jobs.
struct ImportSkillsToggle: View {
    @AppStorage("notch.import.agentSkills") private var on = true
    @State private var found = ""
    var body: some View {
        Toggle(isOn: $on) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Agents use skills from my other agents")
                Text(found.isEmpty ? "Hermes, OpenClaw, Codex and Gemini CLI skills are linked in when present. Your Claude Code skills always work."
                     : "Found: \(found). Linked in read-only; your Claude Code skills always work.")
                    .font(.notch(11)).foregroundStyle(.secondary)
            }
        }
        .task { let s = await Task.detached { AgentsModule.otherAgentSkillSummary }.value; found = s }
    }
}
