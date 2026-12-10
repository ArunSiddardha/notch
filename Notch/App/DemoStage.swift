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
        let w = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.title = title
        w.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue + 1)
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        w.isOpaque = true
        w.backgroundColor = .black
        let web = WKWebView(frame: NSRect(origin: .zero, size: screen.frame.size))
        let url = URL(fileURLWithPath: path)
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        w.contentView = web
        self.web = web
        w.setFrame(screen.frame, display: true)
        w.orderFrontRegardless()
        window = w
    }
}
