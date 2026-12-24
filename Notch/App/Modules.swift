//
//  Modules.swift
//  The notch is a Dynamic Island for the Mac. Each everyday feature (now
//  playing, timers, reminders, calendar, time tracking, file shelf...) is a
//  NotchModule that plugs in here and gets three surfaces:
//
//   1. compact  – small views either side of the notch while it is closed
//                 (like iPhone's Live Activities); only the highest-priority
//                 live module shows
//   2. card     – its card on the Home page of the open notch
//   3. commands – things the AI can do with it by voice/text
//                 ("set a 10 minute timer", "remind me at 5 to call mum")
//
//  Modules are ObservableObjects; the center re-publishes their changes.
//  Rules for module authors: one file per module, no edits to other files,
//  everything on @MainActor, no network, Apple-quality SwiftUI (see DESIGN.md).
//

import AppKit
import Combine
import SwiftUI

/// A command the AI can run directly (local, safe: no approval needed).
struct ModuleCommand {
    let name: String          // e.g. "timer.start"
    let help: String          // e.g. "Start a timer. args: duration like '10m' or '90s', optional label after a space"
    let run: @MainActor (_ args: String) async -> String   // returns a short result for the AI
}

@MainActor
protocol NotchModule: ObservableObject where ObjectWillChangePublisher == ObservableObjectPublisher {
    var id: String { get }
    var title: String { get }
    var symbol: String { get }                 // SF Symbol for the Home tab
    /// Higher wins the compact slot. 0 = nothing live right now.
    var livePriority: Int { get }
    /// Shown left/right of the notch while closed. Keep them ~20 pt tall, ≤ 90 pt wide.
    var compactLeading: AnyView? { get }
    var compactTrailing: AnyView? { get }
    /// Card on the Home page. nil hides the card.
    var card: AnyView? { get }
    /// Nothing worth a Home card right now (no music, no timers, empty shelf…): Home hides it until it has something.
    var quiet: Bool { get }
    /// Words for the hover glance (the closed notch shows only glyphs).
    var glanceLine: String? { get }
    var commands: [ModuleCommand] { get }
    func start()
}

@MainActor
final class ModuleCenter: ObservableObject {
    static let shared = ModuleCenter()

    private(set) var modules: [any NotchModule] = []
    private var bag = Set<AnyCancellable>()

    func register(_ m: any NotchModule) {
        modules.append(m)
        m.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.objectWillChange.send() }
        }.store(in: &bag)
        m.start()
        objectWillChange.send()
    }

    /// The module that owns the closed-notch slots right now.
    var live: (any NotchModule)? {
        visibleModules.filter { $0.livePriority > 0 }.max { $0.livePriority < $1.livePriority }
    }

    /// Cards the user switched off in Settings.
    var hidden: Set<String> {
        get {
            // Demo recordings never show the owner's own data (Claude Code sessions, calendar, reminders, music,
            // clipboard, location...): only cards that show what the demo itself asked for.
            if AppDelegate.showcase { return Set(modules.map(\.id)).subtracting(["places", "timers", "system", "agents"]) }
            return Set(UserDefaults.standard.stringArray(forKey: "hiddenCards") ?? [])
        }
        set { UserDefaults.standard.set(Array(newValue), forKey: "hiddenCards"); objectWillChange.send() }
    }

    func setShown(_ id: String, _ shown: Bool) {
        var h = hidden
        if shown { h.remove(id) } else { h.insert(id) }
        hidden = h
    }

    /// User's card order (ids). Modules not listed keep their registration order after these.
    var order: [String] {
        get { UserDefaults.standard.stringArray(forKey: "cardOrder") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "cardOrder"); objectWillChange.send() }
    }

    /// Modules in display order.
    var ordered: [any NotchModule] {
        let o = order
        return modules.sorted { a, b in
            let ia = o.firstIndex(of: a.id) ?? (1000 + (modules.firstIndex { $0.id == a.id } ?? 0))
            let ib = o.firstIndex(of: b.id) ?? (1000 + (modules.firstIndex { $0.id == b.id } ?? 0))
            return ia < ib
        }
    }

    func move(_ id: String, before target: String?) {
        var ids = ordered.map(\.id)
        guard let from = ids.firstIndex(of: id) else { return }
        ids.remove(at: from)
        if let target, let to = ids.firstIndex(of: target) { ids.insert(id, at: to) } else { ids.append(id) }
        order = ids
    }

    func moveToTop(_ id: String) { move(id, before: ordered.first?.id) }

    var cards: [(id: String, view: AnyView)] {
        let h = hidden
        return ordered.compactMap { m in h.contains(m.id) ? nil : m.card.map { (m.id, $0) } }
    }
    /// Home cards that have something to show right now (empty ones step aside).
    var liveCards: [(id: String, view: AnyView)] {
        let h = hidden
        return ordered.compactMap { m in (h.contains(m.id) || m.quiet) ? nil : m.card.map { (m.id, $0) } }
    }

    /// Find a module from loose words ("the weather", "music", "clipboard history").
    func find(_ words: String) -> (any NotchModule)? {
        let w = words.lowercased()
        let aliases: [String: [String]] = [
            "nowplaying": ["music", "song", "spotify", "now playing", "player"],
            "calendar": ["calendar", "meeting", "next up", "events"],
            "timers": ["timer"], "weather": ["weather"], "reminders": ["reminder", "todo", "to-do"],
            "system": ["battery", "airpods", "keep awake", "system", "bluetooth"],
            "timetracking": ["time tracking", "tracking", "today", "screen time"],
            "downloads": ["download"], "shelf": ["shelf", "files", "tray"], "clipboard": ["clipboard", "copied", "copy"],
            "dictation": ["dictation", "dictate"], "volume": ["volume", "sound"],
            "typewriter": ["typewriter", "type writer", "writing desk"],
        ]
        for m in modules {
            if w.contains(m.id) || w.contains(m.title.lowercased()) { return m }
            if let a = aliases[m.id], a.contains(where: { w.contains($0) }) { return m }
        }
        return nil
    }

    /// Built-in commands: customise Home by voice or text.
    var homeCommands: [ModuleCommand] {
        [
            ModuleCommand(name: "home.show", help: "Show a card on Home. args: card name, e.g. 'weather'") { [weak self] a in
                guard let self, let m = self.find(a) else { return "I couldn't find a card called \(a)." }
                self.setShown(m.id, true); return "Added \(m.title) to Home."
            },
            ModuleCommand(name: "home.hide", help: "Hide a card from Home. args: card name") { [weak self] a in
                guard let self, let m = self.find(a) else { return "I couldn't find a card called \(a)." }
                self.setShown(m.id, false); return "Removed \(m.title) from Home."
            },
            ModuleCommand(name: "home.top", help: "Move a card to the top of Home. args: card name") { [weak self] a in
                guard let self, let m = self.find(a) else { return "I couldn't find a card called \(a)." }
                self.setShown(m.id, true); self.moveToTop(m.id); return "Moved \(m.title) to the top."
            },
            ModuleCommand(name: "home.list", help: "List Home cards, shown and hidden") { [weak self] _ in
                guard let self else { return "" }
                let h = self.hidden
                return self.ordered.map { "\($0.title)\(h.contains($0.id) ? " (hidden)" : "")" }.joined(separator: ", ")
            },
            ModuleCommand(name: "home.reset", help: "Reset Home to the default cards and order") { [weak self] _ in
                self?.hidden = []; self?.order = []; return "Home is back to the default."
            },
            ModuleCommand(name: "settings.set", help: "Change a setting. args one of: 'trusted on/off' (safe actions without the Allow card), 'bypass on/off' (act and look without asking), 'speak on/off', 'buddy always/auto', 'ask before looking on/off', 'memory on/off', 'model opus/sonnet/haiku'") { a in
                let s = AppSettings.shared, w = a.lowercased(), on = !w.contains("off") && !w.contains("auto")
                if w.contains("trust") {
                    s.trustedActions = on
                    return on ? "Trusted mode on: I'll just do safe things like typing, scrolling and opening apps, and still ask before sending, paying or deleting." : "Trusted mode off: I'll ask before every action."
                }
                if w.contains("bypass") || w.contains("without asking") || w.contains("don't ask") {
                    s.bypassApprovals = on
                    return on ? "Bypass mode on: I'll act without asking, except for sending, paying or deleting. Press Esc to stop me." : "Bypass mode off: I'll ask before I act."
                }
                if w.contains("speak") { s.speakReplies = on; return "Spoken replies \(on ? "on" : "off")." }
                if w.contains("buddy") { s.showBuddy = w.contains("always"); return s.showBuddy ? "The buddy cursor will always show." : "The buddy cursor shows only while I'm working." }
                if w.contains("look") { s.askBeforeLooking = on; return on ? "I'll ask before looking at your screen." : "I'll look without asking (private apps are still blacked out)." }
                if w.contains("memory") { s.useSharedMemory = on; return "Shared memory \(on ? "on" : "off")." }
                if w.contains("opus") { s.model = "claude-opus-5-5"; return "Using Opus." }
                if w.contains("sonnet") { s.model = "claude-sonnet-5-5"; return "Using Sonnet." }
                if w.contains("haiku") { s.model = "claude-haiku-5-5"; return "Using Haiku." }
                return "I don't know that setting yet."
            },
        ]
    }

    /// Live activities also respect hidden cards.
    var visibleModules: [any NotchModule] { modules.filter { !hidden.contains($0.id) } }

    var allCommands: [ModuleCommand] { homeCommands + modules.flatMap(\.commands) }

    /// Set by the app: open the chat with these files attached ("Ask about this file").
    var onAskAboutFiles: (([URL]) -> Void)?

    func run(_ name: String, args: String) async -> String {
        guard let c = allCommands.first(where: { $0.name == name }) else { return "No command \(name)." }
        return await c.run(args)
    }

    /// For the AI prompt.
    var commandHelp: String {
        allCommands.map { "- \($0.name): \($0.help)" }.joined(separator: "\n")
    }
    /// One short line per command (the first clause of its help), sent with every question.
    var commandHelpCompact: String {
        allCommands.map { c -> String in
            var h = c.help
            for sep in [". ", "; ", " (", ": "] { if let r = h.range(of: sep), h.distance(from: h.startIndex, to: r.lowerBound) >= 18 { h = String(h[..<r.lowerBound]) } }
            if h.count > 70 { h = String(h.prefix(70)) + "…" }
            return "- \(c.name): \(h)"
        }.joined(separator: "\n")
    }
    /// Full help, args included, only for the commands this question seems to be about.
    func commandHelpFull(matching text: String) -> String {
        let low = text.lowercased()
        let words = Set(low.split(whereSeparator: { !$0.isLetter }).map(String.init).filter { $0.count >= 5 })
        let hits = allCommands.filter { c in
            let parts = c.name.lowercased().split(whereSeparator: { $0 == "." || $0 == "_" }).map(String.init).filter { $0.count >= 3 }
            if parts.contains(where: { low.contains($0) }) { return true }
            let h = c.help.lowercased()
            return words.contains { h.contains($0) }
        }
        return hits.prefix(14).map { "- \($0.name): \($0.help)" }.joined(separator: "\n")
    }
}

// MARK: - Shared design tokens for module UIs (keep everything consistent)

enum NotchStyle {
    // Apple's own system colours (they adapt to Increase Contrast and match macOS everywhere)
    /// Notch's brand blue (#3D7BFF, Arun 9 Dec 2026). Never green: green at the notch means "camera on".
    static let brand = Color(red: 0x3D / 255, green: 0x7B / 255, blue: 1)
    static let brandLight = Color(red: 0x8F / 255, green: 0xB4 / 255, blue: 1)
    /// Kept under its old name so every "done / on / positive" spot turns brand blue at once.
    static let mint = brand
    static let amber = Color(nsColor: .systemOrange)        // needs you
    static let violet = Color(nsColor: .systemPurple)       // thinking
    static let blue = Color(nsColor: .systemBlue)           // working
    static let accent = Color.accentColor                   // primary buttons: the user's accent colour
    static let cardFill = Color.white.opacity(0.07)
    static let cardStroke = Color.white.opacity(0.08)
    static let secondary = Color.white.opacity(0.55)
    /// The closed notch never shows words: a count is a small 11 pt semibold capsule (like an app badge).
    static func countBadge(_ n: Int, _ color: Color) -> some View {
        Text("\(n)").font(.notch(11, .semibold).monospacedDigit()).foregroundStyle(.white)
            .padding(.horizontal, 5).frame(minWidth: 17, minHeight: 17)
            .background(Capsule().fill(color))
            .accessibilityLabel("\(n)")
    }
    static var spring: Animation {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.78)
    }

    /// Standard Home card container: softly lit from above, like a widget.
    static func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .notchGlass(cornerRadius: 18)                     // Apple's Liquid Glass (solid look if switched off)
    }

    /// Feature colours, like app icons: each card is recognisable at a glance.
    static func tint(for title: String, symbol: String) -> Color {
        let t = title.lowercased() + " " + symbol
        if t.contains("calendar") || t.contains("next up") { return Color(nsColor: .systemRed) }
        if t.contains("timer") { return Color(nsColor: .systemOrange) }
        if t.hasPrefix("notes") { return Color(nsColor: .systemYellow) }
        if t.contains("weather") || t.contains("cloud") { return Color(nsColor: .systemCyan) }
        if t.contains("reminder") || t.contains("checklist") { return Color(nsColor: .systemBlue) }
        if t.contains("today") || t.contains("clock") { return Color(nsColor: .systemIndigo) }
        if t.contains("download") { return Color(nsColor: .systemTeal) }
        if t.contains("shelf") || t.contains("tray") { return Color(nsColor: .systemMint) }
        if t.contains("clipboard") { return Color(nsColor: .systemGray) }
        if t.contains("dictation") || t.contains("mic") { return Color(nsColor: .systemPink) }
        if t.contains("music") || t.contains("spotify") || t.contains("playing") || t.contains("browser") || t.contains("youtube") { return Color(nsColor: .systemRed) }
        if t.contains("battery") || t.contains("system") || t.contains("gear") { return Color(nsColor: .systemGreen) }
        if t.contains("volume") || t.contains("speaker") { return Color(nsColor: .systemPurple) }
        return mint
    }

    /// Card heading: a small coloured icon tile + calm title (iOS widget style).
    static func heading(_ symbol: String, _ title: String) -> some View {
        // One look everywhere: a filled white symbol on a small glossy brand-blue tile, like System Settings.
        return HStack(spacing: 9) {
            tile(symbol, size: 22)
            Text(title).font(.notch(13, .semibold)).foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
        }
    }

    /// A small app-style tile: brand-blue gradient, a light from above, a hairline edge and a filled white symbol.
    static func tile(_ symbol: String, size: CGFloat = 22) -> some View {
        let r = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        return Image(systemName: symbol)
            .symbolVariant(.fill)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.25), radius: 0.5, y: 0.5)
            .frame(width: size, height: size)
            .background(r.fill(LinearGradient(colors: [Color(red: 0.43, green: 0.63, blue: 1.0), Color(red: 0.16, green: 0.40, blue: 0.92)],
                                              startPoint: .top, endPoint: .bottom)))
            .overlay(r.fill(LinearGradient(colors: [.white.opacity(0.28), .clear], startPoint: .top, endPoint: .center)).allowsHitTesting(false))
            .overlay(r.strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
            .shadow(color: brand.opacity(0.35), radius: size * 0.18, y: size * 0.06)
    }

    /// Numbers (clocks, timers, temperatures): SF Pro Rounded with steady digits, like Apple's own.
    static func number(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight).monospacedDigit()
    }

    /// Format seconds as 4:05 or 1:02:03.
    static func clock(_ s: Int) -> String {
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }
}

extension NotchModule {
    var quiet: Bool { false }
    /// Words for the hover glance (the closed notch has no words): nil uses the module's title.
    var glanceLine: String? { nil }
}
