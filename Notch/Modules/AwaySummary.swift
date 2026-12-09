//
//  AwaySummary.swift
//  "While you were away": when the user comes back after 20+ minutes (screen locked or asleep, then unlocked),
//  one quiet card grows out of the notch with a line per thing that happened, only lines with something in them:
//    • meetings: the ones that started while away, and the next one
//    • notifications: counts per app (private apps: a count only, never who or what)
//    • agents: finished / need you
//    • downloads: files that arrived in Downloads
//  Never spoken, no sound. Event-driven (lock, unlock, sleep, wake); nothing polls. Built on the Mac from what
//  Notch already knows; nothing is sent anywhere. Our own design.
//

import AppKit
import SwiftUI

@MainActor
final class AwaySummaryModule: NotchModule {
    let id = "away"
    let title = "While you were away"
    let symbol = "clock.arrow.circlepath"
    var livePriority: Int { 0 }
    var compactLeading: AnyView? { nil }
    var compactTrailing: AnyView? { nil }
    var card: AnyView? { nil }
    var quiet: Bool { true }

    private var awaySince: Date?
    static var minimumAway: TimeInterval { ProcessInfo.processInfo.environment["NOTCH_AWAY_TEST"] != nil ? 0 : 20 * 60 }
    var enabled: Bool { UserDefaults.standard.object(forKey: "awaySummary") as? Bool ?? true }

    func start() {
        if AppDelegate.devRun && ProcessInfo.processInfo.environment["NOTCH_AWAY_TEST"] == nil { return }
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.left() } }
        dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cameBack() } }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.left() } }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            // waking the screen often lands on the lock screen: wait for the unlock unless the screen isn't locked
            MainActor.assumeIsolated { if !Self.screenLocked { self?.cameBack() } } }
    }

    var commands: [ModuleCommand] {
        [ModuleCommand(name: "away.summary", help: "What happened while the user was away from the Mac (meetings, notifications, agents, downloads). args: optional minutes to look back (default: since they last left, else 60).") { [weak self] a in
            guard let self else { return "" }
            let since = Int(a.filter(\.isNumber)).map { Date().addingTimeInterval(-Double($0) * 60) } ?? self.awaySince ?? Date().addingTimeInterval(-3600)
            let lines = Self.lines(since: since)
            return lines.isEmpty ? "Nothing new." : lines.map { "\($0.text)" }.joined(separator: "\n")
        }]
    }

    private func left() { if awaySince == nil { awaySince = Date() } }

    private func cameBack() {
        guard let since = awaySince else { return }
        awaySince = nil
        guard enabled, Date().timeIntervalSince(since) >= Self.minimumAway else { return }
        let lines = Self.lines(since: since)
        guard !lines.isEmpty else { return }
        let mins = Int(Date().timeIntervalSince(since) / 60)
        let away = mins >= 60 ? "\(mins / 60) h \(mins % 60) min" : "\(mins) min"
        IslandEvents.shared.post(IslandEvent(icon: "clock.arrow.circlepath", app: "Notch", title: "While you were away · \(away)",
                                             body: lines.map(\.text).joined(separator: "\n"),
                                             actions: [IslandAction(label: "OK", primary: true) {}], priority: .normal,
                                             sticky: false, privateApp: false))
    }

    // MARK: what happened

    struct Line { let icon: String; let text: String }

    static func lines(since: Date) -> [Line] {
        var out: [Line] = []
        let now = Date()
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        // meetings
        if let cal = ModuleCenter.shared.modules.compactMap({ $0 as? CalendarModule }).first {
            let missed = cal.events.filter { !$0.allDay && $0.start >= since && $0.start <= now }
            if !missed.isEmpty {
                out.append(Line(icon: "calendar", text: "Started while away: " + missed.prefix(2).map { "\($0.title) (\(f.string(from: $0.start)))" }.joined(separator: ", ")
                                + (missed.count > 2 ? " +\(missed.count - 2)" : "")))
            }
            if let next = cal.events.first(where: { !$0.allDay && $0.start > now }) {
                let m = Int(next.start.timeIntervalSince(now) / 60)
                if m < 180 { out.append(Line(icon: "calendar", text: "Next: \(next.title) " + (m < 60 ? "in \(m) min" : "at \(f.string(from: next.start))"))) }
            }
        }
        // notifications: counts per app; private apps never name anyone
        if let n = ModuleCenter.shared.modules.compactMap({ $0 as? NotificationsModule }).first {
            let got = n.recent.filter { $0.at >= since }
            if !got.isEmpty {
                var counts: [(String, Int)] = []
                for r in got { if let i = counts.firstIndex(where: { $0.0 == r.app }) { counts[i].1 += 1 } else { counts.append((r.app, 1)) } }
                out.append(Line(icon: "bell", text: counts.sorted { $0.1 > $1.1 }.prefix(4).map { "\($0.0) \($0.1)" }.joined(separator: " · ")))
            }
        }
        // agents
        if let ag = ModuleCenter.shared.modules.compactMap({ $0 as? AgentsModule }).first {
            let done = ag.jobs.filter { ($0.ended ?? .distantPast) >= since }
            let ok = done.filter { $0.state == .done }.count, failed = done.filter { $0.state == .failed }.count
            let needs = ag.jobs.filter { $0.state == .running && $0.needs != nil }.count
            var parts: [String] = []
            if ok > 0 { parts.append("\(ok) finished") }
            if failed > 0 { parts.append("\(failed) didn't finish") }
            if needs > 0 { parts.append("\(needs) need\(needs == 1 ? "s" : "") you") }
            if !parts.isEmpty { out.append(Line(icon: "sparkles", text: "Agents: " + parts.joined(separator: ", "))) }
        }
        // downloads that arrived
        let dl = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        let files = ((try? FileManager.default.contentsOfDirectory(at: dl, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { u in
                let ext = u.pathExtension.lowercased()
                guard !["download", "crdownload", "part", "partial"].contains(ext) else { return false }
                return ((try? u.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) >= since
            }
        if !files.isEmpty {
            out.append(Line(icon: "arrow.down.circle", text: files.count == 1 ? "Downloaded \(files[0].lastPathComponent)" : "\(files.count) new downloads"))
        }
        return out
    }

    private static var screenLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
}
