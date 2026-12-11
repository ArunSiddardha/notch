//
//  DrawMode.swift
//  Draw on your own screen (⌃⌥D): freehand pen in a few colours, with a small
//  toolbar (colours, Undo, Clear, Ask Notch, Done). The drawing stays on screen
//  after Done (click-through) until esc or Clear.
//  Plain AppKit, like Mark mode, so it never swallows input. Ways out, always:
//  esc, Done, ⌃⌥D again; ⌘Z undoes.
//

import AppKit

struct PenStroke {
    enum Style { case pen, marker, laser }
    var points: [CGPoint]
    var color: NSColor
    var style: Style = .pen
    var born = Date()
}

enum PenColors {
    static let all: [NSColor] = [
        NSColor.systemRed,
        NSColor.systemYellow,
        NSColor.systemGreen,
        NSColor.systemBlue,
        NSColor.white,
    ]
}

final class DrawWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class DrawCanvas: NSView {
    var strokes: [PenStroke] = []
    var current: PenStroke?
    var colorIndex = 0
    var style: PenStroke.Style = .pen
    var onDone: ((_ ask: Bool) -> Void)?
    private var fadeTimer: Timer?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    // MARK: Toolbar layout (top centre)

    private enum Tool { case style(PenStroke.Style), color(Int), undo, clear, ask, done }
    private let barH: CGFloat = 44
    private var bar: CGRect { CGRect(x: bounds.midX - 340, y: 40, width: 680, height: barH) }
    private var tools: [(Tool, CGRect)] {
        var out: [(Tool, CGRect)] = []
        var x = bar.minX + 14
        for (st, w) in [(PenStroke.Style.pen, 52.0), (.marker, 66.0), (.laser, 60.0)] {
            out.append((.style(st), CGRect(x: x, y: bar.midY - 15, width: w, height: 30)))
            x += w + 4
        }
        x += 10
        for i in PenColors.all.indices {
            out.append((.color(i), CGRect(x: x, y: bar.midY - 11, width: 22, height: 22)))
            x += 30
        }
        x += 8
        for (t, w) in [(Tool.undo, 58.0), (.clear, 58.0), (.ask, 96.0), (.done, 70.0)] {
            out.append((t, CGRect(x: x, y: bar.midY - 15, width: w, height: 30)))
            x += w + 6
        }
        return out
    }

    private func path(_ pts: [CGPoint]) -> NSBezierPath {
        let p = NSBezierPath()
        guard let f = pts.first else { return p }
        p.move(to: f)
        if pts.count == 1 { p.line(to: CGPoint(x: f.x + 0.1, y: f.y)) }
        for i in 1..<max(1, pts.count) {
            let mid = CGPoint(x: (pts[i - 1].x + pts[i].x) / 2, y: (pts[i - 1].y + pts[i].y) / 2)
            p.curve(to: mid, controlPoint1: pts[i - 1], controlPoint2: pts[i - 1])
        }
        if let l = pts.last { p.line(to: l) }
        p.lineCapStyle = .round
        p.lineJoinStyle = .round
        return p
    }

    override func draw(_ dirtyRect: NSRect) {
        // Barely-there tint so it's clear you're in drawing mode, without hiding the screen.
        NSColor.black.withAlphaComponent(0.06).setFill()
        bounds.fill()
        for s in strokes + (current.map { [$0] } ?? []) {
            let p = path(s.points)
            switch s.style {
            case .pen:
                p.lineWidth = 6; NSColor.black.withAlphaComponent(0.25).setStroke(); p.stroke()
                p.lineWidth = 4; s.color.setStroke(); p.stroke()
            case .marker:
                p.lineCapStyle = .square
                p.lineWidth = 20; s.color.withAlphaComponent(0.38).setStroke(); p.stroke()
            case .laser:
                let age = Date().timeIntervalSince(s.born)
                let a = s.points.count > 0 && current?.born == s.born ? 1.0 : max(0, 1 - (age - 0.6) / 0.6)
                p.lineWidth = 12; NSColor.systemRed.withAlphaComponent(0.25 * a).setStroke(); p.stroke()
                p.lineWidth = 4; NSColor.systemRed.withAlphaComponent(a).setStroke(); p.stroke()
            }
        }
        // Toolbar
        NSColor(white: 0.08, alpha: 0.94).setFill()
        NSBezierPath(roundedRect: bar, xRadius: barH / 2, yRadius: barH / 2).fill()
        let label: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                                                    .foregroundColor: NSColor.white]
        for (t, r) in tools {
            switch t {
            case .style(let st):
                let on = st == style
                (on ? NSColor.white : NSColor.white.withAlphaComponent(0.14)).setFill()
                NSBezierPath(roundedRect: r, xRadius: 15, yRadius: 15).fill()
                var a = label
                a[.foregroundColor] = on ? NSColor.black : NSColor.white
                let text = (st == .pen ? "Pen" : st == .marker ? "Marker" : "Laser") as NSString
                let sz = text.size(withAttributes: a)
                text.draw(at: CGPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2), withAttributes: a)
            case .color(let i):
                PenColors.all[i].setFill()
                NSBezierPath(ovalIn: r).fill()
                if i == colorIndex {
                    let ring = NSBezierPath(ovalIn: r.insetBy(dx: -3, dy: -3))
                    ring.lineWidth = 2
                    NSColor.white.setStroke()
                    ring.stroke()
                }
            default:
                let primary: Bool = { if case .done = t { return true }; return false }()
                (primary ? NSColor.white : NSColor.white.withAlphaComponent(0.14)).setFill()
                NSBezierPath(roundedRect: r, xRadius: 15, yRadius: 15).fill()
                let text: String = {
                    switch t { case .undo: return "Undo"; case .clear: return "Clear"; case .ask: return "Ask Notch"; default: return "Done" }
                }()
                var a = label
                a[.foregroundColor] = primary ? NSColor.black : NSColor.white
                let sz = (text as NSString).size(withAttributes: a)
                (text as NSString).draw(at: CGPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2), withAttributes: a)
            }
        }
        let hint = "esc when finished · ⌘Z undo" as NSString
        let ha: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: NSColor.white.withAlphaComponent(0.85)]
        let hs = hint.size(withAttributes: ha)
        let hr = CGRect(x: bounds.midX - hs.width / 2 - 10, y: bar.maxY + 8, width: hs.width + 20, height: 22)
        NSColor(white: 0.08, alpha: 0.7).setFill()
        NSBezierPath(roundedRect: hr, xRadius: 11, yRadius: 11).fill()
        hint.draw(at: CGPoint(x: hr.minX + 10, y: hr.midY - hs.height / 2), withAttributes: ha)
    }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if bar.contains(p) {
            for (t, r) in tools where r.insetBy(dx: -4, dy: -4).contains(p) {
                switch t {
                case .style(let st):
                    style = st
                    if st == .marker && colorIndex == 2 { colorIndex = 1 }    // markers look best yellow
                case .color(let i): colorIndex = i
                case .undo: if !strokes.isEmpty { strokes.removeLast() }
                case .clear: strokes = []
                case .ask: onDone?(true); return
                case .done: onDone?(false); return
                }
            }
            needsDisplay = true
            return
        }
        current = PenStroke(points: [p], color: PenColors.all[colorIndex], style: style)
        needsDisplay = true
    }

    override func mouseDragged(with e: NSEvent) {
        guard current != nil else { return }
        let p = convert(e.locationInWindow, from: nil)
        if let l = current?.points.last, hypot(l.x - p.x, l.y - p.y) < 1.5 { return }
        current?.points.append(p)
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        if var c = current {
            c.born = Date()
            strokes.append(c)
            if c.style == .laser { startFading() }
        }
        current = nil
        needsDisplay = true
    }

    /// Laser strokes glow for a moment, then fade away on their own.
    private func startFading() {
        guard fadeTimer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] tm in
            guard let self else { tm.invalidate(); return }
            let before = self.strokes.count
            self.strokes.removeAll { $0.style == .laser && Date().timeIntervalSince($0.born) > 1.2 }
            self.needsDisplay = true
            if !self.strokes.contains(where: { $0.style == .laser }) { tm.invalidate(); self.fadeTimer = nil }
            _ = before
        }
        RunLoop.main.add(t, forMode: .common)
        fadeTimer = t
    }

    override func keyDown(with e: NSEvent) {
        if e.keyCode == 53 { onDone?(false); return }                                   // esc = finished
        if e.keyCode == 6, e.modifierFlags.contains(.command) {                          // ⌘Z
            if !strokes.isEmpty { strokes.removeLast(); needsDisplay = true }
            return
        }
        super.keyDown(with: e)
    }
    override func cancelOperation(_ sender: Any?) { onDone?(false) }

    /// Bounding box of everything drawn, with a margin.
    var drawnArea: CGRect? {
        let pts = strokes.flatMap(\.points)
        guard pts.count > 1 else { return nil }
        let xs = pts.map(\.x), ys = pts.map(\.y)
        let r = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        var a = r.insetBy(dx: -16, dy: -16)
        if a.width < 140 { a = a.insetBy(dx: -(140 - a.width) / 2, dy: 0) }
        if a.height < 100 { a = a.insetBy(dx: 0, dy: -(100 - a.height) / 2) }
        return a.intersection(bounds)
    }
}

@MainActor
final class DrawController {
    private var window: DrawWindow?
    private var canvas: DrawCanvas?
    private var monitors: [Any] = []
    private var frame: CGRect = .zero
    private var completion: (([PenStroke], CGRect?, CGRect, Bool) -> Void)?
    private(set) var isActive = false

    /// Starts drawing on the screen under the mouse. `done(strokes, area, displayFrame, ask)`.
    func begin(keeping existing: [PenStroke] = [], _ done: @escaping ([PenStroke], CGRect?, CGRect, Bool) -> Void) {
        guard !isActive else { return }
        isActive = true
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main!
        frame = screen.notchFrame
        completion = done
        let w = DrawWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.isReleasedWhenClosed = false
        let c = DrawCanvas(frame: CGRect(origin: .zero, size: frame.size))
        c.strokes = existing
        c.onDone = { [weak self] ask in MainActor.assumeIsolated { self?.finish(ask: ask) } }
        w.contentView = c
        window = w
        canvas = c
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(c)
        // Belt and braces: esc always ends it, even if focus went elsewhere.
        if let g = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            if e.keyCode == 53 { MainActor.assumeIsolated { self?.finish(ask: false) } }
        }) { monitors.append(g) }
    }

    func toggleOff() { finish(ask: false) }

    private func finish(ask: Bool) {
        guard isActive else { return }
        isActive = false
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        let strokes = (canvas?.strokes ?? []).filter { $0.style != .laser }
        let area = canvas?.drawnArea
        window?.orderOut(nil)
        window = nil
        canvas = nil
        let done = completion
        completion = nil
        done?(strokes, area, frame, ask)
    }
}
