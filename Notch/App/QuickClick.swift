//
//  QuickClick.swift
//  "Click Share", "press Export", "tap the Library tab": done in a few milliseconds with no screenshot and no
//  model call. macOS already lists every control of the front app through Accessibility (the same list VoiceOver
//  reads), with its name and position. Notch picks the control whose name matches, presses it, and is done.
//  Matching uses plain text first, then Apple's built-in sentence embedding (part of macOS: nothing to download).
//  The embedding is loaded only when a click needs it and is released after a minute idle, so it costs no memory
//  when unused. If nothing matches clearly, or the control looks risky (send, pay, delete...), it returns nil and
//  the ask goes to Claude as before. Our own design.
//

import AppKit
import NaturalLanguage

@MainActor
enum QuickClick {
    struct Control {
        let label: String
        let role: String
        let frame: CGRect
        let element: AXUIElement
    }

    static let clickableRoles: Set<String> = [
        kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole,
        kAXMenuBarItemRole, kAXMenuItemRole, kAXDisclosureTriangleRole, kAXSliderRole, kAXTextFieldRole,
        kAXComboBoxRole, "AXLink", "AXTab", kAXIncrementorRole, kAXCellRole, kAXRowRole, kAXStaticTextRole
    ]
    static let risky = ["send", "pay", "buy", "purchase", "order", "delete", "remove", "submit", "post", "transfer",
                        "checkout", "check out", "erase", "empty trash", "sign out", "log out", "quit", "uninstall", "publish"]

    /// Reads the front app's controls: the focused window plus the menu bar, within a small time and size budget.
    static func controls(of app: NSRunningApplication, budget: TimeInterval = 0.12, limit: Int = 2500) -> [Control] {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.25)
        var out: [Control] = []
        let start = Date()
        var stack: [(AXUIElement, Int)] = []
        if let w = attr(root, kAXFocusedWindowAttribute) { stack.append((w as! AXUIElement, 0)) }
        if let mb = attr(root, kAXMenuBarAttribute) { stack.append((mb as! AXUIElement, 0)) }
        var seen = 0
        while let (el, depth) = stack.popLast() {
            seen += 1
            if seen > limit || Date().timeIntervalSince(start) > budget { break }
            let role = attr(el, kAXRoleAttribute) as? String ?? ""
            if clickableRoles.contains(role) || attr(el, "AXSubrole") as? String == "AXTabButton" {
                let label = label(of: el, role: role)
                if !label.isEmpty, let f = frame(of: el), f.width > 1, f.height > 1 {
                    out.append(Control(label: label, role: role, frame: f, element: el))
                }
            }
            // menus stay closed: only the top menu-bar items, not every item inside them
            guard depth < 30, role != kAXMenuBarItemRole else { continue }
            if let kids = attr(el, kAXChildrenAttribute) as? [AXUIElement] {
                for k in kids.reversed() { stack.append((k, depth + 1)) }
            }
        }
        return out
    }

    /// The best control for what the user said, only if it's a clear winner.
    static func best(for query: String, in controls: [Control]) -> (Control, Double)? {
        let q = normalize(query)
        guard !q.isEmpty, !controls.isEmpty else { return nil }
        var scored: [(Control, Double)] = controls.map { c in (c, textScore(q, normalize(c.label), role: c.role)) }
        scored.sort { $0.1 > $1.1 }
        if let top = scored.first, top.1 >= 0.9 {
            // a second control with the same name (two "Export" buttons): too ambiguous to press blind
            let twins = scored.dropFirst().filter { $0.1 >= top.1 - 0.02 && normalize($0.0.label) == normalize(top.0.label) }
            if twins.isEmpty || top.0.role != twins.first!.0.role { return top }
            return nil
        }
        // No literal match: try meaning ("the save icon" ~ "Save", "magnifying glass" ~ "Search"), top 40 only.
        guard let emb = Embedder.shared.model else { return nil }
        let cands = scored.prefix(40).map(\.0)
        let ranked = cands.map { c -> (Control, Double) in
            let d = emb.distance(between: q, and: normalize(c.label))          // cosine distance, 0 = same
            return (c, max(0, 1 - d / 2))
        }.sorted { $0.1 > $1.1 }
        log("QUICKCLICK meaning: " + ranked.prefix(3).map { "\($0.0.label) \(String(format: "%.2f", $0.1))" }.joined(separator: ", "))
        guard let top = ranked.first, top.1 >= 0.80 else { return nil }
        if ranked.count > 1, top.1 - ranked[1].1 < 0.04 { return nil }      // no clear winner: let Claude look
        return top
    }

    /// Presses the control (Accessibility "press", so the mouse doesn't move); falls back to a real click.
    static func press(_ c: Control) -> Bool {
        if AXUIElementPerformAction(c.element, kAXPressAction as CFString) == .success { return true }
        if c.role == kAXTextFieldRole || c.role == kAXComboBoxRole {
            if AXUIElementSetAttributeValue(c.element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success { return true }
        }
        let p = CGPoint(x: c.frame.midX, y: c.frame.midY)
        MacStep.click(at: p)
        return true
    }

    /// The whole fast path. nil = not handled (no permission, no clear match, or risky): ask Claude instead.
    static func tryClick(_ what: String) -> String? {
        guard MacStep.canControlInput else { return nil }
        let low = what.lowercased()
        if risky.contains(where: { low.contains($0) }) { return nil }
        guard let app = PersonalContext.visibleApp(), app.bundleIdentifier != Bundle.main.bundleIdentifier else { return nil }
        let t0 = Date()
        let list = controls(of: app)
        guard let (c, score) = best(for: what, in: list) else {
            log("QUICKCLICK no clear match for '\(what)' among \(list.count) controls in \(ms(t0)) ms")
            return nil
        }
        if risky.contains(where: { c.label.lowercased().contains($0) }) { return nil }
        let ok = press(c)
        log("QUICKCLICK '\(what)' -> '\(c.label)' [\(c.role)] score \(String(format: "%.2f", score)) of \(list.count) controls, \(ms(t0)) ms")
        return ok ? "Clicked \(c.label)." : nil
    }

    // MARK: matching

    /// Words people say for a control whose name is different.
    static let synonyms: [String: String] = [
        "plus": "add", "minus": "subtract", "times": "multiply", "multiplied": "multiply", "divided": "divide",
        "equal": "equals", "x": "close", "cross": "close", "gear": "settings", "cog": "settings", "preferences": "settings",
        "magnifying glass": "search", "magnifier": "search", "find": "search", "trash": "delete", "bin": "delete",
        "back arrow": "back", "previous": "back", "forward arrow": "forward", "ok": "ok", "okay": "ok",
        "c": "clear", "ac": "all clear", "reset": "clear", "dot": "decimal", "point": "decimal", "percent": "percent"
    ]
    static func normalize(_ s: String) -> String {
        var t = s.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "")
        t = t.components(separatedBy: CharacterSet.alphanumerics.union(.whitespaces).inverted).joined(separator: " ")
        let filler: Set<String> = ["the", "a", "an", "button", "btn", "tab", "link", "icon", "menu", "option", "on", "that", "this", "please", "item", "checkbox", "toggle"]
        let words = t.split(separator: " ").map(String.init).filter { !filler.contains($0) }
        let joined = words.joined(separator: " ")
        if let syn = synonyms[joined] { return syn }
        return words.map { synonyms[$0] ?? $0 }.joined(separator: " ")
    }

    static func textScore(_ q: String, _ label: String, role: String) -> Double {
        guard !label.isEmpty else { return 0 }
        if q == label { return 1.0 }
        let qw = Set(q.split(separator: " ")), lw = Set(label.split(separator: " "))
        if !qw.isEmpty && qw.isSubset(of: lw) { return max(0.9, 0.95 - Double(lw.count - qw.count) * 0.02) }
        if label.hasPrefix(q) && q.count >= 3 { return 0.9 }
        let inter = Double(qw.intersection(lw).count), uni = Double(qw.union(lw).count)
        return uni > 0 ? inter / uni * 0.85 : 0
    }

    // MARK: AX helpers

    private static func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
    }
    private static func label(of el: AXUIElement, role: String) -> String {
        for k in [kAXTitleAttribute, kAXDescriptionAttribute, "AXLabel"] {
            if let s = attr(el, k) as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty { return s }
        }
        if role == kAXStaticTextRole || role == kAXCellRole, let v = attr(el, kAXValueAttribute) as? String, v.count <= 60 { return v }
        if let t = attr(el, kAXTitleUIElementAttribute), let s = attr(t as! AXUIElement, kAXValueAttribute) as? String { return s }
        if let h = attr(el, kAXHelpAttribute) as? String, h.count <= 60 { return h }
        // a button whose name is in the text inside it
        if role == kAXButtonRole, let kids = attr(el, kAXChildrenAttribute) as? [AXUIElement] {
            for k in kids.prefix(4) { if let v = attr(k, kAXValueAttribute) as? String, !v.isEmpty, v.count <= 40 { return v } }
        }
        return ""
    }
    private static func frame(of el: AXUIElement) -> CGRect? {
        guard let pv = attr(el, kAXPositionAttribute), let sv = attr(el, kAXSizeAttribute) else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pv as! AXValue, .cgPoint, &p); AXValueGetValue(sv as! AXValue, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }
    private static func ms(_ t: Date) -> Int { Int(Date().timeIntervalSince(t) * 1000) }
    private static func log(_ s: String) { if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print(s) } }

    /// Apple's sentence embedding, loaded on first need and let go after 60 s unused.
    final class Embedder {
        static let shared = Embedder()
        private var cached: NLEmbedding?
        private var release: DispatchWorkItem?
        var model: NLEmbedding? {
            if cached == nil { cached = NLEmbedding.sentenceEmbedding(for: .english) }
            release?.cancel()
            let w = DispatchWorkItem { [weak self] in self?.cached = nil }
            release = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: w)
            return cached
        }
    }
}
