//
//  PersonalContext.swift
//  A few lines about "right now" that go with each question, so Notch
//  understands "this", "here" and "what I was doing" without being told:
//  local time, the app and window the user is in, their next event, and what
//  they talked to Notch about recently. Built on the Mac; nothing extra leaves
//  it except these lines with the question the user asked.
//

import AppKit
import CoreGraphics
import EventKit

@MainActor
enum PersonalContext {
    static func lines(app: NSRunningApplication?, currentChat: UUID) -> String {
        var out: [String] = []
        let f = DateFormatter()
        f.dateFormat = "EEEE d MMMM, h:mm a"
        out.append("Now: \(f.string(from: Date())) (\(TimeZone.current.identifier)).")
        if let app {
            let title = windowTitle(of: app)
            out.append("Working in: \(app.localizedName ?? "an app")" + (title.map { " (window: \($0))" } ?? "") + ".")
        }
        // Always say what we know about the calendar, so the answer never has to promise "I'll check".
        if EKEventStore.authorizationStatus(for: .event) != .fullAccess {
            out.append("Calendar: not connected (to see it, the user turns on Calendar access for Notch).")
        } else if let cal = ModuleCenter.shared.modules.compactMap({ $0 as? CalendarModule }).first, let e = cal.nextEvent {
            let mins = Int(e.start.timeIntervalSinceNow / 60)
            let when = mins <= 0 ? "now" : mins < 90 ? "in \(mins) min" : DateFormatter.localizedString(from: e.start, dateStyle: .none, timeStyle: .short)
            out.append("Next on their calendar: \(e.title) (\(when)).")
        } else {
            out.append("Calendar: nothing else on today.")
        }
        let recent = ChatStore.shared.chats.filter { $0.id != currentChat }.prefix(3).map(\.title)
        if !recent.isEmpty { out.append("Recently asked Notch about: " + recent.joined(separator: "; ") + ".") }
        return "About the user right now (use only if relevant):\n" + out.joined(separator: "\n")
    }

    /// The app the user is actually looking at: the frontmost app, or — if it has no window on screen
    /// (e.g. Activity Monitor left active with its window closed) — the owner of the top visible window.
    static func visibleApp() -> NSRunningApplication? {
        let front = NSWorkspace.shared.frontmostApplication
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return front }
        let normal = list.filter { ($0[kCGWindowLayer as String] as? Int) == 0 && (($0[kCGWindowBounds as String] as? [String: CGFloat])?["Height"] ?? 0) > 100 }
        let me = ProcessInfo.processInfo.processIdentifier
        if let front, normal.contains(where: { ($0[kCGWindowOwnerPID as String] as? pid_t) == front.processIdentifier }) { return front }
        guard let pid = normal.first(where: { ($0[kCGWindowOwnerPID as String] as? pid_t) != me })?[kCGWindowOwnerPID as String] as? pid_t
        else { return front }
        return NSRunningApplication(processIdentifier: pid) ?? front
    }

    /// Title of the app's front window (needs Screen Recording, which Notch has when it can look).
    private static func windowTitle(of app: NSRunningApplication) -> String? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let w = list.first { ($0[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier && ($0[kCGWindowLayer as String] as? Int) == 0
            && !((($0[kCGWindowName as String] as? String) ?? "").isEmpty) }
        guard let t = w?[kCGWindowName as String] as? String else { return nil }
        return t.count > 80 ? String(t.prefix(77)) + "…" : t
    }

    /// True when the front app fills the whole screen (full-screen video, Keynote, games).
    static func frontAppIsFullScreen(on screen: NSScreen) -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier != Bundle.main.bundleIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        let primaryH = NSScreen.screens.first?.frame.height ?? screen.frame.height
        // A real full-screen space has no menu bar on that display (it auto-hides). This rules out
        // invisible screen-sized windows some apps keep around.
        let menuBarShowing = list.contains { w in
            (w[kCGWindowOwnerName as String] as? String) == "Window Server" && (w[kCGWindowName as String] as? String) == "Menubar"
            && { () -> Bool in
                guard let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
                let mx = b["X"] ?? 0
                return mx >= screen.frame.minX - 1 && mx < screen.frame.maxX
            }()
        }
        if menuBarShowing { return false }
        // CG window bounds are top-left based on the primary display; convert the screen frame to match.
        let sf = screen.frame
        let target = CGRect(x: sf.minX, y: primaryH - sf.maxY, width: sf.width, height: sf.height)
        return list.contains { w in
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            return abs(r.minX - target.minX) < 2 && abs(r.minY - target.minY) < 2 && abs(r.width - target.width) < 2 && abs(r.height - target.height) < 2
        }
    }
}
