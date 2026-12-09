//
//  TrustModule.swift
//  "What is Notch doing right now?" in one honest card: whether it is looking at the screen this moment, what it
//  may look at without asking, which connected apps its agents may use, how much memory and CPU it is taking, and
//  what it spent today (answers, agents and background learning). People trust what they can check.
//  The numbers are read only while the card is on screen (TimelineView), so a closed notch costs nothing.
//  Our own design.
//

import AppKit
import Darwin
import SwiftUI

@MainActor
final class TrustModule: NotchModule {
    let id = "trust"
    let title = "Trust"
    let symbol = "checkmark.shield"
    private let looking: () -> String?

    /// `looking` returns the app Notch is looking at right now (nil when it isn't looking).
    init(looking: @escaping () -> String?) { self.looking = looking }

    var livePriority: Int { 0 }
    var compactLeading: AnyView? { nil }
    var compactTrailing: AnyView? { nil }
    var card: AnyView? { AnyView(TrustCard(module: self)) }
    func start() {}

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "trust.status", help: "What Notch can see and do right now, what it may use without asking, its memory/CPU use and what it spent today. Use when the user asks about privacy, permissions, cost or resource use.") { [weak self] _ in
                guard let self else { return "" }
                let s = self.snapshot()
                return """
                Looking at the screen now: \(s.looking ?? "no")
                Screen: \(s.screenRule)
                Apps it may look at without asking: \(s.allowedApps.isEmpty ? "none" : s.allowedApps.joined(separator: ", "))
                Connected apps agents may use: \(s.connectors.isEmpty ? "none" : s.connectors)
                Notch itself: \(s.memoryMB) MB memory, \(String(format: "%.1f", s.cpu))% CPU
                Today: \(s.todayLine)
                Learning from conversations: \(s.learning ? "on" : "off")
                """
            },
            ModuleCommand(name: "trust.forget_apps", help: "Make Notch ask again before looking at any app (clears every 'Always allow').") { _ in
                Privacy.forgetAllowedApps(); return "Done. I'll ask before looking at any app again."
            },
        ]
    }

    struct Snapshot {
        var looking: String?
        var screenRule: String
        var allowedApps: [String]
        var connectors: String
        var memoryMB: Int
        var cpu: Double
        var todayLine: String
        var learning: Bool
    }

    private var lastCPU: (time: Double, at: Date)?

    func snapshot() -> Snapshot {
        let st = AppSettings.shared
        let rule = st.bypassApprovals ? "looks and acts without the Allow card (bypass is on)"
            : st.askBeforeLooking ? "asks before looking at an app the first time" : "looks when you ask, without an extra question"
        let apps = Privacy.alwaysAllowed.map { id in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? id
        }.sorted()
        let entries = UsageLog.shared.today
        let tokens = entries.reduce(0) { $0 + $1.usage.total }
        let cost = entries.reduce(0.0) { $0 + $1.usage.cost }
        let bg = entries.filter { $0.kind != "answer" && $0.kind != "agent" && $0.kind != "instant" }.count
        let today = entries.isEmpty ? "nothing used yet"
            : "\(entries.count) call\(entries.count == 1 ? "" : "s"), \(TrustModule.k(tokens)) tokens, ≈$\(String(format: "%.2f", cost))" + (bg > 0 ? " (\(bg) background)" : "")
        let learning = UserDefaults.standard.object(forKey: "growthLearning") as? Bool ?? true
        return Snapshot(looking: looking(), screenRule: rule, allowedApps: apps, connectors: Connectors.shared.summary,
                        memoryMB: Self.footprintMB(), cpu: cpuPercent(), todayLine: today, learning: learning)
    }

    /// Physical footprint, the number Activity Monitor shows as "Memory".
    static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return r == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : 0
    }

    /// CPU since the last reading (the card reads every few seconds while open).
    private func cpuPercent() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        let t = Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
        defer { lastCPU = (t, Date()) }
        guard let l = lastCPU else { return 0 }
        let dt = Date().timeIntervalSince(l.at)
        return dt > 0.5 ? max(0, (t - l.time) / dt * 100) : 0
    }

    static func k(_ n: Int) -> String { n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)" }
}

/// Home card. Rows read like plain answers: "Looking at your screen: no".
private struct TrustCard: View {
    @ObservedObject var module: TrustModule
    @State private var expanded = false
    private let amber = NotchStyle.amber

    var body: some View {
        TimelineView(.periodic(from: .now, by: 4)) { _ in
            let s = module.snapshot()
            NotchStyle.card {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        NotchStyle.heading("checkmark.shield", "What Notch is doing")
                        Spacer()
                        Button(expanded ? "Less" : "More") { withAnimation(NotchStyle.spring) { expanded.toggle() } }
                            .buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(NotchStyle.secondary)
                    }
                    row(s.looking == nil ? "eye.slash" : "eye", s.looking.map { "Looking at \($0) now" } ?? "Not looking at your screen",
                        tint: s.looking == nil ? NotchStyle.mint : amber)
                    row("memorychip", "\(s.memoryMB) MB · \(String(format: "%.1f", s.cpu))% CPU", tint: NotchStyle.mint)
                    if expanded {
                        row("rectangle.dashed", "Screen: \(s.screenRule)", tint: AppSettings.shared.bypassApprovals ? amber : NotchStyle.mint)
                        row("checkmark.circle", s.allowedApps.isEmpty ? "No app is always allowed" : "Always allowed: \(s.allowedApps.joined(separator: ", "))", tint: NotchStyle.mint)
                        row("link", s.connectors.isEmpty ? "Agents use no connected apps" : "Agents may use: \(s.connectors)", tint: NotchStyle.mint)
                        row("leaf", s.learning ? "Learning from finished chats (shown on its card)" : "Not learning from chats", tint: NotchStyle.mint)
                        if !s.allowedApps.isEmpty {
                            Button { Privacy.forgetAllowedApps(); module.objectWillChange.send() } label: {
                                Text("Ask me again for every app").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
                                    .padding(.horizontal, 11).frame(height: 24).background(Capsule().fill(Color.white.opacity(0.1)))
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func row(_ symbol: String, _ text: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(tint).frame(width: 14).padding(.top, 1.5)
            Text(text).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.86)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }
}
