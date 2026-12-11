//
//  MarkMode.swift
//  Mark part of the screen: it dims, you drag a box around what you mean,
//  and only that area is shared with your question.
//  Plain AppKit (no SwiftUI in the event path) so it never swallows input.
//  Ways out, always: Esc, right-click, a click without dragging, the Cancel
//  pill at the top, or 30 seconds of nothing.
//

import AppKit

/// Non-activating layer used while the user talks: catches the mouse for drawing
/// without taking focus from the app they're in.
final class PassiveMarkPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class MarkWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class MarkCanvas: NSView {
    var start: CGPoint?
    var current: CGPoint?
    /// The freehand line the user drew (circle, scribble or box: anything goes).
    var points: [CGPoint] = []
    /// Quiet mode = while holding the talk shortcut: no dimming, no Cancel, clicks don't end it.
    var quiet = false

    /// The area to share around what was drawn (with a margin), or nil if it was just a click.
    func sharedArea() -> CGRect? {
        guard let r = rect, r.width > 12 || r.height > 12, max(r.width, r.height) > 20 else { return nil }
        var area = r.insetBy(dx: -12, dy: -12)
        if area.width < 120 { area = area.insetBy(dx: -(120 - area.width) / 2, dy: 0) }
        if area.height < 80 { area = area.insetBy(dx: 0, dy: -(80 - area.height) / 2) }
        return area.intersection(bounds)
    }
    var onFinish: ((CGRect?) -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    /// Bounding box of what was drawn.
    var rect: CGRect? {
        guard points.count > 1 else { return nil }
        let xs = points.map(\.x), ys = points.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    private var penPath: NSBezierPath {
        let p = NSBezierPath()
        guard let f = points.first else { return p }
        p.move(to: f)
        // Smooth the line through midpoints so it looks like a pen, not a polyline.
        for i in 1..<points.count {
            let mid = CGPoint(x: (points[i - 1].x + points[i].x) / 2, y: (points[i - 1].y + points[i].y) / 2)
            p.curve(to: mid, controlPoint1: points[i - 1], controlPoint2: points[i - 1])
        }
        if let l = points.last { p.line(to: l) }
        p.lineCapStyle = .round
        p.lineJoinStyle = .round
        return p
    }

    private let mint = NSColor.systemGreen
    private let hint = "Circle or scribble around what you mean"
    private let sub = "Esc or right-click to cancel"

    /// The Cancel pill at the top centre.
    private var cancelRect: CGRect {
        CGRect(x: bounds.midX + 150, y: 54, width: 84, height: 34)
    }
    private var hintRect: CGRect {
        CGRect(x: bounds.midX - 240, y: 46, width: 480, height: 50)
    }

    override func draw(_ dirtyRect: NSRect) {
        if quiet {
            // Invisible surface: macOS sends clicks through fully transparent pixels, so keep a 0.4% veil.
            NSColor.black.withAlphaComponent(0.004).setFill()
            bounds.fill()
            if points.count > 1 {
                // laser: soft red glow + bright core, like a presenter's laser pointer
                let pen = penPath
                pen.lineWidth = 16; NSColor.systemRed.withAlphaComponent(0.18).setStroke(); pen.stroke()
                pen.lineWidth = 8; NSColor.systemRed.withAlphaComponent(0.35).setStroke(); pen.stroke()
                pen.lineWidth = 3.5; NSColor.systemRed.setStroke(); pen.stroke()
                pen.lineWidth = 1.4; NSColor.white.withAlphaComponent(0.9).setStroke(); pen.stroke()
            } else {
                let t = "Circle anything while you talk" as NSString
                let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white]
                let sz = t.size(withAttributes: a)
                let pill = CGRect(x: bounds.midX - sz.width / 2 - 16, y: 46, width: sz.width + 32, height: 32)
                NSColor(white: 0.08, alpha: 0.9).setFill()
                NSBezierPath(roundedRect: pill, xRadius: 16, yRadius: 16).fill()
                t.draw(at: CGPoint(x: pill.minX + 16, y: pill.midY - sz.height / 2), withAttributes: a)
            }
            return
        }
        // Light dim so the pen line stands out; the drawn area stays clear.
        let dim = NSBezierPath(rect: bounds)
        if let r = rect, r.width > 2, r.height > 2 {
            dim.append(NSBezierPath(roundedRect: r.insetBy(dx: -8, dy: -8), xRadius: 14, yRadius: 14))
            dim.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(0.3).setFill()
        dim.fill()

        if points.count > 1 {
            let pen = penPath
            pen.lineWidth = 9
            NSColor.black.withAlphaComponent(0.45).setStroke()
            pen.stroke()
            pen.lineWidth = 4
            NSColor.white.setStroke()     // the user's pen is white; Notch's drawings are mint
            pen.stroke()
        }

        // Hint + Cancel at the top centre (hidden while dragging so it never covers the box).
        guard start == nil else { return }
        let pill = NSBezierPath(roundedRect: hintRect, xRadius: 25, yRadius: 25)
        NSColor(white: 0.08, alpha: 0.92).setFill()
        pill.fill()
        let t: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15, weight: .semibold),
                                                .foregroundColor: NSColor.white]
        let s: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11.5),
                                                .foregroundColor: NSColor.white.withAlphaComponent(0.6)]
        hint.draw(at: CGPoint(x: hintRect.minX + 24, y: hintRect.minY + 7), withAttributes: t)
        sub.draw(at: CGPoint(x: hintRect.minX + 24, y: hintRect.minY + 28), withAttributes: s)
        let c = NSBezierPath(roundedRect: cancelRect, xRadius: 17, yRadius: 17)
        NSColor.white.withAlphaComponent(0.16).setFill()
        c.fill()
        let ct: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                                                 .foregroundColor: NSColor.white]
        let label = "Cancel" as NSString
        let ls = label.size(withAttributes: ct)
        label.draw(at: CGPoint(x: cancelRect.midX - ls.width / 2, y: cancelRect.midY - ls.height / 2), withAttributes: ct)
    }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if quiet, ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("CANVAS down \(p) type=\(e.type.rawValue)") }
        if !quiet && cancelRect.contains(p) { onFinish?(nil); return }
        start = p; current = p; points = [p]
        needsDisplay = true
    }

    override func mouseDragged(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        current = p
        if let l = points.last, hypot(l.x - p.x, l.y - p.y) < 2 { return }
        points.append(p)
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        if quiet { if sharedArea() == nil { points = []; needsDisplay = true }; return }   // keep drawing while talking
        // A plain click (or a tiny mark) cancels.
        guard let area = sharedArea() else { onFinish?(nil); return }
        onFinish?(area)
    }

    override func rightMouseDown(with e: NSEvent) {
        // While holding ⌃⌥ to talk, macOS turns clicks into right-clicks: in that mode they draw.
        if quiet { mouseDown(with: e); return }
        onFinish?(nil)
    }
    override func rightMouseDragged(with e: NSEvent) { if quiet { mouseDragged(with: e) } }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        if quiet, ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("CANVAS hitTest \(point) -> \(v == nil ? "nil" : "self")") }
        return v
    }
    override func rightMouseUp(with e: NSEvent) { if quiet { mouseUp(with: e) } }
    override func otherMouseDragged(with e: NSEvent) { if quiet { mouseDragged(with: e) } }
    override func keyDown(with e: NSEvent) { if e.keyCode == 53 { onFinish?(nil) } else { super.keyDown(with: e) } }
    override func cancelOperation(_ sender: Any?) { onFinish?(nil) }
}

@MainActor
final class MarkController {
    private var window: MarkWindow?
    private var monitors: [Any] = []
    private var timeout: DispatchWorkItem?
    private var completion: ((CGRect?, CGRect) -> Void)?
    private var frame: CGRect = .zero
    private(set) var isActive = false
    /// The pen line from the last successful mark (overlay coordinates).
    private(set) var lastPath: [CGPoint] = []
    func setLastPath(_ p: [CGPoint]) { lastPath = p }

    /// Shows the marking layer on the screen under the mouse.
    func begin(_ done: @escaping (_ region: CGRect?, _ displayFrame: CGRect) -> Void) {
        guard !isActive else { return }
        isActive = true
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main!
        frame = screen.notchFrame
        completion = done

        let w = MarkWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.isReleasedWhenClosed = false
        let canvas = MarkCanvas(frame: CGRect(origin: .zero, size: frame.size))
        canvas.onFinish = { [weak self, weak canvas] r in
            MainActor.assumeIsolated {
                self?.lastPath = r == nil ? [] : (canvas?.points ?? [])
                self?.finish(r)
            }
        }
        w.contentView = canvas
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(canvas)

        // Belt and braces: Esc works even if focus went elsewhere.
        if let g = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            if e.keyCode == 53 { MainActor.assumeIsolated { self?.finish(nil) } }
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            if e.keyCode == 53 { MainActor.assumeIsolated { self?.finish(nil) }; return nil }
            return e
        }) { monitors.append(l) }
        let t = DispatchWorkItem { [weak self] in self?.finish(nil) }
        timeout = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: t)
    }

    func cancel() { finish(nil) }

    // MARK: Draw while talking (hold ⌃⌥): no dimming, no focus change.

    private var passive: (panel: PassiveMarkPanel, canvas: MarkCanvas, frame: CGRect)?

    func beginPassive() {
        guard passive == nil, !isActive else { return }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main!
        let p = PassiveMarkPanel(contentRect: screen.notchFrame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .screenSaver
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.ignoresMouseEvents = false          // take the mouse even where it's transparent
        p.acceptsMouseMovedEvents = true
        let c = MarkCanvas(frame: CGRect(origin: .zero, size: screen.notchFrame.size))
        c.quiet = true
        p.contentView = c
        p.orderFrontRegardless()
        passive = (p, c, screen.notchFrame)
    }

    /// Ends drawing-while-talking. Returns the area to share (if something was drawn).
    @discardableResult
    func endPassive() -> (region: CGRect, display: CGRect, path: [CGPoint])? {
        guard let s = passive else { return nil }
        passive = nil
        s.panel.orderOut(nil)
        guard let area = s.canvas.sharedArea() else { return nil }
        return (area, s.frame, s.canvas.points)
    }

    private func finish(_ r: CGRect?) {
        guard isActive else { return }
        isActive = false
        timeout?.cancel()
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        window?.orderOut(nil)
        window = nil
        let done = completion
        completion = nil
        done?(r, frame)
    }
}
