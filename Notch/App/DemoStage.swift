//
//  DemoStage.swift
//  Demo recordings only (NOTCH_DEMO_MODE=1 with NOTCH_STAGE=<html file>): Notch shows a clean full-screen
//  page in its OWN window, just above normal app windows. Other apps (and other agents driving a browser)
//  can't come in front of it, Notch's screenshots see only this page, and the recorder captures only Notch's
//  windows, so nothing private can reach the video.
//

import AppKit
import WebKit

@MainActor
enum DemoStage {
    static let title = "Notch demo stage"
    private static var window: NSWindow?
    private static var web: WKWebView?
    /// Switch the stage to another page in the same folder (script: "<stage photo.html>").
    /// "<stage notes.html|Notes>": the page, and the app it stands in for.
    static func load(_ spec: String) {
        guard let web, let base = ProcessInfo.processInfo.environment["NOTCH_STAGE"] else { return }
        let bits = spec.split(separator: "|", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
        if bits.count == 2 { appOverride = bits[1] }
        let url = URL(fileURLWithPath: base).deletingLastPathComponent().appendingPathComponent(bits[0])
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }
    /// Show any local page on the stage (e.g. what a background agent just made).
    static func open(_ url: URL) {
        guard let web else { return }
        appOverride = "Safari"
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }
    /// The app the stage stands in for (e.g. "Xcode"), named in "Looking at …" and the receipt.
    static var appName: String? { window == nil ? nil : appOverride ?? ProcessInfo.processInfo.environment["NOTCH_STAGE_APP"] }
    private static var appOverride: String?

    static func showIfAsked() {
        guard AppDelegate.showcase, let path = ProcessInfo.processInfo.environment["NOTCH_STAGE"],
              let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        let w = StageWindow(contentRect: screen.notchFrame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.title = title
        w.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue + 1)
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        w.isOpaque = true
        w.backgroundColor = .black
        let web = WKWebView(frame: NSRect(origin: .zero, size: screen.notchFrame.size))
        let url = URL(fileURLWithPath: path)
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        w.contentView = web
        self.web = web
        w.setFrame(screen.notchFrame, display: true)
        w.orderFrontRegardless()
        window = w
    }
}

/// The stage window. In demo screen mode its frame is smaller than the screen, and AppKit would push it below
/// the menu bar: keep it exactly where it is put (touching the top, like a MacBook screen).
final class StageWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        DemoScreen.size != nil ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
}

/// Demo recordings only (NOTCH_DEMO_SCREEN=1512x982): Notch acts as if the screen were a MacBook-sized
/// rectangle (points), centred at the top of the notch screen, so a take on a 16:9 monitor looks like a
/// MacBook screen. Every window Notch places stays inside it and the recorder films only it.
/// Unset: everything uses the real screen, unchanged.
enum DemoScreen {
    /// The size asked for, or nil when the mode is off.
    static let size: CGSize? = {
        guard let s = ProcessInfo.processInfo.environment["NOTCH_DEMO_SCREEN"]?.lowercased() else { return nil }
        let p = s.split(separator: "x").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard p.count == 2, p[0] > 100, p[1] > 100 else { return nil }
        return CGSize(width: p[0], height: p[1])
    }()

    /// The screen the demo rectangle sits on: the notch screen, else the primary display.
    @MainActor static var screen: NSScreen? {
        NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.screens.first
    }

    /// The demo rectangle in AppKit global coordinates for a real screen frame (centred, touching the top).
    static func rect(in frame: CGRect) -> CGRect {
        guard let s = size else { return frame }
        let w = min(s.width, frame.width), h = min(s.height, frame.height)
        return CGRect(x: (frame.midX - w / 2).rounded(), y: frame.maxY - h, width: w, height: h)
    }

    /// The demo rectangle inside a display, in display points with a top-left origin (ScreenCaptureKit's sourceRect).
    static func sourceRect(in frame: CGRect) -> CGRect {
        let r = rect(in: frame)
        return CGRect(x: r.minX - frame.minX, y: frame.maxY - r.maxY, width: r.width, height: r.height)
    }

    static func displayID(of s: NSScreen) -> CGDirectDisplayID? {
        (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

extension NSScreen {
    /// True when the demo screen mode is on and this is the screen it applies to.
    @MainActor var isDemoScreen: Bool {
        guard DemoScreen.size != nil, let d = DemoScreen.screen else { return false }
        return DemoScreen.displayID(of: d) == DemoScreen.displayID(of: self)
    }
    /// Where Notch places its windows: the screen's frame, or the demo rectangle in demo screen mode.
    @MainActor var notchFrame: NSRect { isDemoScreen ? DemoScreen.rect(in: frame) : frame }
    /// visibleFrame, or the demo rectangle less the menu bar in demo screen mode.
    @MainActor var notchVisibleFrame: NSRect {
        guard isDemoScreen else { return visibleFrame }
        let r = notchFrame, bar = max(0, frame.maxY - visibleFrame.maxY)
        return CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height - bar)
    }
}
