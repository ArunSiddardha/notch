//
//  NotificationsModule.swift
//  Notifications grow out of the notch, Dynamic-Island style. macOS has no public API for other apps'
//  notifications, so Notch reads the banners macOS itself shows (through Accessibility, which Notch already has
//  for clicking): app, title, text and the banner's own buttons. Tapping opens what the banner would open.
//  Private apps (Messages, Mail, password managers…) are marked private: the island shows who, not what, unless
//  the user allows previews. Nothing is stored or sent anywhere; the last few stay in memory only for
//  "what did I miss?". Event-driven: one Accessibility observer, no polling. Off switch: "notch notifications off".
//  Our own design.
//

import AppKit
import ApplicationServices
import SwiftUI

@MainActor
final class NotificationsModule: NotchModule {
    static weak var shared: NotificationsModule?
    let id = "notifications"
    let title = "Notifications"
    let symbol = "bell"
    @Published private(set) var recent: [(app: String, title: String, at: Date)] = []
    private var observer: AXObserver?
    private var ncPID: pid_t = 0
    private var seen: Set<String> = []
    private var scanWork: DispatchWorkItem?
    private var started = Date()

    init() { Self.shared = self }

    var livePriority: Int { 0 }
    var compactLeading: AnyView? { nil }
    var compactTrailing: AnyView? { nil }
    var card: AnyView? { nil }
    var quiet: Bool { true }

    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "notchNotifications") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "notchNotifications"); newValue ? attach() : detach() }
    }

    func start() {
        if AppDelegate.devRun && ProcessInfo.processInfo.environment["NOTCH_NOTIF_TEST"] == nil { return }
        attach()
        if ProcessInfo.processInfo.environment["NOTCH_NOTIF_TEST"] == "dump" {
            // dev: print what is in Notification Center now, as the island would get it (nothing is posted)
            setvbuf(stdout, nil, _IONBF, 0)
            for n in scanAll() {
                let b = Self.bundleID(forAppNamed: n.app)
                print("NOTIF app=\(n.app) bundle=\(b ?? "?") private=\(b.map { Privacy.privateBundleIDs.contains($0) } ?? false) title=\(n.title.prefix(40)) actions=\(n.actions.map(Self.label))")
            }
            print("NOTIF trusted=\(AXIsProcessTrusted()) observer=\(observer != nil)")
            NSApp.terminate(nil)
        }
        // Notification Center restarts now and then (and after login): re-attach when it does
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == Self.ncBundle { MainActor.assumeIsolated { self?.attach() } }
        }
    }

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "notifications.recent", help: "Notifications the user got recently (app and title only; private apps show only the app). Use for 'what did I miss?'.") { [weak self] _ in
                guard let self, !self.recent.isEmpty else { return "No notifications since Notch started." }
                let f = DateFormatter(); f.dateFormat = "HH:mm"
                return self.recent.prefix(15).map { "\(f.string(from: $0.at)) \($0.app): \($0.title)" }.joined(separator: "\n")
            },
            ModuleCommand(name: "notifications.mirror", help: "Show notifications in the notch, or stop. args: on | off.") { [weak self] a in
                guard let self else { return "" }
                self.enabled = !a.lowercased().contains("off")
                return self.enabled ? "Notifications will show in the notch." : "Notifications stay in the corner only."
            },
        ]
    }

    // MARK: Accessibility observer on Notification Center

    nonisolated private static let ncBundle = "com.apple.notificationcenterui"

    private func attach() {
        detach()
        guard enabled, AXIsProcessTrusted(),
              let nc = NSRunningApplication.runningApplications(withBundleIdentifier: Self.ncBundle).first else { return }
        ncPID = nc.processIdentifier
        var obs: AXObserver?
        let cb: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let me = Unmanaged<NotificationsModule>.fromOpaque(refcon).takeUnretainedValue()
            DispatchQueue.main.async { MainActor.assumeIsolated { me.scheduleScan() } }
        }
        guard AXObserverCreate(ncPID, cb, &obs) == .success, let obs else { return }
        let app = AXUIElementCreateApplication(ncPID)
        let me = Unmanaged.passUnretained(self).toOpaque()
        for n in [kAXWindowCreatedNotification, kAXCreatedNotification, kAXLayoutChangedNotification] {
            AXObserverAddNotification(obs, app, n as CFString, me)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observer = obs
        // what's already in Notification Center is old news: mark it seen without showing it
        started = Date()
        for n in scanAll() { seen.insert(n.key) }
    }

    private func detach() {
        if let o = observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .defaultMode) }
        observer = nil
    }

    /// Several AX events arrive per banner; read once they settle.
    private func scheduleScan() {
        scanWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.scan() } }
        scanWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: w)
    }

    struct Found { let key: String; let app: String; let title: String; let body: String; let element: AXUIElement; let actions: [String] }

    private func scan() {
        guard enabled else { return }
        // the user opened Notification Center itself: they're reading the list, don't echo it
        if centerIsOpen() { for n in scanAll() { seen.insert(n.key) }; return }
        var posted = 0
        for n in scanAll() where !seen.contains(n.key) {
            seen.insert(n.key)
            guard posted < 3 else { continue }                       // a burst: show the first few, the rest are in NC
            post(n); posted += 1
        }
        if seen.count > 500 { seen = Set(seen.suffix(200)) }
    }

    private func scanAll() -> [Found] {
        guard ncPID != 0 else { return [] }
        var out: [Found] = []
        let app = AXUIElementCreateApplication(ncPID)
        func walk(_ e: AXUIElement, _ d: Int) {
            if d > 12 { return }
            let sub = Self.attr(e, kAXSubroleAttribute) as? String ?? ""
            if sub.hasPrefix("AXNotificationCenter"), sub != "AXNotificationCenterAlertStack", let f = Self.parse(e) { out.append(f); return }
            for k in (Self.attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(k, d + 1) }
        }
        for w in (Self.attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? [] { walk(w, 0) }
        return out
    }

    private func centerIsOpen() -> Bool {
        let app = AXUIElementCreateApplication(ncPID)
        for w in (Self.attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
            var size = CGSize.zero
            if let v = Self.attr(w, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &size) }
            if size.height > (NSScreen.main?.frame.height ?? 900) * 0.6 { return true }   // the full list, not a banner
        }
        return false
    }

    /// "App, Title, Body" is how macOS describes a notification; title and body are also separate texts.
    static func parse(_ e: AXUIElement) -> Found? {
        var title = "", body = "", subtitle = ""
        for k in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
            let id = attr(k, kAXIdentifierAttribute) as? String ?? ""
            let v = attr(k, kAXValueAttribute) as? String ?? ""
            if id == "title" { title = v } else if id == "body" { body = v } else if id == "subtitle" { subtitle = v }
        }
        let desc = attr(e, kAXDescriptionAttribute) as? String ?? ""
        guard !title.isEmpty || !body.isEmpty else { return nil }
        var app = ""
        if !title.isEmpty, desc.hasPrefix(title) { app = "macOS" }                    // system alerts have no app part
        else if !title.isEmpty, let r = desc.range(of: ", " + title) { app = String(desc[..<r.lowerBound]) }
        else if let r = desc.range(of: ", ") { app = String(desc[..<r.lowerBound]) }
        let key = (attr(e, kAXIdentifierAttribute) as? String) ?? "\(app)|\(title)|\(body.prefix(60))"
        var names: CFArray?; AXUIElementCopyActionNames(e, &names)
        let actions = ((names as? [String]) ?? []).compactMap { a -> String? in
            guard a.hasPrefix("Name:") else { return nil }
            return a
        }
        return Found(key: key, app: app, title: title, body: subtitle.isEmpty ? body : "\(subtitle) · \(body)", element: e, actions: actions)
    }

    private func post(_ n: Found) {
        let bundle = Self.bundleID(forAppNamed: n.app)
        let isPrivate = bundle.map { Privacy.privateBundleIDs.contains($0) } ?? false
        recent.insert((n.app.isEmpty ? "An app" : n.app, isPrivate ? "(private)" : n.title, Date()), at: 0)
        if recent.count > 30 { recent.removeLast() }
        let el = n.element
        var actions = [IslandAction(label: "Open", primary: true) {
            if AXUIElementPerformAction(el, kAXPressAction as CFString) != .success, let b = bundle,
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: b) {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
        }]
        // the banner's own first useful button (Reply, Snooze, Mark as Read…), pressed on the real banner
        let skip = ["Close", "Show Details", "Options", "Clear", "Show", "Manage", "Don’t Allow", "Allow"]
        if let a = n.actions.first(where: { full in !skip.contains(Self.label(full)) }) {
            actions.append(IslandAction(label: Self.label(a), primary: false) { _ = AXUIElementPerformAction(el, a as CFString) })
        }
        IslandEvents.shared.post(IslandEvent(icon: Self.symbol(for: bundle), app: n.app.isEmpty ? "Notification" : n.app, appBundle: bundle,
                                             title: n.title, body: n.body, actions: actions, priority: .normal,
                                             sticky: false, privateApp: isPrivate))
    }

    static func label(_ full: String) -> String {
        full.components(separatedBy: "\n").first?.replacingOccurrences(of: "Name:", with: "") ?? full
    }

    private static func symbol(for bundle: String?) -> String {
        switch bundle {
        case "com.apple.MobileSMS": return "message.fill"
        case "com.apple.mail": return "envelope.fill"
        case "com.apple.iCal": return "calendar"
        case "com.apple.reminders": return "checklist"
        case "com.tinyspeck.slackmacgap": return "number"
        default: return "bell.fill"
        }
    }

    /// "Messages" → com.apple.MobileSMS: a running app first, then the usual app folders (cached).
    private static var bundleCache: [String: String?] = [:]
    static func bundleID(forAppNamed name: String) -> String? {
        guard !name.isEmpty else { return nil }
        if let c = bundleCache[name] { return c }
        var found = NSWorkspace.shared.runningApplications.first { $0.localizedName == name }?.bundleIdentifier
        if found == nil {
            for dir in ["/Applications", "/System/Applications", "/System/Applications/Utilities"] {
                let u = URL(fileURLWithPath: dir).appendingPathComponent(name + ".app")
                if let b = Bundle(url: u)?.bundleIdentifier { found = b; break }
            }
        }
        bundleCache[name] = found
        return found
    }

    static func attr(_ e: AXUIElement, _ n: String) -> AnyObject? {
        var v: AnyObject?; AXUIElementCopyAttributeValue(e, n as CFString, &v); return v
    }
}
