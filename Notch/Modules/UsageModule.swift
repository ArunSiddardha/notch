//
//  UsageModule.swift
//  Token use, measured for every task: each answer (all its rounds) and each background agent.
//  Numbers come straight from Claude Code's own result event (tokens in, read from cache, written to cache,
//  out, the API-equivalent cost and the time). Kept in ~/Library/Application Support/Notch/usage.jsonl so we
//  can see what each kind of task costs and keep making Notch deliver more per token.
//

import SwiftUI

struct TokenUsage: Codable, Equatable {
    var input = 0, cacheRead = 0, cacheWrite = 0, output = 0
    var cost = 0.0            // API-equivalent USD (on a Claude plan this is what it would cost, not a bill)
    var seconds = 0.0
    var calls = 0

    init() {}
    /// From a Claude Code `result` event.
    init?(result r: [String: Any]) {
        guard let u = r["usage"] as? [String: Any] else { return nil }
        func n(_ k: String) -> Int { (u[k] as? NSNumber)?.intValue ?? 0 }
        input = n("input_tokens"); cacheRead = n("cache_read_input_tokens"); cacheWrite = n("cache_creation_input_tokens")
        output = n("output_tokens")
        cost = (r["total_cost_usd"] as? NSNumber)?.doubleValue ?? 0
        seconds = ((r["duration_ms"] as? NSNumber)?.doubleValue ?? 0) / 1000
        calls = 1
    }
    static func + (a: TokenUsage, b: TokenUsage) -> TokenUsage {
        var c = a
        c.input += b.input; c.cacheRead += b.cacheRead; c.cacheWrite += b.cacheWrite; c.output += b.output
        c.cost += b.cost; c.seconds += b.seconds; c.calls += b.calls
        return c
    }
    var totalIn: Int { input + cacheRead + cacheWrite }
    var total: Int { totalIn + output }
    var cachedShare: Double { totalIn == 0 ? 0 : Double(cacheRead) / Double(totalIn) }

    /// $0.0042 → "$0.004", $0.27 → "$0.27": small costs stay visible instead of rounding to $0.00.
    static func money(_ d: Double) -> String { d < 0.01 ? String(format: "$%.3f", d) : String(format: "$%.2f", d) }
    static func k(_ n: Int) -> String { n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1e6) : n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)" }
    /// "42k in (93% cached) · 1.6k out · ≈$0.03 · 11 s"
    var line: String {
        var s = "\(Self.k(totalIn)) in"
        if totalIn > 0 { s += " (\(Int((cachedShare * 100).rounded()))% cached)" }
        s += " · \(Self.k(output)) out"
        if cost > 0 { s += String(format: " · ≈$%.3f", cost) }
        if seconds > 0 { s += " · \(Int(seconds.rounded())) s" }
        return s
    }
}

struct UsageEntry: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var kind: String          // "answer" | "agent"
    var title: String
    var model: String
    var usage: TokenUsage
}

@MainActor
final class UsageLog: ObservableObject {
    static let shared = UsageLog()
    @Published private(set) var today: [UsageEntry] = []
    /// The answer being worked on right now: every Claude call it makes adds in here.
    private(set) var current = TokenUsage()
    private var currentTitle = "", currentModel = ""

    private static var file: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Notch", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("usage.jsonl")
    }

    private init() { load() }

    /// Start counting a new answer.
    func begin(_ title: String) { current = TokenUsage(); currentTitle = String(title.prefix(60)); currentModel = "" }
    /// One Claude call finished (any purpose: answer rounds, a redraw, a zoom).
    func add(_ u: TokenUsage, model: String) { current = current + u; if currentModel.isEmpty { currentModel = model } }
    /// The answer is complete: save it and return its totals.
    @discardableResult
    func finish() -> TokenUsage {
        let u = current
        if u.calls > 0 { record(UsageEntry(kind: "answer", title: currentTitle, model: currentModel, usage: u)) }
        current = TokenUsage()
        return u
    }
    func recordAgent(title: String, usage: TokenUsage) {
        record(UsageEntry(kind: "agent", title: title, model: "sonnet", usage: usage))
    }
    /// Small background calls (learning from chats, …): counted too, so nothing Notch spends is hidden.
    func recordBackground(kind: String, title: String, usage: TokenUsage) {
        record(UsageEntry(kind: kind, title: title, model: "haiku", usage: usage))
    }

    /// A simple ask handled on the Mac with no model call: 0 tokens, shown so the user sees what it saved.
    func recordInstant(title: String, seconds: Double) {
        var u = TokenUsage(); u.seconds = seconds
        record(UsageEntry(kind: "instant", title: String(title.prefix(60)), model: "on-device", usage: u))
    }

    private func record(_ e: UsageEntry) {
        if AppDelegate.devRun { return }                  // test copies never count toward the user's numbers
        today.append(e)
        if let d = try? JSONEncoder().encode(e), var s = String(data: d, encoding: .utf8) {
            s += "\n"
            if let h = try? FileHandle(forWritingTo: Self.file) { h.seekToEndOfFile(); h.write(Data(s.utf8)); try? h.close() }
            else { try? s.write(to: Self.file, atomically: true, encoding: .utf8) }
        }
    }

    private func load() {
        guard let text = try? String(contentsOf: Self.file, encoding: .utf8) else { return }
        let cal = Calendar.current
        today = text.split(separator: "\n").suffix(2000).compactMap { try? JSONDecoder().decode(UsageEntry.self, from: Data($0.utf8)) }
            .filter { cal.isDateInToday($0.date) }
    }

    var totals: TokenUsage { today.map(\.usage).reduce(TokenUsage(), +) }
    func average(_ kind: String) -> TokenUsage? {
        let xs = today.filter { $0.kind == kind }
        guard !xs.isEmpty else { return nil }
        let t = xs.map(\.usage).reduce(TokenUsage(), +)
        var a = TokenUsage()
        a.input = t.input / xs.count; a.cacheRead = t.cacheRead / xs.count; a.cacheWrite = t.cacheWrite / xs.count
        a.output = t.output / xs.count; a.cost = t.cost / Double(xs.count); a.seconds = t.seconds / Double(xs.count); a.calls = 1
        return a
    }
}

/// Home card: today's token use, per task, so we can see what each answer and agent really costs.
@MainActor
final class UsageModule: NotchModule {
    let id = "usage"
    let title = "Token use"
    let symbol = "gauge.with.dots.needle.50percent"
    var livePriority: Int { 0 }
    var compactLeading: AnyView? { nil }
    var compactTrailing: AnyView? { nil }
    var card: AnyView? { AnyView(UsageCard(log: UsageLog.shared)) }
    var quiet: Bool { UsageLog.shared.today.isEmpty }
    var commands: [ModuleCommand] {
        [ModuleCommand(name: "usage.today", help: "How many tokens Notch used today, per answer and per agent.") { _ in
            let log = UsageLog.shared, t = log.totals
            var s = "Today: \(log.today.count) tasks, \(t.line)."
            if let a = log.average("answer") { s += " Average answer: \(a.line)." }
            if let a = log.average("agent") { s += " Average agent: \(a.line)." }
            return s
        }]
    }
    private var bag: Any?
    func start() { bag = UsageLog.shared.objectWillChange.sink { [weak self] _ in DispatchQueue.main.async { self?.objectWillChange.send() } } }
}

private struct UsageCard: View {
    @ObservedObject var log: UsageLog
    var body: some View {
        NotchStyle.card {
            VStack(alignment: .leading, spacing: 9) {
                NotchStyle.heading("gauge.with.dots.needle.50percent", "Token use today")
                let t = log.totals
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(TokenUsage.k(t.total)).font(NotchStyle.number(24)).foregroundStyle(.white)
                    Text("tokens · \(log.today.count) task\(log.today.count == 1 ? "" : "s")").font(.system(size: 12)).foregroundStyle(NotchStyle.secondary)
                }
                // how much came free from the cache: the bigger the mint part, the cheaper each answer
                GeometryReader { g in
                    HStack(spacing: 2) {
                        Capsule().fill(NotchStyle.accent).frame(width: max(2, g.size.width * t.cachedShare))
                        Capsule().fill(Color.white.opacity(0.18))
                    }
                }
                .frame(height: 5)
                Text("\(Int((t.cachedShare * 100).rounded()))% read from cache · \(TokenUsage.k(t.output)) written" + (t.cost > 0 ? " · ≈" + TokenUsage.money(t.cost) : ""))
                    .font(.system(size: 11.5)).foregroundStyle(NotchStyle.secondary)
                if let a = log.average("answer") {
                    row("Per answer", a)
                }
                if let a = log.average("agent") {
                    row("Per agent task", a)
                }
                let instant = log.today.filter { $0.kind == "instant" }.count
                if instant > 0 {
                    HStack {
                        Text("Instant (on this Mac)").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
                        Spacer()
                        Text("\(instant) ask\(instant == 1 ? "" : "s") · 0 tokens").font(NotchStyle.number(12, .medium)).foregroundStyle(NotchStyle.mint)
                    }
                }
                if let a = log.average("learning") {
                    row("Learning (background)", a)
                }
                if let heavy = log.today.max(by: { $0.usage.total < $1.usage.total }), log.today.count > 1 {
                    Text("Heaviest: \(heavy.title) · \(TokenUsage.k(heavy.usage.total))")
                        .font(.system(size: 11.5)).foregroundStyle(NotchStyle.secondary).lineLimit(1)
                }
            }
        }
    }
    private func row(_ label: String, _ u: TokenUsage) -> some View {
        HStack {
            Text(label).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
            Spacer()
            Text("\(TokenUsage.k(u.total)) · \(Int(u.seconds.rounded())) s" + (u.cost > 0 ? String(format: " · ≈$%.3f", u.cost) : ""))
                .font(NotchStyle.number(12, .medium)).foregroundStyle(.white.opacity(0.75))
        }
    }
}
