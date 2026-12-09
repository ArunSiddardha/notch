//
//  TimeTrackingModule.swift
//  Automatic app time (which app is in front) plus named manual sessions.
//  All local: JSON files in ~/Library/Application Support/Notch. App names only,
//  never window titles.
//

import AppKit
import SwiftUI

struct TrackSession: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var start: Date
    var end: Date?
    var seconds: Double { (end ?? Date()).timeIntervalSince(start) }
}

struct TrackDay: Codable {
    var date: String
    var apps: [String: Double] = [:]
    var paths: [String: String] = [:]
    var sessions: [TrackSession] = []
}

enum TrackFmt {
    static func human(_ s: Double) -> String {
        let m = Int((s / 60).rounded())
        if m < 1 { return s >= 1 ? "<1 min" : "0 min" }
        if m < 60 { return "\(m) min" }
        let h = m / 60, r = m % 60
        return r == 0 ? "\(h) h" : "\(h) h \(r) min"
    }
    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    static func key(_ d: Date) -> String { dayFormatter.string(from: d) }
}

@MainActor
final class TimeTrackingModule: NotchModule {
    let id = "timetracking"
    let title = "Time"
    let symbol = "clock"

    @Published private(set) var day: TrackDay
    private var timer: Timer?
    private var lastSample = Date()
    private var lastSave = Date()

    init() {
        day = TimeTrackingModule.load(TrackFmt.key(Date())) ?? TrackDay(date: TrackFmt.key(Date()))
    }

    // MARK: Storage

    private static var dir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        return base.appendingPathComponent("Notch", isDirectory: true)
    }

    private static func file(_ key: String) -> URL { dir.appendingPathComponent("time-\(key).json") }

    private static func load(_ key: String) -> TrackDay? {
        guard let data = try? Data(contentsOf: file(key)) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(TrackDay.self, from: data)
    }

    private func save() {
        try? FileManager.default.createDirectory(at: TimeTrackingModule.dir, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(day) { try? data.write(to: TimeTrackingModule.file(day.date), options: .atomic) }
        lastSave = Date()
    }

    // MARK: Sampling

    func start() {
        lastSample = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.save() }
        }
    }

    private func screenLocked() -> Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (d["CGSSessionScreenIsLocked"] as? Bool) == true
    }

    private func sample() {
        let now = Date()
        let elapsed = min(now.timeIntervalSince(lastSample), 10)
        lastSample = now

        // Day rollover.
        let key = TrackFmt.key(now)
        if key != day.date {
            save()
            let carry = day.sessions.filter { $0.end == nil }
            day = TimeTrackingModule.load(key) ?? TrackDay(date: key)
            if !carry.isEmpty && !day.sessions.contains(where: { $0.end == nil }) { day.sessions.append(contentsOf: carry) }
        }

        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if idle <= 120, !screenLocked(), let app = NSWorkspace.shared.frontmostApplication {
            let name = app.localizedName ?? app.bundleIdentifier ?? "Unknown"
            day.apps[name, default: 0] += elapsed
            if day.paths[name] == nil, let p = app.bundleURL?.path { day.paths[name] = p }
        }
        objectWillChange.send()
        if now.timeIntervalSince(lastSave) > 30 { save() }
    }

    // MARK: Manual sessions

    var running: TrackSession? { day.sessions.last(where: { $0.end == nil }) }

    var totalSeconds: Double { day.apps.values.reduce(0, +) }

    var topApps: [(name: String, seconds: Double)] {
        day.apps.sorted { $0.value > $1.value }.prefix(4).map { ($0.key, $0.value) }
    }

    @discardableResult
    func startSession(_ name: String) -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = clean.isEmpty ? "Work" : clean
        var note = ""
        if let r = stopSession() { note = "Stopped \"\(r.name)\" after \(TrackFmt.human(r.seconds)). " }
        day.sessions.append(TrackSession(name: label, start: Date()))
        save()
        objectWillChange.send()
        return note + "Started tracking \"\(label)\"."
    }

    @discardableResult
    func stopSession() -> TrackSession? {
        guard let i = day.sessions.lastIndex(where: { $0.end == nil }) else { return nil }
        day.sessions[i].end = Date()
        save()
        objectWillChange.send()
        return day.sessions[i]
    }

    // MARK: Summaries

    private func summary(_ d: TrackDay) -> String {
        let total = d.apps.values.reduce(0, +)
        if total < 1 && d.sessions.isEmpty { return "Nothing tracked yet." }
        var lines = ["Active time: \(TrackFmt.human(total))."]
        let top = d.apps.sorted { $0.value > $1.value }.prefix(4)
        if !top.isEmpty { lines.append("Top apps: " + top.map { "\($0.key) \(TrackFmt.human($0.value))" }.joined(separator: ", ") + ".") }
        if !d.sessions.isEmpty {
            lines.append("Sessions: " + d.sessions.map { "\($0.name) \(TrackFmt.human($0.seconds))" + ($0.end == nil ? " (running)" : "") }.joined(separator: ", ") + ".")
        }
        return lines.joined(separator: "\n")
    }

    private func week() -> String {
        let cal = Calendar.current
        let f = DateFormatter(); f.dateFormat = "EEE d MMM"
        var lines: [String] = []
        for back in 0..<7 {
            guard let date = cal.date(byAdding: .day, value: -back, to: Date()) else { continue }
            let key = TrackFmt.key(date)
            let d = key == day.date ? day : TimeTrackingModule.load(key)
            let total = d?.apps.values.reduce(0, +) ?? 0
            lines.append("\(f.string(from: date)): \(total < 1 ? "no data" : TrackFmt.human(total))")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Surfaces

    var livePriority: Int { running != nil ? 12 : 0 }

    var compactLeading: AnyView? {
        guard let r = running else { return nil }
        return AnyView(TrackLeading(name: r.name))
    }

    var compactTrailing: AnyView? {
        guard let r = running else { return nil }
        return AnyView(TrackElapsed(start: r.start, size: 12))
    }

    var card: AnyView? { AnyView(TrackCard(module: self)) }

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "track.start", help: "Start a named time-tracking session. args: task name, e.g. 'client proposal'") { [weak self] a in
                self?.startSession(a) ?? "Time tracking unavailable."
            },
            ModuleCommand(name: "track.stop", help: "Stop the running time-tracking session and report its duration. args: none") { [weak self] _ in
                guard let r = self?.stopSession() else { return "No session is running." }
                return "Stopped \"\(r.name)\". Duration \(TrackFmt.human(r.seconds))."
            },
            ModuleCommand(name: "track.today", help: "Summary of today: active time, top apps, sessions. args: none") { [weak self] _ in
                guard let self else { return "Time tracking unavailable." }
                return self.summary(self.day)
            },
            ModuleCommand(name: "track.week", help: "Active time per day for the last 7 days. args: none") { [weak self] _ in
                self?.week() ?? "Time tracking unavailable."
            }
        ]
    }
}

// MARK: - Views

private struct TrackLeading: View {
    let name: String
    @State private var on = false
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Color(nsColor: .systemRed)).frame(width: 7, height: 7)
                .opacity(on ? 1 : 0.35)
                .onAppear { withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { on = true } }
        }
        .help(name)                                       // no words in the closed notch; the name shows on hover
    }
}

private struct TrackElapsed: View {
    let start: Date
    let size: CGFloat
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            Text(NotchStyle.clock(max(0, Int(ctx.date.timeIntervalSince(start)))))
                .font(NotchStyle.number(size))
                .foregroundStyle(.white)
        }
    }
}

private enum TrackIcons {
    static var cache: [String: NSImage] = [:]
    static func icon(_ path: String?) -> NSImage? {
        guard let path else { return nil }
        if let i = cache[path] { return i }
        let i = NSWorkspace.shared.icon(forFile: path)
        cache[path] = i
        return i
    }
}

private let trackPalette: [Color] = [
    NotchStyle.mint, Color(nsColor: .systemBlue),
    Color(nsColor: .systemOrange), Color(nsColor: .systemPurple)
]

private struct TrackBar: View {
    let apps: [(name: String, seconds: Double)]
    let total: Double
    var body: some View {
        GeometryReader { geo in
            let sum = max(total, apps.reduce(0) { $0 + $1.seconds }, 1)
            HStack(spacing: 2) {
                ForEach(Array(apps.enumerated()), id: \.offset) { i, a in
                    Capsule().fill(trackPalette[i % trackPalette.count].opacity(0.8))
                        .frame(width: max(4, (geo.size.width - 6) * a.seconds / sum))
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 6)
        .background(Capsule().fill(Color.white.opacity(0.08)))
        .clipShape(Capsule())
        .animation(NotchStyle.spring, value: total)
    }
}

private struct TrackCard: View {
    @ObservedObject var module: TimeTrackingModule
    @State private var draft = ""

    var body: some View {
        NotchStyle.card {
            VStack(alignment: .leading, spacing: 10) {
                NotchStyle.heading("clock", "Screen time")
                Text(TrackFmt.human(module.totalSeconds))
                    .font(NotchStyle.number(20, .semibold)).foregroundStyle(.white)
                let apps = module.topApps
                if apps.isEmpty {
                    Text("Tracking starts as you work.").font(.system(size: 12)).foregroundStyle(NotchStyle.secondary)
                } else {
                    TrackBar(apps: apps, total: module.totalSeconds)
                    HStack(spacing: 10) {
                        ForEach(Array(apps.enumerated()), id: \.offset) { i, a in
                            HStack(spacing: 4) {
                                if let img = TrackIcons.icon(module.day.paths[a.name]) {
                                    Image(nsImage: img).resizable().frame(width: 16, height: 16)
                                } else {
                                    Circle().fill(trackPalette[i % trackPalette.count].opacity(0.8)).frame(width: 8, height: 8)
                                }
                                Text(TrackFmt.human(a.seconds)).font(NotchStyle.number(10.5, .regular))
                                    .foregroundStyle(NotchStyle.secondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
                sessionArea
            }
        }
        .animation(NotchStyle.spring, value: module.running)
    }

    @ViewBuilder private var sessionArea: some View {
        if let r = module.running {
            HStack(spacing: 10) {
                Circle().fill(Color.red).frame(width: 7, height: 7)
                Text(r.name).font(.system(size: 13, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                Spacer(minLength: 4)
                TrackElapsed(start: r.start, size: 13)
                Button { module.stopSession() } label: {
                    Image(systemName: "stop.fill").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color.white.opacity(0.16)))
                }
                .buttonStyle(.plain)
                .help("Stop")
            }
            .frame(minHeight: 28)
        } else {
            HStack(spacing: 8) {
                TextField("What are you working on?", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5)).foregroundStyle(.white)
                    .padding(.horizontal, 10).frame(minHeight: 28)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
                    .onSubmit(begin)
                Button(action: begin) {
                    Text("Start").font(.system(size: 12, weight: .semibold)).foregroundStyle(.black)
                        .padding(.horizontal, 12).frame(minHeight: 28)
                        .background(Capsule().fill(Color.white))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func begin() {
        module.startSession(draft)
        draft = ""
    }
}
