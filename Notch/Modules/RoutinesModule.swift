//
//  RoutinesModule.swift
//  Things Notch does on repeat: "every weekday at 9 summarise my unread email", "every Monday at 8 plan my week".
//  Each run is a background agent (same rules, same apps the user allowed) and ends with the finish card.
//  Runs on this Mac while it's awake and Notch is open; a run missed while the Mac slept is caught up on wake if it
//  is less than 3 hours late. Stored in ~/Library/Application Support/Notch/routines.json. Our own design.
//

import AppKit
import SwiftUI

struct Routine: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var brief: String
    var when: String               // as the user/AI wrote it: "every weekday at 9:00"
    var paused = false
    var lastRun: Date?
    var nextRun: Date?
}

@MainActor
final class RoutinesModule: NotchModule {
    let id = "routines"
    let title = "Routines"
    let symbol = "repeat"
    @Published private(set) var routines: [Routine] = []
    private weak var agents: AgentsModule?
    private var timer: Timer?

    init(agents: AgentsModule) {
        self.agents = agents
        load()
        recompute()
    }

    var livePriority: Int { 0 }
    var compactLeading: AnyView? { nil }
    var compactTrailing: AnyView? { nil }
    var card: AnyView? { routines.isEmpty ? nil : AnyView(RoutinesCard(module: self)) }
    var quiet: Bool { routines.isEmpty }

    func start() {
        timer?.invalidate()
        if AppDelegate.devRun { return }                  // a test copy must never run the user's routines a second time
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common)
        timer = t
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        tick()
    }

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "routine.add", help: "Make something run on repeat as a background agent. args: 'when | name | full brief', where when is one of: 'every day at 9:00', 'every weekday at 8:30', 'every weekend at 10', 'every monday,thursday at 18:00', 'every 3 hours', 'every hour'. Use 24-hour times. The brief must be complete and specific (what to check, what to make, where to save).") { [weak self] a in
                self?.add(a) ?? ""
            },
            ModuleCommand(name: "routine.list", help: "List the user's routines with their next run.") { [weak self] _ in
                guard let self, !self.routines.isEmpty else { return "No routines yet." }
                return self.routines.enumerated().map { "\($0.offset + 1). \($0.element.name): \($0.element.when)\($0.element.paused ? " (paused)" : "") — next \(Self.nice($0.element.nextRun))" }.joined(separator: "\n")
            },
            ModuleCommand(name: "routine.run", help: "Run a routine now. args: its number or name.") { [weak self] a in
                guard let self, let i = self.find(a) else { return "No routine like that." }
                self.run(i); return "Running \(self.routines[i].name) now."
            },
            ModuleCommand(name: "routine.pause", help: "Pause or resume a routine. args: its number or name.") { [weak self] a in
                guard let self, let i = self.find(a) else { return "No routine like that." }
                self.routines[i].paused.toggle(); self.recompute(); self.save()
                return "\(self.routines[i].name) is \(self.routines[i].paused ? "paused" : "back on")."
            },
            ModuleCommand(name: "routine.remove", help: "Delete a routine. args: its number or name.") { [weak self] a in
                guard let self, let i = self.find(a) else { return "No routine like that." }
                let n = self.routines.remove(at: i).name; self.save()
                return "Deleted \(n)."
            },
        ]
    }

    // MARK: actions

    private func add(_ args: String) -> String {
        let p = args.split(separator: "|", maxSplits: 2).map { $0.trimmingCharacters(in: .whitespaces) }
        guard p.count == 3, !p[2].isEmpty else { return "Give 'when | name | brief'." }
        guard Self.next(after: Date(), for: p[0]) != nil else {
            return "I couldn't read '\(p[0])'. Use 'every day at 9:00', 'every weekday at 8:30', 'every monday,friday at 18:00' or 'every 3 hours'."
        }
        var r = Routine(name: p[1], brief: p[2], when: p[0])
        r.nextRun = Self.next(after: Date(), for: r.when)
        routines.append(r); save()
        return "Saved routine \(r.name): \(r.when). First run \(Self.nice(r.nextRun)). It runs while the Mac is awake and Notch is open."
    }

    func run(_ i: Int) {
        guard routines.indices.contains(i), let agents else { return }
        let r = routines[i]
        _ = agents.start(r.brief, title: r.name)
        routines[i].lastRun = Date()
        routines[i].nextRun = Self.next(after: Date().addingTimeInterval(60), for: r.when)
        save()
    }

    func remove(_ r: Routine) { routines.removeAll { $0.id == r.id }; save() }
    func togglePause(_ r: Routine) {
        guard let i = routines.firstIndex(where: { $0.id == r.id }) else { return }
        routines[i].paused.toggle(); recompute(); save()
    }

    private func find(_ a: String) -> Int? {
        let t = a.trimmingCharacters(in: .whitespaces)
        if let n = Int(t), routines.indices.contains(n - 1) { return n - 1 }
        return routines.firstIndex { $0.name.localizedCaseInsensitiveContains(t) }
    }

    /// Run what's due. A run missed while the Mac slept is caught up only if it's less than 3 hours late.
    private func tick() {
        let now = Date()
        for i in routines.indices where !routines[i].paused {
            guard let due = routines[i].nextRun, due <= now else { continue }
            if now.timeIntervalSince(due) < 3 * 3600 { run(i) }
            else { routines[i].nextRun = Self.next(after: now, for: routines[i].when); save() }
        }
    }

    private func recompute() {
        for i in routines.indices where !routines[i].paused {
            if routines[i].nextRun == nil || routines[i].nextRun! < Date().addingTimeInterval(-3 * 3600) {
                routines[i].nextRun = Self.next(after: Date(), for: routines[i].when)
            }
        }
    }

    // MARK: schedule grammar: every day|weekday|weekend|<days> at H[:MM][am|pm] · every N hours · every hour

    static func next(after from: Date, for when: String) -> Date? {
        let w = when.lowercased().replacingOccurrences(of: "every ", with: "").trimmingCharacters(in: .whitespaces)
        let cal = Calendar.current
        if w == "hour" || w.hasSuffix("hour") && !w.contains("at") {
            let n = Int(w.components(separatedBy: " ").first ?? "") ?? 1
            return from.addingTimeInterval(Double(max(1, n)) * 3600)
        }
        if let r = w.range(of: #"^(\d+)\s*hours?$"#, options: .regularExpression) {
            let n = Int(w[r].components(separatedBy: CharacterSet.decimalDigits.inverted).first { !$0.isEmpty } ?? "1") ?? 1
            return from.addingTimeInterval(Double(max(1, n)) * 3600)
        }
        let parts = w.components(separatedBy: " at ")
        guard parts.count == 2 else { return nil }
        let daysText = parts[0].trimmingCharacters(in: .whitespaces)
        var t = parts[1].trimmingCharacters(in: .whitespaces)
        let pm = t.hasSuffix("pm"), am = t.hasSuffix("am")
        t = t.replacingOccurrences(of: "pm", with: "").replacingOccurrences(of: "am", with: "").trimmingCharacters(in: .whitespaces)
        let hm = t.split(separator: ":").compactMap { Int($0) }
        guard var h = hm.first, h < 24 else { return nil }
        let m = hm.count > 1 ? hm[1] : 0
        if pm && h < 12 { h += 12 }; if am && h == 12 { h = 0 }
        let names = ["sunday": 1, "monday": 2, "tuesday": 3, "wednesday": 4, "thursday": 5, "friday": 6, "saturday": 7,
                     "sun": 1, "mon": 2, "tue": 3, "wed": 4, "thu": 5, "fri": 6, "sat": 7]
        let days: Set<Int>
        switch daysText {
        case "day", "daily": days = Set(1...7)
        case "weekday", "weekdays": days = [2, 3, 4, 5, 6]
        case "weekend", "weekends": days = [1, 7]
        default:
            let d = daysText.replacingOccurrences(of: " and ", with: ",").split(separator: ",")
                .compactMap { names[$0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "s"))] ?? names[$0.trimmingCharacters(in: .whitespaces)] }
            guard !d.isEmpty else { return nil }
            days = Set(d)
        }
        for add in 0...8 {
            guard let day = cal.date(byAdding: .day, value: add, to: from),
                  let at = cal.date(bySettingHour: h, minute: m, second: 0, of: day) else { continue }
            if at > from && days.contains(cal.component(.weekday, from: at)) { return at }
        }
        return nil
    }

    static func nice(_ d: Date?) -> String {
        guard let d else { return "—" }
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(d) ? "'today' HH:mm" : Calendar.current.isDateInTomorrow(d) ? "'tomorrow' HH:mm" : "EEE d MMM HH:mm"
        return f.string(from: d)
    }

    // MARK: storage

    private static var file: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Notch", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("routines.json")
    }
    private func load() {
        if let d = try? Data(contentsOf: Self.file), let v = try? JSONDecoder().decode([Routine].self, from: d) { routines = v }
    }
    private func save() { try? JSONEncoder().encode(routines).write(to: Self.file, options: .atomic) }
}

/// Home card: each routine, when it runs next, and run now / pause / delete.
private struct RoutinesCard: View {
    @ObservedObject var module: RoutinesModule
    var body: some View {
        NotchStyle.card {
            VStack(alignment: .leading, spacing: 9) {
                NotchStyle.heading("repeat", "Routines")
                ForEach(Array(module.routines.enumerated()), id: \.element.id) { i, r in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.white.opacity(r.paused ? 0.45 : 1)).lineLimit(1)
                            Text(r.paused ? "Paused · \(r.when)" : "\(r.when) · next \(RoutinesModule.nice(r.nextRun))")
                                .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Button { module.run(i) } label: { Image(systemName: "play.fill").font(.system(size: 10, weight: .bold)) }
                            .buttonStyle(.plain).foregroundStyle(NotchStyle.mint).help("Run routine now").accessibilityLabel("Run routine now")
                        Button { module.togglePause(r) } label: { Image(systemName: r.paused ? "arrow.clockwise" : "pause.fill").font(.system(size: 10, weight: .bold)) }
                            .buttonStyle(.plain).foregroundStyle(.white.opacity(0.6)).help(r.paused ? "Resume routine" : "Pause routine").accessibilityLabel(r.paused ? "Resume routine" : "Pause routine")
                        Button { module.remove(r) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                            .buttonStyle(.plain).foregroundStyle(.white.opacity(0.45)).help("Delete routine").accessibilityLabel("Delete routine")
                    }
                }
            }
        }
    }
}
