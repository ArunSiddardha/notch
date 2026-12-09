//
//  Lyrics.swift
//  "Lyrics" in Now Playing: shows the song's lyrics where they are licensed. Notch never copies or stores lyrics.
//  1. In Apple Music or Spotify: bring the player forward and open its own lyrics view (pressing its menu item
//     through Accessibility, which Notch already has for clicking).
//  2. Anywhere else (a browser, or a player without a lyrics menu): open the song's lyrics page on Musixmatch,
//     the licensed lyrics service that Spotify itself uses.
//  Our own design.
//

import AppKit
import ApplicationServices

@MainActor
enum Lyrics {
    /// Returns what happened, in a short sentence (for the AI or a tooltip).
    @discardableResult
    static func open(title: String, artist: String, bundleID: String) async -> String {
        guard !title.isEmpty else { return "Nothing is playing." }
        if !bundleID.isEmpty, let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            app.activate()
            try? await Task.sleep(nanoseconds: 350_000_000)
            if AXIsProcessTrusted(), pressMenuItem(containing: "lyrics", in: app) { return "Showing the lyrics in \(app.localizedName ?? "the player")." }
        }
        var c = URLComponents(string: "https://www.musixmatch.com/search")!
        c.queryItems = [URLQueryItem(name: "query", value: "\(artist) \(title)".trimmingCharacters(in: .whitespaces))]
        if let u = c.url { NSWorkspace.shared.open(u) }
        return "Opened the lyrics for \(title) on Musixmatch."
    }

    /// Finds a menu item whose title contains `word` (e.g. Music's View › Lyrics) and presses it.
    private static func pressMenuItem(containing word: String, in app: NSRunningApplication) -> Bool {
        let a = AXUIElementCreateApplication(app.processIdentifier)
        guard let bar = attr(a, kAXMenuBarAttribute) else { return false }
        let barEl = bar as! AXUIElement
        func search(_ e: AXUIElement, _ depth: Int) -> AXUIElement? {
            if depth > 4 { return nil }
            for k in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                if let t = attr(k, kAXTitleAttribute) as? String, t.localizedCaseInsensitiveContains(word),
                   (attr(k, kAXRoleAttribute) as? String) == kAXMenuItemRole, (attr(k, kAXEnabledAttribute) as? Bool) != false {
                    return k
                }
                if let f = search(k, depth + 1) { return f }
            }
            return nil
        }
        guard let item = search(barEl, 0) else { return false }
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
    }

    private static func attr(_ e: AXUIElement, _ n: String) -> AnyObject? {
        var v: AnyObject?; AXUIElementCopyAttributeValue(e, n as CFString, &v); return v
    }
}
