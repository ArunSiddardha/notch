//
//  TimersModule.swift
//  Multiple named countdown timers. Ticks once a second only while one runs.
//

import AppKit
import SwiftUI
import UserNotifications

private struct TimersItem: Identifiable, Equatable {
    enum State: String { case running, paused, done }
    let id: UUID
    var label: String
    var total: TimeInterval
    var state: State
    var end: Date?            // running
    var left: TimeInterval    // paused
    var doneAt: Date?

    func remaining(_ now: Date) -> TimeInterval {
        switch state {
        case .running: return max(0, (end ?? now).timeIntervalSince(now))
        case .paused: return left
        case .done: return 0
        }
    }
    func progress(_ now: Date) -> Double {
        guard total > 0 else { return 0 }
        return state == .done ? 1 : remaining(now) / total   // full ring that empties, like iPhone
    }
}

private struct TimersSaved: Codable {
    var id: String; var label: String; var total: Double
    var end: Double?; var left: Double?
}

@MainActor
final class TimersModule: NotchModule {
    let id = "timers"
    let title = "Timers"
    let symbol = "timer"

    private var items: [TimersItem] = [] { didSet { objectWillChange.send() } }
    private var now = Date() { didSet { objectWillChange.send() } }
    private var ticker: Timer?
    private var askedNotifications = false
    private let defaultsKey = "notch.timers.v1"

    // MARK: NotchModule

    var livePriority: Int {
        if items.contains(where: { $0.state == .done }) { return 30 }
        let running = items.filter { $0.state == .running }
        guard !running.isEmpty else { return 0 }
        let least = running.map { $0.remaining(now) }.min() ?? 99
        return least <= 10 ? 30 : 20
    }

    private var featured: TimersItem? {
        if let d = items.first(where: { $0.state == .done }) { return d }
        return items.filter { $0.state == .running }.min { $0.remaining(now) < $1.remaining(now) }
    }

    var compactLeading: AnyView? {
        guard let t = featured else { return nil }
        return AnyView(TimersCompactLeading(progress: t.progress(now), done: t.state == .done))
    }

    var compactTrailing: AnyView? {
        guard let t = featured else { return nil }
        if t.state == .done { return AnyView(Image(systemName: "checkmark.circle.fill").font(.system(size: 14, weight: .semibold))
            .symbolRenderingMode(.palette).foregroundStyle(.white, NotchStyle.mint).help("Done")) }
        return AnyView(
            Text(NotchStyle.clock(Int(ceil(t.remaining(now)))))
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .monospacedDigit().minimumScaleFactor(0.75)
                .foregroundStyle(t.state == .done ? NotchStyle.mint : .white)
                .lineLimit(1)
        )
    }

    var card: AnyView? { AnyView(TimersCard(module: self)) }
    var quiet: Bool { livePriority == 0 }

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "timer.start",
                          help: "Start a countdown timer. args: duration like '10m', '90s', '1h30m', '25 min' or '1:30', then an optional label, e.g. '10m tea'") { [weak self] a in
                self?.startCommand(a) ?? "Timers unavailable."
            },
            ModuleCommand(name: "timer.cancel",
                          help: "Cancel a timer. args: its label, or empty for the most recent one") { [weak self] a in
                self?.cancelCommand(a) ?? "Timers unavailable."
            },
            ModuleCommand(name: "timer.list",
                          help: "List the timers and how long each has left. args: none") { [weak self] _ in
                self?.listCommand() ?? "Timers unavailable."
            },
        ]
    }

    func start() {
        load()
        updateTicker()
    }

    // MARK: Actions

    fileprivate func add(seconds: TimeInterval, label: String) {
        askNotificationsOnce()
        now = Date()
        let t = TimersItem(id: UUID(), label: label, total: seconds, state: .running,
                           end: Date().addingTimeInterval(seconds), left: seconds, doneAt: nil)
        withAnimation(NotchStyle.spring) { items.append(t) }
        save(); updateTicker()
    }

    fileprivate func toggle(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let n = Date()
        withAnimation(NotchStyle.spring) {
            switch items[i].state {
            case .running:
                items[i].left = items[i].remaining(n); items[i].state = .paused; items[i].end = nil
            case .paused:
                items[i].end = n.addingTimeInterval(items[i].left); items[i].state = .running
            case .done: items.remove(at: i)
            }
        }
        save(); updateTicker()
    }

    fileprivate func remove(_ id: UUID) {
        withAnimation(NotchStyle.spring) { items.removeAll { $0.id == id } }
        save(); updateTicker()
    }

    fileprivate var all: [TimersItem] { items }
    fileprivate var clockNow: Date { now }

    // MARK: Ticking

    private func updateTicker() {
        let needs = items.contains { $0.state == .running || $0.state == .done }
        if needs, ticker == nil {
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            RunLoop.main.add(t, forMode: .common)
            ticker = t
        } else if !needs {
            ticker?.invalidate(); ticker = nil
        }
    }

    private func tick() {
        let n = Date()
        var changed = false
        for i in items.indices {
            if items[i].state == .running, let e = items[i].end, e <= n {
                items[i].state = .done; items[i].doneAt = n; items[i].end = nil
                finished(items[i]); changed = true
            }
        }
        let before = items.count
        items.removeAll { $0.state == .done && ($0.doneAt.map { n.timeIntervalSince($0) >= 10 } ?? true) }
        if items.count != before { changed = true }
        now = n
        if changed { save() }
        updateTicker()
    }

    private func finished(_ t: TimersItem) {
        NSSound(named: "Glass")?.play()
        guard Bundle.main.bundleIdentifier != nil else { return }
        let c = UNMutableNotificationContent()
        c.title = t.label.isEmpty ? "Timer finished" : t.label
        c.body = t.label.isEmpty ? "Your timer is done." : "Your timer is done."
        c.sound = nil
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: t.id.uuidString, content: c, trigger: nil))
    }

    private func askNotificationsOnce() {
        guard !askedNotifications, Bundle.main.bundleIdentifier != nil else { return }
        askedNotifications = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    // MARK: Persistence

    private func save() {
        let rows = items.compactMap { t -> TimersSaved? in
            switch t.state {
            case .running: return TimersSaved(id: t.id.uuidString, label: t.label, total: t.total, end: t.end?.timeIntervalSince1970, left: nil)
            case .paused: return TimersSaved(id: t.id.uuidString, label: t.label, total: t.total, end: nil, left: t.left)
            case .done: return nil
            }
        }
        if let d = try? JSONEncoder().encode(rows) { UserDefaults.standard.set(d, forKey: defaultsKey) }
    }

    private func load() {
        guard let d = UserDefaults.standard.data(forKey: defaultsKey),
              let rows = try? JSONDecoder().decode([TimersSaved].self, from: d) else { return }
        let n = Date()
        var out: [TimersItem] = []
        for r in rows {
            let uid = UUID(uuidString: r.id) ?? UUID()
            if let e = r.end {
                let end = Date(timeIntervalSince1970: e)
                if end > n {
                    out.append(TimersItem(id: uid, label: r.label, total: r.total, state: .running, end: end, left: end.timeIntervalSince(n), doneAt: nil))
                } else if n.timeIntervalSince(end) < 60 {
                    out.append(TimersItem(id: uid, label: r.label, total: r.total, state: .done, end: nil, left: 0, doneAt: n))
                }
            } else if let l = r.left {
                out.append(TimersItem(id: uid, label: r.label, total: r.total, state: .paused, end: nil, left: l, doneAt: nil))
            }
        }
        items = out
    }

    // MARK: Commands

    private func startCommand(_ args: String) -> String {
        guard let p = TimersParse.parse(args), p.seconds >= 1 else {
            return "Couldn't read a duration. Try '10m', '90s', '1h30m' or '1:30', then an optional label."
        }
        add(seconds: p.seconds, label: p.label)
        return "Started a \(TimersParse.spoken(p.seconds)) timer\(p.label.isEmpty ? "" : " for \(p.label)")."
    }

    private func cancelCommand(_ args: String) -> String {
        let q = args.trimmingCharacters(in: .whitespaces).lowercased()
        let target: TimersItem?
        if q.isEmpty { target = items.last }
        else { target = items.last { $0.label.lowercased().contains(q) } }
        guard let t = target else { return q.isEmpty ? "No timers are running." : "No timer called \(q)." }
        remove(t.id)
        return "Cancelled \(t.label.isEmpty ? "the timer" : t.label)."
    }

    private func listCommand() -> String {
        let n = Date()
        let live = items.filter { $0.state != .done }
        if live.isEmpty { return "No timers." }
        return live.map {
            let name = $0.label.isEmpty ? "Timer" : $0.label
            return "\(name): \(NotchStyle.clock(Int(ceil($0.remaining(n)))))\($0.state == .paused ? " (paused)" : "")"
        }.joined(separator: "; ")
    }
}

// MARK: - Parsing

private enum TimersParse {
    static func parse(_ raw: String) -> (seconds: TimeInterval, label: String)? {
        var text = raw
        var total: TimeInterval = 0
        var found = false
        let ns = text as NSString
        let unit = try! NSRegularExpression(
            pattern: #"(\d+(?:\.\d+)?)\s*(hours?|hrs?|h|minutes?|mins?|m|seconds?|secs?|s)\b"#,
            options: .caseInsensitive)
        let matches = unit.matches(in: text, range: NSRange(location: 0, length: ns.length))
        if !matches.isEmpty {
            for m in matches {
                let v = Double(ns.substring(with: m.range(at: 1))) ?? 0
                let u = ns.substring(with: m.range(at: 2)).lowercased()
                total += u.hasPrefix("h") ? v * 3600 : (u.hasPrefix("m") ? v * 60 : v)
            }
            for m in matches.reversed() { text = (text as NSString).replacingCharacters(in: m.range, with: " ") }
            found = true
        } else if let c = try? NSRegularExpression(pattern: #"\b(\d{1,3}):(\d{2})\b"#),
                  let m = c.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
            total = (Double(ns.substring(with: m.range(at: 1))) ?? 0) * 60 + (Double(ns.substring(with: m.range(at: 2))) ?? 0)
            text = ns.replacingCharacters(in: m.range, with: " ")
            found = true
        } else if let b = try? NSRegularExpression(pattern: #"\b(\d+)\b"#),
                  let m = b.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
            total = (Double(ns.substring(with: m.range(at: 1))) ?? 0) * 60
            text = ns.replacingCharacters(in: m.range, with: " ")
            found = true
        }
        guard found else { return nil }
        var words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let filler: Set<String> = ["for", "a", "an", "timer", "called", "named", "set", "of", "and"]
        while let f = words.first, filler.contains(f.lowercased()) { words.removeFirst() }
        while let l = words.last, filler.contains(l.lowercased()) { words.removeLast() }
        return (total, words.joined(separator: " "))
    }

    static func spoken(_ s: TimeInterval) -> String {
        let t = Int(s.rounded())
        let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
        var parts: [String] = []
        if h > 0 { parts.append("\(h) hour\(h == 1 ? "" : "s")") }
        if m > 0 { parts.append("\(m) minute\(m == 1 ? "" : "s")") }
        if sec > 0 { parts.append("\(sec) second\(sec == 1 ? "" : "s")") }
        return parts.joined(separator: " ")
    }
}

// MARK: - Views

private struct TimersRing: View {
    var progress: Double
    var size: CGFloat
    var line: CGFloat
    var done = false
    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.16), lineWidth: line)
            Circle()
                .trim(from: 0, to: max(0.001, min(1, progress)))
                .stroke(NotchStyle.mint, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 1), value: progress)
            if done {
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.4, weight: .bold))
                    .foregroundStyle(NotchStyle.mint)
            }
        }
        .frame(width: size, height: size)
    }
}

private struct TimersCompactLeading: View {
    var progress: Double
    var done: Bool
    var body: some View { TimersRing(progress: progress, size: 16, line: 2.4, done: done) }
}

private struct TimersChip: View {
    var title: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(minHeight: 28)
                .background(Capsule().fill(Color.white.opacity(0.10)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Start a \(title) timer")
    }
}

private struct TimersCircleButton: View {
    var symbol: String
    var label: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.white.opacity(0.12)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private struct TimersRow: View {
    let item: TimersItem
    let now: Date
    let module: TimersModule
    var body: some View {
        HStack(spacing: 10) {
            TimersRing(progress: item.progress(now), size: 30, line: 3, done: item.state == .done)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.label.isEmpty ? "Timer" : item.label)
                    .font(.system(size: 11.5))
                    .foregroundStyle(NotchStyle.secondary)
                    .lineLimit(1)
                if item.state == .done {
                    Text("Done")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(NotchStyle.mint)
                } else {
                    Text(NotchStyle.clock(Int(ceil(item.remaining(now)))))
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(item.state == .paused ? NotchStyle.secondary : .white)
                }
            }
            Spacer(minLength: 4)
            if item.state != .done {
                TimersCircleButton(symbol: item.state == .running ? "pause.fill" : "play.fill",
                                   label: item.state == .running ? "Pause" : "Resume") { module.toggle(item.id) }
            }
            TimersCircleButton(symbol: "xmark", label: "Cancel timer") { module.remove(item.id) }
        }
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
    }
}

private struct TimersCard: View {
    @ObservedObject var module: TimersModule
    var body: some View {
        NotchStyle.card {
            VStack(alignment: .leading, spacing: 10) {
                NotchStyle.heading("timer", "Timers")
                let items = module.all
                if items.isEmpty {
                    Text("No timers running")
                        .font(.system(size: 13))
                        .foregroundStyle(NotchStyle.secondary)
                } else {
                    ForEach(items) { t in TimersRow(item: t, now: module.clockNow, module: module) }
                }
                HStack(spacing: 6) {
                    TimersChip(title: "5 min") { module.add(seconds: 300, label: "") }
                    TimersChip(title: "10 min") { module.add(seconds: 600, label: "") }
                    TimersChip(title: "25 min") { module.add(seconds: 1500, label: "") }
                }
            }
            .animation(NotchStyle.spring, value: module.all)
        }
    }
}
