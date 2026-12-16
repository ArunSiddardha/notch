//
//  TalkKeys.swift
//  Which keys you hold to talk to Notch, and the hint shown when a near miss is held
//  (⌃⌘ instead of ⌃⌥ looks exactly like a broken app, because nothing happens).
//

import AppKit
import SwiftUI

enum TalkKeys: String, CaseIterable {
    case controlOption, controlCommand, rightCommand, rightOption

    static let defaultsKey = "talkKeys"
    static var current: TalkKeys {
        get { TalkKeys(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .controlOption }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }

    var label: String {
        switch self {
        case .controlOption: return "⌃ Control + ⌥ Option"
        case .controlCommand: return "⌃ Control + ⌘ Command"
        case .rightCommand: return "Right ⌘ Command"
        case .rightOption: return "Right ⌥ Option"
        }
    }
    var caps: [String] {
        switch self {
        case .controlOption: return ["⌃", "⌥"]
        case .controlCommand: return ["⌃", "⌘"]
        case .rightCommand: return ["right ⌘"]
        case .rightOption: return ["right ⌥"]
        }
    }
    var short: String { caps.joined() }

    /// One key on its own: it's also used for ordinary shortcuts, so Notch waits a little longer before listening.
    var isSingleKey: Bool { self == .rightCommand || self == .rightOption }
    var startDelay: TimeInterval { isSingleKey ? 0.35 : 0.2 }

    // Device-dependent bits: which side the key is on.
    static let rightCommandBit: UInt64 = 0x10, leftCommandBit: UInt64 = 0x08
    static let rightOptionBit: UInt64 = 0x40, leftOptionBit: UInt64 = 0x20

    /// control / option / command / shift only (caps lock, fn and the number pad don't count).
    static func modifiers(_ raw: UInt64) -> NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: UInt(raw)).intersection([.control, .option, .command, .shift])
    }

    /// Are the talk keys down now? A single key must be pressed alone to start, but only letting go of it ends the turn.
    func isDown(_ raw: UInt64, wasDown: Bool) -> Bool {
        let m = Self.modifiers(raw)
        switch self {
        case .controlOption: return m.contains([.control, .option])
        case .controlCommand: return m.contains([.control, .command])
        case .rightCommand:
            let down = m.contains(.command) && raw & Self.rightCommandBit != 0
            return wasDown ? down : down && m == .command && raw & Self.leftCommandBit == 0
        case .rightOption:
            let down = m.contains(.option) && raw & Self.rightOptionBit != 0
            return wasDown ? down : down && m == .option && raw & Self.leftOptionBit == 0
        }
    }

    /// The wrong pair of the three keys that sit side by side, or nil.
    func nearMiss(_ raw: UInt64) -> String? {
        let m = Self.modifiers(raw)
        guard !isDown(raw, wasDown: false) else { return nil }
        if m == [.control, .command] { return "⌃ Control + ⌘ Command" }
        if m == [.option, .command] { return "⌥ Option + ⌘ Command" }
        if m == [.control, .option] { return "⌃ Control + ⌥ Option" }
        return nil
    }

    /// Dev: NOTCH_TALKKEYS_TEST=1 checks every combination without touching the keyboard.
    static func selfTest() -> Bool {
        let c = UInt64(NSEvent.ModifierFlags.control.rawValue), o = UInt64(NSEvent.ModifierFlags.option.rawValue)
        let m = UInt64(NSEvent.ModifierFlags.command.rawValue), s = UInt64(NSEvent.ModifierFlags.shift.rawValue)
        let caps = UInt64(NSEvent.ModifierFlags.capsLock.rawValue)
        let ro = o | rightOptionBit, lo = o | leftOptionBit, rc = m | rightCommandBit, lc = m | leftCommandBit
        var fails = 0
        func check(_ name: String, _ ok: Bool) { if !ok { fails += 1 }; print("TALKKEYS \(ok ? "ok  " : "FAIL") \(name)") }
        check("⌃⌥ starts", TalkKeys.controlOption.isDown(c | lo, wasDown: false))
        check("⌃⌥ starts with caps lock on", TalkKeys.controlOption.isDown(c | ro | caps, wasDown: false))
        check("⌃⌥ ends when one is let go", !TalkKeys.controlOption.isDown(c, wasDown: true))
        check("⌃⌘ doesn't start ⌃⌥", !TalkKeys.controlOption.isDown(c | lc, wasDown: false))
        check("⌃⌘ is a near miss", TalkKeys.controlOption.nearMiss(c | lc) != nil)
        check("⌥⌘ is a near miss", TalkKeys.controlOption.nearMiss(lo | lc) != nil)
        check("⌃⌥ itself is not", TalkKeys.controlOption.nearMiss(c | lo) == nil)
        check("one key alone is not", TalkKeys.controlOption.nearMiss(lc) == nil && TalkKeys.controlOption.nearMiss(c) == nil)
        check("⌃⇧⌘ is not", TalkKeys.controlOption.nearMiss(c | s | lc) == nil)
        check("⌃⌘ starts when chosen", TalkKeys.controlCommand.isDown(c | rc, wasDown: false))
        check("⌃⌥ is a near miss then", TalkKeys.controlCommand.nearMiss(c | lo) != nil)
        check("right ⌘ starts", TalkKeys.rightCommand.isDown(rc, wasDown: false))
        check("left ⌘ doesn't", !TalkKeys.rightCommand.isDown(lc, wasDown: false))
        check("right ⌘ + ⇧ doesn't", !TalkKeys.rightCommand.isDown(rc | s, wasDown: false))
        check("right ⌘ keeps going if ⇧ joins", TalkKeys.rightCommand.isDown(rc | s, wasDown: true))
        check("right ⌘ let go ends it, left still down", !TalkKeys.rightCommand.isDown(lc, wasDown: true))
        check("right ⌥ starts", TalkKeys.rightOption.isDown(ro, wasDown: false))
        check("left ⌥ doesn't", !TalkKeys.rightOption.isDown(lo, wasDown: false))
        check("dictation never shares the talk key", TalkKeys.allCases.allSatisfy { $0.dictationUsesRightCommand == ($0 == .rightOption) })
        print("TALKKEYS \(fails == 0 ? "PASS" : "FAILED \(fails)")")
        return fails == 0
    }

    /// Dictation lives on right ⌥; it moves to right ⌘ when right ⌥ is the talk key.
    var dictationUsesRightCommand: Bool { self == .rightOption }
}

/// Watches for a wrong pair held by itself (no other key, no click) and says which keys to hold.
@MainActor
final class TalkKeyHint {
    static let holdFor: TimeInterval = 0.6
    private static let perDay = 3
    private var pending: DispatchWorkItem?
    private var lastShown = Date.distantPast
    private var openSettings: () -> Void
    init(openSettings: @escaping () -> Void) { self.openSettings = openSettings }

    func modifiersChanged(_ raw: UInt64) {
        pending?.cancel(); pending = nil
        guard let held = TalkKeys.current.nearMiss(raw) else { return }
        let w = DispatchWorkItem { [weak self] in self?.show(held) }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdFor, execute: w)
    }
    /// Another key went down: this is an ordinary shortcut like ⌥⌘V.
    func keyPressed() { pending?.cancel(); pending = nil }

    private func show(_ held: String) {
        pending = nil
        guard NSEvent.pressedMouseButtons == 0, Date().timeIntervalSince(lastShown) > 30, Self.takeFromToday() else { return }
        lastShown = Date()
        IslandEvents.shared.post(Self.event(held: held, openSettings: openSettings))
    }
    static func event(held: String, openSettings: @escaping () -> Void) -> IslandEvent {
        IslandEvent(icon: "keyboard", app: "Notch", title: "Hold \(TalkKeys.current.label) to talk",
                    body: "You held \(held).",
                    actions: [IslandAction(label: "Change keys", run: { openSettings() })])
    }
    /// At most a few a day, so it never nags.
    private static func takeFromToday() -> Bool {
        let d = UserDefaults.standard, day = Int(Date().timeIntervalSince1970 / 86_400)
        let n = d.integer(forKey: "talkHintDay") == day ? d.integer(forKey: "talkHintCount") : 0
        guard n < perDay else { return false }
        d.set(day, forKey: "talkHintDay"); d.set(n + 1, forKey: "talkHintCount")
        return true
    }
}

struct TalkKeysSetting: View {
    @AppStorage(TalkKeys.defaultsKey) private var choice = TalkKeys.controlOption.rawValue
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Picker("Hold to talk", selection: $choice) {
                ForEach(TalkKeys.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
            }
            Text(choice == TalkKeys.rightOption.rawValue
                 ? "Hold while you speak, let go to send. Dictation moves to right ⌘ Command."
                 : "Hold while you speak, let go to send.")
                .font(.notch(11)).foregroundStyle(.secondary)
        }
    }
}
