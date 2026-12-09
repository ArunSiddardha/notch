//
//  FocusModule.swift
//  Focus sessions: "focus for 25 minutes on the report". The closed notch shows an ink ring that empties as time
//  passes, plus the minutes left; nothing else moves. When it ends there is no voice and no sound, just the notch:
//  the ring turns into a small "Break?" for a minute, and Home offers a 5-minute break or another round.
//  Breaks run the same way. Today's focused minutes are kept on the card (a quiet streak, not a game).
//  Ticks once per second only while a session runs; nothing at all when idle. Our own design.
//

import AppKit
import SwiftUI

@MainActor
final class FocusModule: NotchModule {
    let id = "focus"
    let title = "Focus"
    let symbol = "circle.dashed"

    enum Phase: String, Codable { case focus, rest }
    struct Session: Codable { var phase: Phase; var label: String; var start: Date; var end: Date; var paused: Double? }

    @Published private(set) var current: Session?
    @Published private(set) var justEnded: Phase?             // shown for a minute after a session ends
    @Published private(set) var now = Date()
    @Published private(set) var minutesToday = 0
    @Published private(set) var roundsToday = 0
    private var timer: Timer?
    private var endedTask: Task<Void, Never>?

    init() { loadToday() }

    var livePriority: Int { current != nil ? 25 : justEnded != nil ? 20 : 0 }
    var compactLeading: AnyView? {
        if let s = current { return AnyView(InkRing(progress: progress(s), rest: s.phase == .rest).frame(width: 16, height: 16)) }
        if justEnded != nil { return AnyView(Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(NotchStyle.mint)) }
        return nil
    }
    var compactTrailing: AnyView? {
        if let s = current {
            let left = Int(ceil(remaining(s) / 60))
            if s.paused != nil { return AnyView(Image(systemName: "pause.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)) }
            return AnyView(Text("\(left)m").font(.system(size: 12, weight: .medium, design: .rounded))
                .monospacedDigit().foregroundStyle(s.phase == .rest ? NotchStyle.secondary : .white))
        }
        if let e = justEnded {
            return AnyView(Image(systemName: e == .focus ? "cup.and.saucer.fill" : "arrow.uturn.forward").font(.system(size: 11, weight: .semibold)).foregroundStyle(NotchStyle.mint)
                .help(e == .focus ? "Break?" : "Back to it"))
        }
        return nil
    }
    var quiet: Bool { current == nil && justEnded == nil && minutesToday == 0 }
    var card: AnyView? { AnyView(FocusCard(module: self)) }

    func start() {
        guard let s = current, s.paused == nil else { return }
        if s.end > Date() { tick() } else { current = nil }
    }

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "focus.start", help: "Start a focus session (quiet: no voice or sound at the end, the notch shows it). args: minutes (default 25), optionally ' | what they're working on'.") { [weak self] a in
                guard let self else { return "" }
                let p = a.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                let m = Int(p.first?.components(separatedBy: CharacterSet.decimalDigits.inverted).first { !$0.isEmpty } ?? "") ?? 25
                self.begin(.focus, minutes: m, label: p.count > 1 ? p[1] : "")
                return "Focus started: \(min(max(m, 1), 180)) minutes. I'll stay quiet; the notch shows the time."
            },
            ModuleCommand(name: "focus.break", help: "Start a break. args: minutes (default 5).") { [weak self] a in
                let m = Int(a.trimmingCharacters(in: .whitespaces)) ?? 5
                self?.begin(.rest, minutes: m, label: ""); return "Break: \(m) minutes."
            },
            ModuleCommand(name: "focus.pause", help: "Pause or resume the focus session.") { [weak self] _ in
                guard let self, self.current != nil else { return "No focus session running." }
                self.togglePause(); return self.current?.paused != nil ? "Paused." : "Resumed."
            },
            ModuleCommand(name: "focus.stop", help: "End the focus session now.") { [weak self] _ in
                guard let self, self.current != nil else { return "No focus session running." }
                self.stop(); return "Stopped."
            },
            ModuleCommand(name: "focus.today", help: "How much the user focused today.") { [weak self] _ in
                guard let self else { return "" }
                return "\(self.minutesToday) minutes in \(self.roundsToday) round\(self.roundsToday == 1 ? "" : "s") today."
            },
        ]
    }

    // MARK: actions

    func begin(_ phase: Phase, minutes: Int, label: String) {
        let m = Double(min(max(minutes, 1), 180))
        endedTask?.cancel(); justEnded = nil
        current = Session(phase: phase, label: label, start: Date(), end: Date().addingTimeInterval(m * 60))
        tick()
    }

    func togglePause() {
        guard var s = current else { return }
        if let left = s.paused {
            s.end = Date().addingTimeInterval(left); s.paused = nil; current = s; tick()
        } else {
            s.paused = remaining(s); current = s; timer?.invalidate(); timer = nil
        }
    }

    func stop() {
        if let s = current, s.phase == .focus { credit(s, upTo: Date()) }
        current = nil; timer?.invalidate(); timer = nil
    }

    private func tick() {
        timer?.invalidate()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.step() } }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
        timer = t
        step()
    }

    private func step() {
        now = Date()
        guard let s = current, s.paused == nil, now >= s.end else { return }
        timer?.invalidate(); timer = nil
        if s.phase == .focus { credit(s, upTo: s.end); roundsToday += 1; saveToday() }
        current = nil
        justEnded = s.phase                       // silent: the notch alone says it ended
        endedTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            if !Task.isCancelled { self?.justEnded = nil }
        }
    }

    private func credit(_ s: Session, upTo d: Date) {
        minutesToday += max(0, Int(d.timeIntervalSince(s.start) / 60)); saveToday()
    }

    func progress(_ s: Session) -> Double {
        let total = s.end.timeIntervalSince(s.start)
        return total > 0 ? min(1, max(0, 1 - remaining(s) / total)) : 1
    }
    func remaining(_ s: Session) -> Double { s.paused ?? max(0, s.end.timeIntervalSince(now)) }

    // MARK: today's totals (UserDefaults; reset each day)

    private func loadToday() {
        let d = UserDefaults.standard
        guard d.string(forKey: "focusDay") == Self.day else { return }
        minutesToday = d.integer(forKey: "focusMinutes"); roundsToday = d.integer(forKey: "focusRounds")
    }
    private func saveToday() {
        let d = UserDefaults.standard
        if d.string(forKey: "focusDay") != Self.day { d.set(Self.day, forKey: "focusDay") }
        d.set(minutesToday, forKey: "focusMinutes"); d.set(roundsToday, forKey: "focusRounds")
    }
    private static var day: String { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: Date()) }
}

/// The ink ring: a thin pen circle whose ink drains clockwise as time is used up.
struct InkRing: View {
    var progress: Double
    var rest = false
    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.14), lineWidth: 2)
            Circle().trim(from: progress, to: 1).stroke(rest ? NotchStyle.secondary : NotchStyle.mint,
                                                       style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

/// Home card: the big ring and time while running; after it ends, Break / Another round; today's total.
private struct FocusCard: View {
    @ObservedObject var module: FocusModule
    var body: some View {
        NotchStyle.card {
            VStack(alignment: .leading, spacing: 10) {
                NotchStyle.heading("circle.dashed", "Focus")
                if let s = module.current {
                    HStack(spacing: 14) {
                        ZStack {
                            InkRing(progress: module.progress(s), rest: s.phase == .rest).frame(width: 54, height: 54)
                            Text(NotchStyle.clock(Int(ceil(module.remaining(s))))).font(NotchStyle.number(12.5)).foregroundStyle(.white)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(s.phase == .rest ? "Break" : (s.label.isEmpty ? "Focusing" : s.label))
                                .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                            Text(s.paused != nil ? "Paused" : "until \(Self.time(s.end))").font(.system(size: 11.5)).foregroundStyle(NotchStyle.secondary)
                        }
                        Spacer()
                        icon(s.paused != nil ? "play.fill" : "pause.fill", "Pause or resume") { module.togglePause() }
                        icon("stop.fill", "End now") { module.stop() }
                    }
                } else {
                    HStack(spacing: 6) {
                        if module.justEnded == .focus {
                            pill("5 min break", primary: true) { module.begin(.rest, minutes: 5, label: "") }
                            pill("Another 25", primary: false) { module.begin(.focus, minutes: 25, label: "") }
                        } else {
                            pill("Focus 25", primary: true) { module.begin(.focus, minutes: 25, label: "") }
                            pill("50 min", primary: false) { module.begin(.focus, minutes: 50, label: "") }
                        }
                        Spacer(minLength: 0)
                    }
                }
                if module.minutesToday > 0 {
                    Text("Today: \(module.minutesToday) min focused · \(module.roundsToday) round\(module.roundsToday == 1 ? "" : "s")")
                        .font(.system(size: 11.5)).foregroundStyle(NotchStyle.secondary)
                }
            }
        }
    }

    private func icon(_ s: String, _ help: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: s).font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.7)) }
            .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
    private func pill(_ t: String, primary: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(t).font(.system(size: 12, weight: .semibold)).foregroundStyle(primary ? .white : .white.opacity(0.9))
                .padding(.horizontal, 11).frame(height: 26).background(Capsule().fill(primary ? NotchStyle.accent : Color.white.opacity(0.1)))
        }.buttonStyle(.plain)
    }
    static func time(_ d: Date) -> String { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d) }
}
