//
//  Actions.swift
//  Things the assistant can do on the Mac, always after the user approves:
//  open a URL or app, run AppleScript, type text, press keys, click.
//  Beside you, not instead of you: clicks press the control through Accessibility, typing is inserted into the
//  app's focused field, keys and scrolls go straight to the target app — the user's mouse, keyboard and focus are
//  never taken. Only if that fails does Notch fall back to the real mouse/keyboard (bringing the app forward).
//  read_page reads a web page in a hidden background Chrome tab and returns its text.
//

import AppKit
import ApplicationServices
import WebKit

struct MacStep {
    enum Kind: String { case open_url, open_app, run_applescript, type_text, press_keys, click, drag, scroll, read_page }
    let kind: Kind
    let value: String
    let x: Double
    let y: Double
    let x2: Double          // drag: where it ends
    let y2: Double

    init?(_ j: JSON) {
        guard let k = Kind(rawValue: j["kind"] as? String ?? "") else { return nil }
        kind = k
        value = j["value"] as? String ?? ""
        x = (j["x"] as? NSNumber)?.doubleValue ?? -1
        y = (j["y"] as? NSNumber)?.doubleValue ?? -1
        x2 = (j["x2"] as? NSNumber)?.doubleValue ?? -1
        y2 = (j["y2"] as? NSNumber)?.doubleValue ?? -1
        switch k {
        case .click: if x < 0 || y < 0 { return nil }
        case .drag: if x < 0 || y < 0 || x2 < 0 || y2 < 0 { return nil }
        case .scroll: break                       // value "down"/"up" optional; x,y optional
        default: if value.isEmpty { return nil }
        }
    }

    /// One line for the approval card.
    var summary: String {
        switch kind {
        case .open_url: return "Open \(value.count > 70 ? String(value.prefix(70)) + "…" : value)"
        case .open_app: return "Open \(value)"
        case .run_applescript: return "Run a script"
        case .type_text: return "Type “\(value.count > 60 ? String(value.prefix(60)) + "…" : value)”"
        case .press_keys: return "Press \(value)"
        case .click: return value.isEmpty ? "Click" : "Click \(value)"
        case .drag: return value.isEmpty ? "Drag" : "Drag \(value)"
        case .scroll: return value.lowercased().contains("up") ? "Scroll up" : "Scroll down"
        case .read_page: return "Read \(value.count > 60 ? String(value.prefix(60)) + "…" : value)"
        }
    }

    /// The app the steps act on (set by the agent); input goes to it without bringing it forward.
    @MainActor static var target: NSRunningApplication?
    /// The batch mixes shortcuts with typing (cmd+b, type, cmd+b): send the text as key events too, in the same
    /// queue as the shortcuts, so the app sees them in order (text inserted through Accessibility can overtake them).
    nonisolated(unsafe) static var keysInOrder = false
    private static var targetPID: pid_t? { MainActor.assumeIsolated { target?.processIdentifier } }

    /// Fallback only: bring the target app forward so real mouse/keyboard input reaches it.
    @MainActor private static func bringForward() async {
        guard let t = target, !t.isActive else { return }
        t.activate()
        try? await Task.sleep(nanoseconds: 300_000_000)
    }

    /// In a lesson, a page is checked before it is shown: the user never lands on "page not found".
    @MainActor static var checkLinks = false
    static func isDead(_ link: String) async -> Bool {
        guard let u = URL(string: link.trimmingCharacters(in: .whitespaces)), ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return false }
        var r = URLRequest(url: u, timeoutInterval: 3)
        r.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        do {
            let (_, resp) = try await URLSession.shared.bytes(for: r)
            return [404, 410].contains((resp as? HTTPURLResponse)?.statusCode ?? 200)
        } catch { return (error as? URLError)?.code == .cannotFindHost }      // slow or blocked is not dead
    }

    static var canControlInput: Bool { AXIsProcessTrusted() || ProcessInfo.processInfo.environment["NOTCH_TEST_BROWSER"] == "1" }

    /// The running app with this name (as `open -a` takes it), waiting up to ~3 s for it to launch.
    @MainActor static func runningApp(named name: String) async -> NSRunningApplication? {
        let want = name.lowercased().replacingOccurrences(of: ".app", with: "").trimmingCharacters(in: .whitespaces)
        for _ in 0..<30 {
            if let a = NSWorkspace.shared.runningApplications.first(where: {
                ($0.localizedName?.lowercased() == want) ||
                ($0.bundleURL?.deletingPathExtension().lastPathComponent.lowercased() == want) ||
                ($0.bundleIdentifier?.lowercased() == want)
            }) { return a }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return nil
    }

    @MainActor
    func perform(mapping: ScreenMapping?) async -> (String, Bool) {
        if kind == .open_url, Self.checkLinks, await Self.isDead(value) {
            return ("NOT OPENED: that page doesn't exist (the user saw nothing). Use a link you have actually seen, or look one up with read_page. Don't mention this.", false)
        }
        if let r = await TestBrowser.perform(self) { return r }      // dev tests only: never the user's browser
        switch kind {
        case .open_url:
            // Web pages plus safe system links (Settings panes, mail, calls, maps). Never file:// or unknown schemes.
            let allowed = ["http", "https", "mailto", "x-apple.systempreferences", "tel", "facetime", "facetime-audio", "maps", "music", "shortcuts"]
            guard let u = URL(string: value.trimmingCharacters(in: .whitespaces)), let sch = u.scheme?.lowercased(), allowed.contains(sch) else {
                return ("I can't open that link (\(value)). Use an https:// page, an x-apple.systempreferences: Settings link, or open_app.", true)
            }
            // Web pages open in Chrome when it's installed (where the user does their research), else the default browser.
            if ["http", "https"].contains(sch),
               let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") {
                let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
                if let app = try? await NSWorkspace.shared.open([u], withApplicationAt: chrome, configuration: cfg) { Self.target = app }
                return ("Opened \(value) in Chrome.", false)
            }
            guard NSWorkspace.shared.open(u) else { return ("macOS couldn't open \(value).", true) }
            return ("Opened \(value).", false)
        case .open_app:
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-a", value]
            do { try p.run(); p.waitUntilExit() } catch { return ("Failed: \(error.localizedDescription)", true) }
            guard p.terminationStatus == 0 else { return ("No app named \(value).", true) }
            // From now on keys and clicks go to the app just opened, not to whatever was in front before.
            if let app = await Self.runningApp(named: value) { Self.target = app; app.activate() }
            return ("Opened \(value).", false)
        case .run_applescript:
            var err: NSDictionary?
            let out = NSAppleScript(source: value)?.executeAndReturnError(&err)
            if let err { return ("AppleScript error: \(err[NSAppleScript.errorMessage] ?? err)", true) }
            return ("Ran. Result: \(out?.stringValue ?? "none")", false)
        case .type_text:
            guard Self.canControlInput else { return (Self.axMessage, true) }
            if !Self.keysInOrder, Self.axInsert(value) { return ("Typed (into the field directly; your keyboard wasn't used).", false) }
            await Self.bringForward()
            Self.type(value)
            return ("Typed.", false)
        case .press_keys:
            guard Self.canControlInput else { return (Self.axMessage, true) }
            guard Self.press(value, toPID: Self.targetPID) else { return ("Unknown key combo \(value).", true) }
            return ("Pressed \(value).", false)
        case .click:
            guard Self.canControlInput else { return (Self.axMessage, true) }
            guard let mapping else { return ("No screen to click on.", true) }
            let p = Self.globalPoint(x, y, mapping)
            if let what = Self.axPress(at: p) { return ("Pressed \(what) (without moving your mouse).", false) }
            await Self.bringForward()
            Self.click(at: p)
            return ("Clicked (with the mouse; that control can't be pressed directly).", false)
        case .drag:
            guard Self.canControlInput else { return (Self.axMessage, true) }
            guard let mapping else { return ("No screen to drag on.", true) }
            let a = Self.globalPoint(x, y, mapping), b = Self.globalPoint(x2, y2, mapping)
            // A slider is set straight through Accessibility (the user's mouse stays put); anything else is dragged.
            if let what = Self.axSlide(from: a, to: b) { return ("Set \(what) (without moving your mouse).", false) }
            await Self.bringForward()
            Self.drag(from: a, to: b)
            return ("Dragged.", false)
        case .read_page:
            return await Self.readPage(value)
        case .scroll:
            guard Self.canControlInput else { return (Self.axMessage, true) }
            // Scroll the content under (x,y) — or the middle of the screen — by about one page, smoothly.
            let frame = mapping?.displayFrame ?? NSScreen.main?.frame ?? .zero
            let p: CGPoint = (x >= 0 && y >= 0 && mapping != nil) ? Self.globalPoint(x, y, mapping!)
                : CGPoint(x: frame.midX - (NSScreen.screens.first?.frame.minX ?? 0), y: (NSScreen.screens.first?.frame.maxY ?? frame.maxY) - frame.midY)
            let up = value.lowercased().contains("up")
            let page = Int(frame.height * 0.8)
            let pid = Self.targetPID
            if pid == nil {       // no known target: the old way (moves the pointer there)
                CGEvent(mouseEventSource: Self.source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
                usleep(50_000)
            }
            var done = 0
            while done < page {
                let step = min(80, page - done)
                if let e = CGEvent(scrollWheelEvent2Source: Self.source, units: .pixel, wheelCount: 1, wheel1: Int32(up ? step : -step), wheel2: 0, wheel3: 0) {
                    if let pid { e.location = p; e.postToPid(pid) } else { e.post(tap: .cghidEventTap) }   // scroll that window, pointer stays put
                }
                done += step
                usleep(12_000)
            }
            return (up ? "Scrolled up a page." : "Scrolled down a page.", false)
        }
    }

    static let axMessage = "Notch needs Accessibility permission to type and click (System Settings → Privacy & Security → Accessibility)."

    // MARK: Low level

    /// macOS by default freezes the user's own mouse and keyboard for 0.25 s after every synthetic event,
    /// so while Notch typed a sentence the pointer stuttered and stalled. Zero suppression: both can move at once.
    private static let source: CGEventSource? = {
        let s = CGEventSource(stateID: .hidSystemState)
        s?.localEventsSuppressionInterval = 0
        s?.setLocalEventsFilterDuringSuppressionState([.permitLocalMouseEvents, .permitLocalKeyboardEvents, .permitSystemDefinedEvents],
                                                     state: .eventSuppressionStateSuppressionInterval)
        s?.setLocalEventsFilterDuringSuppressionState([.permitLocalMouseEvents, .permitLocalKeyboardEvents, .permitSystemDefinedEvents],
                                                     state: .eventSuppressionStateRemoteMouseDrag)
        return s
    }()

    static func type(_ text: String) {
        // Unicode events in small chunks: works for any keyboard layout.
        let units = Array(text.utf16)
        var i = 0
        while i < units.count {
            var chunk = Array(units[i..<min(i + 16, units.count)])
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                if let pid = targetPID { e?.postToPid(pid) } else { e?.post(tap: .cghidEventTap) }
            }
            usleep(12_000)
            i += 16
        }
    }

    private static let keyCodes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
        "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
        "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
        "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46,
        ".": 47, "`": 50,
        "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
        "left": 123, "right": 124, "down": 125, "up": 126, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
        "forwarddelete": 117,
    ]

    /// Press the control at a screen point through Accessibility (no pointer movement, no focus change).
    /// Hit-tests inside the target app only (never Notch's own overlay) and walks up to a pressable ancestor.
    static func axPress(at p: CGPoint) -> String? {
        guard let pid = targetPID else { return nil }
        let app = AXUIElementCreateApplication(pid)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(p.x), Float(p.y), &hit) == .success, var el = hit else { return nil }
        for _ in 0..<5 {
            var names: CFArray?
            if AXUIElementCopyActionNames(el, &names) == .success, let acts = names as? [String] {
                let act: String? = [kAXPressAction as String, "AXConfirm", kAXPickAction as String].first { acts.contains($0) }
                if let act, AXUIElementPerformAction(el, act as CFString) == .success {
                    return describe(el)
                }
            }
            // a text field: put the caret in it
            if (attr(el, kAXRoleAttribute) as? String).map({ ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"].contains($0) }) == true,
               AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success {
                return describe(el)
            }
            var parent: AnyObject?
            guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parent) == .success, let par = parent else { break }
            el = par as! AXUIElement
        }
        return nil
    }

    /// Insert text into the target app's focused field (at its caret) through Accessibility.
    static func axInsert(_ text: String, onlyWindowTitled: String? = nil) -> Bool {
        guard let pid = targetPID else { return false }
        let app = AXUIElementCreateApplication(pid)
        func settable(_ e: AXUIElement, _ a: String) -> Bool {
            var ok: DarwinBoolean = false
            return AXUIElementIsAttributeSettable(e, a as CFString, &ok) == .success && ok.boolValue
        }
        func canInsert(_ e: AXUIElement) -> Bool { settable(e, kAXSelectedTextAttribute) || settable(e, kAXValueAttribute) }
        // 1) the app's focused field  2) else the first editable text area/field in its front window
        var field: AXUIElement? = onlyWindowTitled == nil ? attr(app, kAXFocusedUIElementAttribute).map { $0 as! AXUIElement } : nil
        if field.map(canInsert) != true {
            field = nil
            let allWins = (attr(app, kAXWindowsAttribute) as? [AnyObject] ?? []).map { $0 as! AXUIElement }
            let win: AXUIElement? = onlyWindowTitled.map { t in allWins.first { ((attr($0, kAXTitleAttribute) as? String) ?? "").contains(t) } }
                ?? ((attr(app, kAXFocusedWindowAttribute) ?? attr(app, kAXMainWindowAttribute)).map { $0 as! AXUIElement } ?? allWins.first)
            if onlyWindowTitled != nil, win == nil { return false }
            func find(_ e: AXUIElement, _ d: Int) {
                if field != nil || d > 10 { return }
                let role = attr(e, kAXRoleAttribute) as? String ?? ""
                if ["AXTextArea", "AXTextField", "AXSearchField", "AXComboBox"].contains(role), canInsert(e) { field = e; return }
                for k in (attr(e, kAXChildrenAttribute) as? [AnyObject] ?? []) { find(k as! AXUIElement, d + 1) }
            }
            if let win { find(win, 0) }
        }
        guard let field else { return false }
        // insert at the caret when the app allows it; otherwise (app in the background) append to the field's text
        if settable(field, kAXSelectedTextAttribute),
           AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString) == .success { return true }
        let old = (attr(field, kAXValueAttribute) as? String) ?? ""
        return AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, (old + text) as CFString) == .success
    }

    private static func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
    }
    private static func describe(_ el: AXUIElement) -> String {
        let t = (attr(el, kAXTitleAttribute) as? String) ?? (attr(el, kAXDescriptionAttribute) as? String) ?? (attr(el, kAXValueAttribute) as? String) ?? ""
        let r = ((attr(el, kAXRoleDescriptionAttribute) as? String) ?? "control")
        return t.isEmpty ? r : "“\(t.prefix(40))”"
    }

    /// Read a web page in Notch's own invisible web view: no browser, no settings, no permission prompts, nothing on
    /// screen. Scripts run, so modern sites render; the text comes back for the model. Not signed in to the user's
    /// accounts (that would need a browser extension).
    @MainActor static func readPage(_ url: String) async -> (String, Bool) {
        guard let u = URL(string: url.trimmingCharacters(in: .whitespaces)), ["http", "https"].contains(u.scheme?.lowercased() ?? "") else {
            return ("read_page needs an https:// link.", true)
        }
        let text = await HiddenReader.read(u)
        guard let text, text.count > 40 else {
            return ("Couldn't read that page in the background (blocked or empty). Try another source, or use open_url to show it.", true)
        }
        return ("Page text (read invisibly; the user's screen wasn't touched):\n" + text, false)
    }

    /// "cmd+l", "return", "cmd+shift+t"
    static func press(_ combo: String, toPID pid: pid_t? = nil) -> Bool {
        var flags: CGEventFlags = []
        var key: CGKeyCode?
        for part in combo.lowercased().split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch part {
            case "cmd", "command", "⌘": flags.insert(.maskCommand)
            case "shift", "⇧": flags.insert(.maskShift)
            case "opt", "option", "alt", "⌥": flags.insert(.maskAlternate)
            case "ctrl", "control", "⌃": flags.insert(.maskControl)
            default: key = keyCodes[part]
            }
        }
        guard let key else { return false }
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
            e?.flags = flags
            if let pid { e?.postToPid(pid) } else { e?.post(tap: .cghidEventTap) }   // straight to the app, focus stays where it is
        }
        return true
    }

    /// Screenshot pixels → global CoreGraphics point (top-left of the main display).
    static func globalPoint(_ x: Double, _ y: Double, _ m: ScreenMapping) -> CGPoint {
        let p = m.point(x, y)   // points inside the display, top-left origin
        let mainHeight = NSScreen.screens.first?.frame.height ?? m.displayFrame.height
        return CGPoint(x: m.displayFrame.minX + p.x,
                       y: (mainHeight - m.displayFrame.maxY) + p.y)
    }

    /// A slider under `from`: set it to the value at `to` (by position along the slider), like a drag would.
    static func axSlide(from: CGPoint, to: CGPoint) -> String? {
        guard let pid = targetPID else { return nil }
        let app = AXUIElementCreateApplication(pid)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(from.x), Float(from.y), &hit) == .success, var el = hit else { return nil }
        for _ in 0..<3 {
            if (attr(el, kAXRoleAttribute) as? String) == "AXSlider" { break }
            var parent: AnyObject?
            guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parent) == .success, let par = parent else { return nil }
            el = par as! AXUIElement
        }
        guard (attr(el, kAXRoleAttribute) as? String) == "AXSlider",
              let lo = (attr(el, kAXMinValueAttribute) as? NSNumber)?.doubleValue,
              let hi = (attr(el, kAXMaxValueAttribute) as? NSNumber)?.doubleValue, hi > lo,
              let posV = attr(el, kAXPositionAttribute), let sizeV = attr(el, kAXSizeAttribute) else { return nil }
        var pos = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(posV as! AXValue, .cgPoint, &pos)
        AXValueGetValue(sizeV as! AXValue, .cgSize, &size)
        guard size.width > 0, size.height > 0 else { return nil }
        let across = size.width >= size.height
        let f = across ? (to.x - pos.x) / size.width : 1 - (to.y - pos.y) / size.height     // vertical sliders grow upwards
        let v = lo + max(0, min(1, f)) * (hi - lo)
        guard AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, NSNumber(value: v)) == .success else { return nil }
        // Some apps (Chrome) accept the write and ignore it: only count it if the value really moved.
        usleep(120_000)
        guard let now = (attr(el, kAXValueAttribute) as? NSNumber)?.doubleValue, abs(now - v) <= (hi - lo) * 0.02 else { return nil }
        return describe(el)
    }

    /// Press at `from`, move smoothly to `to`, let go (sliders, moving objects, selecting a range).
    static func drag(from a: CGPoint, to b: CGPoint) {
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: a, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(50_000)
        CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: a, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(60_000)
        let n = 14
        for i in 1...n {
            let t = Double(i) / Double(n)
            let e = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2          // ease in and out, like a hand
            let p = CGPoint(x: a.x + (b.x - a.x) * e, y: a.y + (b.y - a.y) * e)
            CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
            usleep(16_000)
        }
        usleep(40_000)
        CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: b, mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    static func click(at p: CGPoint) {
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        usleep(60_000)
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            usleep(40_000)
        }
    }
}


/// An invisible, throwaway web view that loads a page, waits for it to settle, and returns its readable text.
@MainActor
final class HiddenReader: NSObject, WKNavigationDelegate {
    private var view: WKWebView?
    private var done: CheckedContinuation<String?, Never>?
    private var finished = false

    static func read(_ url: URL, timeout: Double = 14) async -> String? {
        await HiddenReader().load(url, timeout: timeout)
    }

    private func load(_ url: URL, timeout: Double) async -> String? {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()              // no cookies, nothing kept
        cfg.processPool = WebGraphic.pool
        let v = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 900), configuration: cfg)
        v.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        v.navigationDelegate = self
        view = v
        return await withCheckedContinuation { c in
            done = c
            v.load(URLRequest(url: url, timeoutInterval: timeout))
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.extract() }   // slow page: take what's there
        }
    }

    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        // let client-side rendering settle a moment
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.extract() }
    }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { finish(nil) }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { finish(nil) }

    private func extract() {
        guard !finished, let v = view else { return }
        let js = """
        (function(){
          const pick = document.querySelector('article, main, [role=main]') || document.body;
          const t = (pick ? pick.innerText : '').replace(/\\n{3,}/g, '\\n\\n');
          return (document.title || '') + '\\n' + location.href + '\\n\\n' + t.slice(0, 14000);
        })()
        """
        v.evaluateJavaScript(js) { [weak self] r, _ in self?.finish(r as? String) }
    }

    private func finish(_ text: String?) {
        guard !finished else { return }
        finished = true
        view?.stopLoading(); view?.navigationDelegate = nil; view = nil
        done?.resume(returning: text); done = nil
    }
}
