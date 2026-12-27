//
//  Overlay.swift
//  Everything drawn over the user's screen, in one click-through panel:
//  - the buddy cursor: a small cursor that trails the real mouse, shows a
//    waveform while listening and a spinner while thinking, and flies along
//    an arc to point at things with a label (idea from the MIT Clicky app;
//    re-implemented here)
//  - generated UI from the model: highlights, cards, step lists
//  Drawings clear themselves when the user clicks, switches or closes apps,
//  or after 30 seconds.
//

import AppKit
import Combine
import SwiftUI

struct OverlayElement: Identifiable {
    enum Kind: String { case highlight, point, card, steps, arrow, circle, underline, label, diagram, graphic, sticky, highlighter, explainer, margin, answer }
    struct Node: Hashable { let id: String; let label: String; let detail: String; var shape = "box"; var say = "" }
    struct Edge: Hashable { let from: String; let to: String; let label: String }
    var id = UUID()
    let kind: Kind
    var rect: CGRect          // in overlay (top-left origin, points)
    var title: String
    var body: String
    var items: [String]
    var end: CGPoint = .zero  // arrow tip
    var nodes: [Node] = []
    var edges: [Edge] = []
    var vertical = false      // diagram flows top-to-bottom instead of left-to-right
    var html = ""             // graphic: the live HTML/SVG/JS snippet
    var bare = false          // graphic: no glass panel, drawn straight on the screen
    var refining = false      // graphic: a better version is being drawn in the background
    var say = ""              // spoken while this mark is drawn (a person beside you, pointing as they talk)
    var look = ""             // diagram/graphic: paper, board or ink (empty = paper)
    var color = ""            // pen colour by meaning: yellow, green, red, blue, orange
    var spec: [String: Any] = [:]   // explainer: kind + items/sides/center/takeaway
    var pinned = false        // stays on screen (like a sticky board) until the user closes it
    /// Marks only: the picture they were placed on, and where they were placed in it (see LiveMarks).
    var ref: LiveMarks.Reference?
    var home: (rect: CGRect, end: CGPoint) = (.zero, .zero)
}

/// Just the buddy's position (60 updates a second while it follows the pointer), observed only by BuddyOffset.
@MainActor
final class BuddyMotion: ObservableObject {
    @Published var pos = CGPoint(x: -100, y: -100)
}
struct BuddyOffset: ViewModifier {
    @ObservedObject var motion: BuddyMotion
    func body(content: Content) -> some View { content.offset(x: motion.pos.x, y: motion.pos.y) }
}

@MainActor
final class OverlayModel: ObservableObject {
    @Published var elements: [OverlayElement] = []
    /// The user's screen is mostly dark (code, video, dark mode): light cards would glare, so use dark looks.
    var darkScreen = false
    @Published var canvas: CGSize = CGSize(width: 1440, height: 900)
    /// The buddy's position lives in its own small object: a pointer move re-renders only the buddy, not the overlay.
    let motion = BuddyMotion()
    var buddyPos: CGPoint {
        get { motion.pos }
        set { if motion.pos != newValue { motion.pos = newValue } }
    }
    @Published var buddyBubble: String = ""
    @Published var buddyFlying = false
    @Published var buddyScale: CGFloat = 1
    @Published var phase: Agent.Phase = .idle
    @Published var audioLevel: CGFloat = 0
    /// Buddy is on screen only while it is working for the user (or when
    /// "Always show" is on); it fades in and out.
    @Published var buddyVisible = false
    /// The area the user marked (overlay coordinates), outlined until used.
    @Published var marked: CGRect?
    /// The user's own pen line around the marked area (kept on screen until used).
    @Published var markedPath: [CGPoint] = []
    /// The user's own drawing (⌃⌥D), kept on screen until esc / Clear.
    @Published var userStrokes: [PenStroke] = []
    /// Captions of what Notch is saying (word being spoken highlighted).
    @Published var caption: String?
    /// Notch is clicking/typing in this app right now (a soft glow round the screen says so).
    @Published var actingIn: String?
    /// The plan of a longer task, ticked off as Notch works (plan.show / plan.check).
    @Published var plan: [String] = []
    @Published var planDone = 0
    @Published var captionWord = NSRange(location: 0, length: 0)
    /// Which stage of each explainer the voice has reached (explainer id → stage index).
    @Published var explainerBeats: [UUID: Int] = [:]
    /// Diagrams written box by box with the voice: index of the box being spoken.
    @Published var diagramBeats: [UUID: Int] = [:]
    /// The diagram box the user clicked (ring pulses while Notch zooms into it).
    @Published var exploringID: UUID?
    @Published var exploringLabel: String?
    /// Zoom-in morph: the clicked part grows into the new card (shape-morph style), then hands over.
    struct Morph: Equatable { let id = UUID(); let from: CGRect; let to: CGRect }
    @Published var morph: Morph?
    /// Set by the agent: the user clicked a part of a diagram.
    var explore: ((UUID, String) -> Void)?
    /// Laser-pointer trail behind the buddy while it explains (fades out).
    @Published var laser: [CGPoint] = []
}

/// Maps screenshot pixels to points inside one display (top-left origin).
/// For a marked region, `offset` is where the crop starts on the display.
struct ScreenMapping {
    let displayFrame: CGRect      // AppKit coordinates of the whole display
    let pointsPerPixelX: CGFloat
    let pointsPerPixelY: CGFloat
    var offset: CGPoint = .zero
    /// The picture these coordinates belong to, so marks can be found again on the live screen (nil = not from the screen).
    var ref: LiveMarks.Reference? = nil

    init(displayFrame: CGRect, shotWidth: CGFloat, shotHeight: CGFloat) {
        self.displayFrame = displayFrame
        pointsPerPixelX = displayFrame.width / shotWidth
        pointsPerPixelY = displayFrame.height / shotHeight
    }

    init(displayFrame: CGRect, pointsPerPixelX: CGFloat, pointsPerPixelY: CGFloat, offset: CGPoint) {
        self.displayFrame = displayFrame
        self.pointsPerPixelX = pointsPerPixelX
        self.pointsPerPixelY = pointsPerPixelY
        self.offset = offset
    }

    func point(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(x: offset.x + CGFloat(x) * pointsPerPixelX, y: offset.y + CGFloat(y) * pointsPerPixelY)
    }
    func size(_ w: Double, _ h: Double) -> CGSize {
        CGSize(width: CGFloat(w) * pointsPerPixelX, height: CGFloat(h) * pointsPerPixelY)
    }
}

/// NSHostingView that acts on the first click even when its window is not
/// focused (otherwise macOS spends the first click on focusing → "double click").
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // A test copy's invisible overlay never catches the user's clicks.
    override var ignoresMouseEvents: Bool {
        get { super.ignoresMouseEvents }
        set { super.ignoresMouseEvents = AppDelegate.devRun ? true : newValue }
    }
}

@MainActor
final class OverlayController {
    enum BuddyMode { case following, flying, pointing }

    let model = OverlayModel()
    var darkScreen: Bool { get { model.darkScreen } set { model.darkScreen = newValue } }
    private(set) var panel: OverlayPanel?
    private var tick: Timer?
    private var mode: BuddyMode = .following
    private var pointHoldUntil = Date.distantPast
    private var mouseAtPointStart = CGPoint.zero
    private var autoClear: DispatchWorkItem?
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var lingerUntil = Date.distantPast
    private var lastPhase: Agent.Phase = .idle

    init() {
        let p = OverlayPanel(contentRect: NSScreen.main?.notchFrame ?? .zero,
                             styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.contentView = FirstClickHostingView(rootView: OverlayView(model: model))
        panel = p
        if AppDelegate.hidden && ProcessInfo.processInfo.environment["NOTCH_GLOW_BENCH"] == nil { p.alphaValue = 0 }              // test copies draw nothing on the user's screen
        moveToScreen(NSScreen.main?.notchFrame ?? .zero)
        p.orderFrontRegardless()

        // A monitor plugged in, unplugged, switched or turned: old marks point at nothing now.
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // macOS also sends this when nothing moved (the Dock, a colour profile): only a new layout counts.
                let now = NSScreen.screens.map(\.frame)
                guard now != self.layout else { return }
                self.layout = now
                LiveMarks.shared.displaysChanged()
                self.drawing?.cancel(); self.drawingDone = true; self.clearPointing()
                let s = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
                if let s { self.moveToScreen(s.notchFrame) }
                self.onScreensChanged?()
            }
        })
        setTick(fast: false)
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    guard app?.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
                    // Apps open and quit in the background all day: only leaving the app the marks are about clears them.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        guard let self else { return }
                        let front = NSWorkspace.shared.frontmostApplication
                        if front?.processIdentifier == self.marksApp || front?.bundleIdentifier == Bundle.main.bundleIdentifier { return }
                        self.clearPointing()
                    }
                }
            })
        }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.userClicked() }
        }) { monitors.append(m) }
        // Marks follow the page when the user scrolls (they point at content, not at the glass).
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel], handler: { [weak self] e in
            let precise = e.hasPreciseScrollingDeltas
            let dx = e.scrollingDeltaX * (precise ? 1 : 12), dy = e.scrollingDeltaY * (precise ? 1 : 12)
            MainActor.assumeIsolated {
                LiveMarks.shared.noteScroll(dx: dx, dy: dy)
                self?.followScroll(dx: dx, dy: dy)
                self?.recheckMarks(after: 0.18)
                self?.onUserScroll?()
            }
        }) { monitors.append(m) }
        // Page Down, arrows, a shortcut that changes the page: look again.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.keyUp], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.recheckMarks(after: 0.25) }
        }) { monitors.append(m) }
    }

    /// Kinds that point at things on the page and so move with it.
    private static let anchored: Set<OverlayElement.Kind> = [.highlight, .point, .arrow, .circle, .underline, .label, .highlighter, .margin]

    private func followScroll(dx: CGFloat, dy: CGFloat) {
        guard dx != 0 || dy != 0, mode == .pointing || model.elements.contains(where: { Self.anchored.contains($0.kind) }) else { return }
        var els = model.elements
        for i in els.indices where Self.anchored.contains(els[i].kind) {
            els[i].rect.origin.x += dx; els[i].rect.origin.y += dy
            els[i].end.x += dx; els[i].end.y += dy
        }
        // Gone off screen: put it aside, it comes back when its place does.
        let screen = CGRect(origin: .zero, size: model.canvas).insetBy(dx: -40, dy: -40)
        let out: (OverlayElement) -> Bool = { Self.anchored.contains($0.kind) && !screen.intersects($0.rect.insetBy(dx: -2, dy: -2)) && !screen.contains($0.end) }
        away += els.filter { $0.ref != nil && out($0) }
        els.removeAll(where: out)
        withAnimation(nil) { model.elements = els }
        if mode == .pointing { model.buddyPos = model.buddyPos + CGPoint(x: dx, y: dy) }
    }

    // MARK: Marks stay on the thing they point at (LiveMarks)

    /// The user scrolled (the agent refreshes its picture if they are still talking).
    var onUserScroll: (() -> Void)?
    /// Monitors changed: a picture taken before is no good.
    var onScreensChanged: (() -> Void)?
    /// Where the monitors are, to tell a real change from a false alarm.
    private var layout = NSScreen.screens.map(\.frame)
    /// The app that was in front when the marks were asked for.
    private var marksApp: pid_t?
    /// Marks whose place isn't on screen right now.
    private var away: [OverlayElement] = []
    private var recheck: Task<Void, Never>?
    /// The screen at the last look, and which marks were settled on it: unchanged screen, nothing to do.
    private var lastLook: (image: GrayImage, marks: Set<UUID>)?

    /// What the mark is about: an arrow is about its tip, a note about the spot it was put.
    private static func subject(_ e: OverlayElement) -> CGRect {
        switch e.kind {
        case .arrow: return CGRect(x: e.home.end.x - 24, y: e.home.end.y - 12, width: 48, height: 24)
        case .point: return CGRect(x: e.home.rect.minX - 24, y: e.home.rect.minY - 12, width: 48, height: 24)
        case .label, .margin: return CGRect(origin: e.home.rect.origin, size: CGSize(width: max(60, e.home.rect.width), height: max(20, e.home.rect.height)))
        default: return e.home.rect
        }
    }
    private static func moved(_ e: OverlayElement, _ d: CGSize) -> OverlayElement {
        var n = e
        n.rect.origin = CGPoint(x: e.home.rect.minX + d.width, y: e.home.rect.minY + d.height)
        n.end = CGPoint(x: e.home.end.x + d.width, y: e.home.end.y + d.height)
        return n
    }

    /// The mark, moved to where its subject is on the screen now. nil = it isn't on screen (kept aside).
    private func placed(_ e: OverlayElement) async -> OverlayElement? {
        guard let ref = e.ref, Self.anchored.contains(e.kind), let now = await LiveMarks.shared.grab(ref.display) else { return e }
        switch await LiveMarks.shared.locate(Self.subject(e), since: ref, on: now) {
        case .shift(let d):
            if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("LIVEMARK \(e.kind) moved \(Int(d.width)),\(Int(d.height)) \(e.title)") }
            return Self.moved(e, d)
        case .unknown: return e
        case .gone:
            if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("LIVEMARK \(e.kind) not on screen \(e.title)") }
            if !Task.isCancelled { if !away.contains(where: { $0.id == e.id }) { away.append(e) }; recheckMarks(after: 0.4) }
            return nil
        }
    }

    /// Look again once the screen has settled, and twice a second while marks are up (pages load and change by themselves).
    private func recheckMarks(after s: Double) {
        guard !away.isEmpty || model.elements.contains(where: { $0.ref != nil }) else { return }
        recheck?.cancel()
        recheck = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(s * 1e9))
            guard let self, !Task.isCancelled else { return }
            let before = LiveMarks.shared.scrolled
            let shown = self.model.elements.filter { $0.ref != nil }, aside = self.away
            var grabs: [ObjectIdentifier: GrayImage] = [:]
            let ids = Set((shown + aside).map(\.id))
            if let r = shown.first?.ref ?? aside.first?.ref, let g = await LiveMarks.shared.grab(r.display) {
                grabs[ObjectIdentifier(r)] = g
                if let l = self.lastLook, l.marks == ids, l.image.w == g.w, await Task.detached(operation: { g.same(as: l.image) }).value {
                    if !Task.isCancelled { self.recheckMarks(after: 0.4) }
                    return
                }
            }
            var spots: [UUID: CGSize?] = [:]
            for e in shown + aside {
                guard let ref = e.ref else { continue }
                if grabs[ObjectIdentifier(ref)] == nil { grabs[ObjectIdentifier(ref)] = await LiveMarks.shared.grab(ref.display) }
                guard let now = grabs[ObjectIdentifier(ref)], !Task.isCancelled else { return }
                switch await LiveMarks.shared.locate(Self.subject(e), since: ref, on: now) {
                case .shift(let d): spots[e.id] = .some(d)
                case .gone: spots[e.id] = .some(nil)
                case .unknown: break
                }
            }
            guard !Task.isCancelled else { return }
            guard LiveMarks.shared.scrolled == before else { self.recheckMarks(after: 0.18); return }      // moved again meanwhile
            var els = self.model.elements, off = self.away, changed = false
            for e in shown {
                guard let i = els.firstIndex(where: { $0.id == e.id }), let spot = spots[e.id] else { continue }
                if let d = spot {
                    let n = Self.moved(els[i], d)
                    if abs(n.rect.minX - els[i].rect.minX) + abs(n.rect.minY - els[i].rect.minY) > 1.5 { els[i] = n; changed = true }
                } else { off.append(els.remove(at: i)); changed = true }
            }
            for e in aside {
                guard let spot = spots[e.id], let d = spot, let i = off.firstIndex(where: { $0.id == e.id }) else { continue }
                off.remove(at: i); els.append(Self.moved(e, d)); changed = true
            }
            self.away = off
            if let r = shown.first?.ref ?? aside.first?.ref, let g = grabs[ObjectIdentifier(r)] { self.lastLook = (g, ids) }
            if changed { withAnimation(nil) { self.model.elements = els } }
            self.recheckMarks(after: 0.4)
        }
    }
    /// Dev: where each mark is now, and how many are waiting off screen.
    var marksNow: String {
        model.elements.filter { $0.ref != nil }.map { "\($0.title)@\(Int($0.rect.minX)),\(Int($0.rect.minY))" }.joined(separator: " ") + " away=\(away.count)"
    }
    private func forgetAway() { away = []; lastLook = nil; recheck?.cancel(); recheck = nil }

    // MARK: Generated UI

    func show(spec: JSON, mapping: ScreenMapping) -> String {
        let raw = spec["elements"] as? [JSON] ?? []
        var parsed: [OverlayElement] = []
        for e in raw {
            guard let kind = OverlayElement.Kind(rawValue: e["type"] as? String ?? "") else { continue }
            func num(_ k: String) -> Double { (e[k] as? NSNumber)?.doubleValue ?? 0 }
            var el = OverlayElement(
                kind: kind,
                rect: CGRect(origin: mapping.point(num("x"), num("y")), size: mapping.size(num("width"), num("height"))),
                title: e["title"] as? String ?? "",
                body: e["body"] as? String ?? "",
                items: e["items"] as? [String] ?? [])
            el.end = mapping.point(num("x2"), num("y2"))
            if Self.anchored.contains(kind) { el.ref = mapping.ref; el.home = (el.rect, el.end) }
            (el.nodes, el.edges) = Self.diagramParts(e)
            if kind == .diagram, e["_streaming"] as? Bool == true {
                streamingDiagram = el.id; streamPatch = nil      // more boxes are still being written
            }
            el.vertical = (e["direction"] as? String) == "down"
            el.html = e["html"] as? String ?? ""
            if kind == .graphic, e["_pending"] as? Bool == true {
                // Live: the card runs the graphic while it is still being written (falls back to the sketching card).
                if LiveGraphic.enabled {
                    LiveGraphic.shared.begin(); el.html = GraphicTemplate.liveBody
                    LiveGraphic.shared.onProgress = { [weak self] n, is3D in self?.onLiveProgress?(n, is3D) }
                    LiveGraphic.shared.onFailed = { [weak self] in self?.liveFailed() }
                } else { el.html = GraphicTemplate.sketching }
                pendingSuperseded = false
            }
            // zooming into a clicked part: the new diagram takes the old card's place
            if kind == .diagram, let target = replaceTarget, let old = model.elements.first(where: { $0.id == target }) {
                let from = model.exploringLabel.flatMap { l in DiagramHit.frames[target]?.first(where: { $0.label == l })?.rect } ?? old.rect
                model.morph = .init(from: from, to: old.rect)
                OverlayController.onMorph?()
                el.rect = old.rect
                el.pinned = old.pinned
                model.elements.removeAll { $0.id == target }
                replaceTarget = nil
                model.exploringID = nil; model.exploringLabel = nil
            }
            // the real graphic replaces its sketching placeholder (even one still waiting in the draw queue)
            if kind == .graphic, e["_pending"] as? Bool != true, !el.html.isEmpty {
                pendingSuperseded = true
                let bare = e["bare"] as? Bool ?? false, inkLook = (e["look"] as? String) == "ink"
                if !bare, !inkLook, LiveGraphic.shared.canAdopt,
                   let live = model.elements.first(where: { $0.kind == .graphic && $0.html.contains("data-notch-live") }) {
                    // Keep the card that has been drawing live (same id = same web view, no reload); give it the final text.
                    el.id = live.id; el.rect = live.rect; adoptedLive = live.id
                    LiveGraphic.shared.update(GraphicTemplate.guardReservedIDs(el.html), done: true, title: el.title)
                    model.elements.removeAll { $0.kind == .graphic && $0.html.contains("data-notch-pending") && $0.id != live.id }
                } else {
                    model.elements.removeAll { $0.kind == .graphic && $0.html.contains("data-notch-pending") }
                }
            }
            el.say = e["say"] as? String ?? ""
            el.look = e["look"] as? String ?? ""
            // Safety net: a light paper card on a dark screen glares like a torch; switch it to the dark board.
            if kind == .diagram { el.look = "paper" }          // the notebook card reads on any app, dark or light
            if darkScreen, [.graphic, .explainer].contains(kind), el.look.isEmpty || el.look == "paper" {
                el.look = "board"
            }
            el.color = e["color"] as? String ?? ""
            if kind == .explainer { el.spec = e }
            el.bare = e["bare"] as? Bool ?? false
            if el.kind == .graphic && el.look == "ink" { el.bare = true }
            if kind == .graphic && el.html.isEmpty { continue }
            parsed.append(el)
        }
        moveToScreen(mapping.displayFrame)
        if let f = NSWorkspace.shared.frontmostApplication, f.bundleIdentifier != Bundle.main.bundleIdentifier { marksApp = f.processIdentifier }
        if parsed.contains(where: { $0.kind == .highlight || $0.kind == .point }) { Sounds.play(.point) }   // Full only
        // Only one live 3D scene at a time (memory): a new 3D graphic replaces an older one.
        if parsed.contains(where: { $0.kind == .graphic && $0.html.contains("Kit3D") }) {
            model.elements.removeAll { $0.kind == .graphic && $0.html.contains("Kit3D") && !$0.pinned }
        }
        // At most two highlighter strokes per answer: more looks messy, not helpful.
        var hl = 0
        parsed = parsed.filter { e in
            guard e.kind == .highlighter else { return true }
            hl += 1; return hl <= 2
        }
        // Panels get their final frame now, so they can be dragged and closed.
        for i in parsed.indices where parsed[i].kind == .diagram || parsed[i].kind == .graphic || parsed[i].kind == .explainer {
            if parsed[i].id == adoptedLive { continue }        // the live card stays where it is
            parsed[i].rect = panelFrame(parsed[i])
            if let avoid = avoidRect?(), parsed[i].rect.intersects(avoid.insetBy(dx: -10, dy: -10)) {
                var r = parsed[i].rect
                if avoid.maxY + 14 + r.height <= model.canvas.height - 8 { r.origin.y = avoid.maxY + 14 }
                else if avoid.maxX + 14 + r.width <= model.canvas.width - 8 { r.origin.x = avoid.maxX + 14 }
                else { r.origin.x = max(8, avoid.minX - 14 - r.width) }
                parsed[i].rect = r
            }
        }
        for i in parsed.indices where parsed[i].kind == .sticky && parsed[i].items.isEmpty {
            // Notes are lists: split sentences / lines / semicolons into checklist points.
            let raw = parsed[i].body.replacingOccurrences(of: "\n", with: ". ").replacingOccurrences(of: ";", with: ".")
            let parts = raw.components(separatedBy: ". ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " .•-–")) }.filter { !$0.isEmpty }
            if parts.count >= 2 { parsed[i].items = parts; parsed[i].body = "" }
        }
        for i in parsed.indices where parsed[i].kind == .sticky {
            // Size the note to its words: ~25 characters a line at this width, 24 pt a line.
            let w: CGFloat = 260
            let el = parsed[i]
            func lines(_ t: String, indent: Int) -> Int { max(1, Int(ceil(Double(t.count + indent) / 25.0))) }
            var textLines = el.items.isEmpty ? lines(el.body, indent: 0) : el.items.reduce(0) { $0 + lines($1, indent: 3) }
            if el.items.isEmpty && el.body.isEmpty { textLines = 1 }
            let h: CGFloat = min(520, (el.title.isEmpty ? 0 : 34) + CGFloat(textLines) * 24 + CGFloat(el.items.count) * 4 + 44)
            parsed[i].rect = CGRect(x: min(max(8, parsed[i].rect.minX), model.canvas.width - w - 8),
                                    y: min(max(40, parsed[i].rect.minY), model.canvas.height - h - 8), width: w, height: h)
            parsed[i].pinned = true                    // a sticky note stays until closed
            onSticky?(parsed[i])
        }
        plannedRects += parsed.map(\.rect)
        var flyTarget: (CGPoint, String)?
        var flyMark: OverlayElement?                   // the thing the buddy points at, found again just before it flies
        if let i = parsed.firstIndex(where: { $0.kind == .point }) {
            flyTarget = (parsed[i].rect.origin, parsed[i].title); flyMark = parsed[i]
            parsed.remove(at: i)                       // the buddy *is* this pointer
        } else if let h = parsed.first(where: { $0.kind == .highlight }) {
            flyTarget = (CGPoint(x: h.rect.midX, y: h.rect.maxY), h.title); flyMark = h
        }
        if !(spec["keep_existing"] as? Bool ?? false) { model.elements = model.elements.filter(\.pinned); forgetAway() }
        // One card at a time: a new explanation card replaces the previous one (unless the user pinned it) — never a stack.
        let incoming = (spec["elements"] as? [JSON] ?? []).compactMap { $0["type"] as? String ?? ($0["kind"] as? String) }
        if incoming.contains(where: { ["diagram", "explainer", "graphic"].contains($0) }) {
            model.elements.removeAll { [.diagram, .explainer, .graphic].contains($0.kind) && !$0.pinned
                && !$0.html.contains("data-notch-live") && !$0.html.contains("data-notch-pending") && $0.id != replaceTarget }
        }
        // Boxes and cards appear at once; pen marks, diagrams and graphics are drawn by the buddy, one by one.
        // Every mark goes through the buddy, in order, each with its spoken line (like a person explaining).
        // Only marks without a line that don't need drawing (plain boxes/cards) appear at once.
        let penKinds: Set<OverlayElement.Kind> = [.arrow, .circle, .underline, .label, .diagram, .graphic, .highlighter, .sticky, .explainer]
        let drawn = parsed.filter { penKinds.contains($0.kind) || !$0.say.isEmpty }
        let atOnce = parsed.filter { !penKinds.contains($0.kind) && $0.say.isEmpty }
        model.elements.append(contentsOf: atOnce.filter { $0.ref == nil })
        let boxes = atOnce.filter { $0.ref != nil }
        let keep = spec["keep_existing"] as? Bool ?? false
        let previous = drawing
        if !keep { previous?.cancel() }
        drawingKinds = drawn.map(\.kind)
        drawingDone = false
        drawing = Task { [weak self] in
            if keep { await previous?.value }          // streaming: draw after the one in progress
            guard let self else { return }
            defer { self.drawingDone = true; self.recheckMarks(after: 0.3) }
            for el in boxes {
                guard let p = await self.placed(el), !Task.isCancelled else { continue }
                self.model.elements.append(p)
            }
            for el in drawn {
                if Task.isCancelled { return }
                await self.draw(el)
            }
            if let (home, label) = flyTarget, !Task.isCancelled {
                var pt: CGPoint? = home
                if let m = flyMark, m.ref != nil {
                    let p = await self.placed(m)
                    if m.kind == .highlight { self.away.removeAll { $0.id == m.id && self.model.elements.contains { $0.id == m.id } } }
                    pt = p.map { CGPoint(x: home.x + $0.rect.minX - m.home.rect.minX, y: home.y + $0.rect.minY - m.home.rect.minY) }
                }
                if let pt, !Task.isCancelled { await self.flyBuddy(to: pt, label: label, hold: true) }
            }
            else if !drawn.isEmpty { self.pointHoldUntil = Date().addingTimeInterval(2.5) }
        }
        scheduleAutoClear()
        return "Drew \(parsed.count + (flyTarget == nil ? 0 : 1)) element(s) on screen."
    }

    private var drawing: Task<Void, Never>?
    /// Set by the agent: speak a mark's line and return when the words START (nil = sound off).
    var narrate: ((String) async -> Bool)?
    /// Set by the agent so captions know when speech has really ended.
    var speakingProbe: (() -> Bool)?
    func isSpeakingCheck() -> Bool { speakingProbe?() ?? false }
    /// Called for every sticky note drawn, so it can be kept on Home.
    var onSticky: ((OverlayElement) -> Void)?

    /// Put a saved note back on screen (pinned, top right).
    func showSticky(title: String, body: String, items: [String]) {
        if let s = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) { moveToScreen(s.notchFrame) }
        let lines = items.isEmpty ? max(1, Int(ceil(Double(body.count) / 25.0))) : items.reduce(0) { $0 + max(1, Int(ceil(Double($1.count + 3) / 25.0))) }
        let h = min(520, CGFloat(title.isEmpty ? 0 : 34) + CGFloat(lines) * 24 + CGFloat(items.count) * 4 + 44)
        var el = OverlayElement(kind: .sticky, rect: CGRect(x: model.canvas.width - 300, y: 60, width: 260, height: h), title: title, body: body, items: items)
        el.pinned = true
        model.elements.append(el)
    }

    /// The buddy flies to where the mark starts, then traces it while the line appears,
    /// as if it's holding the pen.
    private var pendingSuperseded = false
    /// The app shows live graphic progress in the island ("Building it in 3D, 14 parts").
    var onLiveProgress: ((Int, Bool) -> Void)?
    /// The answer finished without a graphic: remove any placeholder or live card left from a graphic that never completed.
    func dropUnfinishedGraphic() {
        model.elements.removeAll { $0.kind == .graphic && ($0.html.contains("data-notch-pending") || $0.html.contains("data-notch-live")) }
    }
    /// Show the plan of a longer task, top right; items tick off as Notch works.
    func showPlan(_ items: [String]) {
        planClear?.cancel()
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { model.plan = items; model.planDone = 0 }
    }
    func checkPlan(through n: Int) {
        guard !model.plan.isEmpty else { return }
        withAnimation(.easeOut(duration: 0.25)) { model.planDone = max(model.planDone, min(n, model.plan.count)) }
    }
    /// The task ended: tick what's left if it finished, then fade the list out.
    func endPlan(finished: Bool) {
        guard !model.plan.isEmpty else { return }
        if finished { checkPlan(through: model.plan.count) }
        planClear?.cancel()
        let w = DispatchWorkItem { [weak self] in
            withAnimation(.easeInOut(duration: 0.4)) { self?.model.plan = []; self?.model.planDone = 0 }
        }
        planClear = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: w)
    }
    private var planClear: DispatchWorkItem?
    /// Show or hide the "Notch is working" glow (nil = hand back).
    func setActing(_ app: String?) {
        guard model.actingIn != app else { return }
        withAnimation(.easeInOut(duration: app == nil ? 0.5 : 0.35)) { model.actingIn = app }
    }
    /// The live card the finished graphic took over (see LiveGraphic).
    private var adoptedLive: UUID?
    /// A live run broke after the card was adopted: give the card a fresh id so it re-renders in full.
    func liveFailed() {
        guard let id = adoptedLive, let i = model.elements.firstIndex(where: { $0.id == id }) else { return }
        if model.elements[i].html.contains("data-notch-live") { model.elements.remove(at: i); return }   // final not placed yet: it will be
        var e = model.elements[i]; e.id = UUID(); model.elements[i] = e
        adoptedLive = nil
    }
    /// The open Notch panel, in overlay coordinates (cards are placed clear of it).
    var avoidRect: (() -> CGRect?)?
    /// Dev: film the zoom morph as it happens.
    static var onMorph: (() -> Void)?
    /// The diagram a click-to-explore answer should replace.
    var replaceTarget: UUID?

    private func draw(_ planned: OverlayElement) async {
        var el = planned
        if el.kind == .graphic && el.html.contains("data-notch-pending") && pendingSuperseded { return }
        var spoken = false
        if !el.say.isEmpty {
            // Like a person beside you: say the line, and draw while the words are coming out.
            spoken = await narrate?(el.say) ?? false
        }
        // The user may have scrolled since the picture was taken: find the place again before the pen goes down.
        if el.ref != nil {
            guard let p = await placed(el), !Task.isCancelled else { return }
            el = p
        }

        if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("DRAW \(el.kind) nodes=\(el.nodes.count) look=\(el.look) at \(Int(el.rect.minX)),\(Int(el.rect.minY)) \(el.title) | say: \(el.say)") }
        let path: Path?
        switch el.kind {
        case .arrow: path = AnnotationView.arrowPaths(from: el.rect.origin, to: el.end).0
        case .circle: path = AnnotationView.scribbleEllipse(around: el.rect)
        case .underline: path = AnnotationView.wavyLine(under: el.rect)
        default: path = nil
        }
        if let path {
            let pts = (0...32).map { i -> CGPoint in
                i == 0 ? (path.trimmedPath(from: 0, to: 0.001).currentPoint ?? el.rect.origin)
                       : (path.trimmedPath(from: 0, to: CGFloat(i) / 32).currentPoint ?? el.rect.origin)
            }
            await flyBuddy(to: pts[0], label: "", hold: true)
            withAnimation(nil) { model.elements.append(el) }
            for (i, p) in pts.enumerated() where i > 0 {   // same pace and easing as the line's draw-in
                let t = CGFloat(i) / 32
                let e = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
                let k = min(pts.count - 1, Int((e * 32).rounded()))
                model.buddyPos = pts[k]
                _ = p
                try? await Task.sleep(nanoseconds: 17_000_000)
            }
            if el.kind == .arrow { model.buddyPos = el.end }
            try? await Task.sleep(nanoseconds: 120_000_000)
        } else {
            // Notes, diagrams and graphics: the buddy goes to the spot and "places" it.
            let spot: CGPoint
            switch el.kind {
            case .label, .card, .steps, .sticky: spot = el.rect.origin
            case .highlighter, .highlight: spot = CGPoint(x: el.rect.minX, y: el.rect.midY)
            case .point: spot = el.rect.origin
            default:
                let w = el.rect.width >= 120 ? el.rect.width : (el.kind == .diagram ? 620 : 560)
                let h = el.rect.height >= 80 ? el.rect.height : (el.kind == .diagram ? 380 : 360)
                let origin = el.rect.width >= 120 ? el.rect.origin
                    : CGPoint(x: (model.canvas.width - w) / 2, y: (model.canvas.height - h) / 2)
                spot = CGPoint(x: origin.x + w - 18, y: origin.y + h - 18)
            }
            await flyBuddy(to: spot, label: "", hold: true)
            if el.kind == .diagram, el.nodes.contains(where: { !$0.say.isEmpty }) || el.id == streamingDiagram {
                // Like a teacher at a whiteboard: each box is written as its line is spoken.
                model.diagramBeats[el.id] = -1
                var first = el
                if el.id == streamingDiagram || streamPatch != nil, let p = streamPatch { Self.apply(p, to: &first); streamPatch = nil }
                model.elements.append(first)
                try? await Task.sleep(nanoseconds: 500_000_000)        // title first
                // Boxes may still be arriving (drawn while written): narrate each one as it exists, wait briefly for more.
                var k = 0, waited = 0
                while !Task.isCancelled {
                    let nodes = model.elements.first(where: { $0.id == el.id })?.nodes ?? []
                    if k < nodes.count {
                        let n = nodes[k]
                        // boxes without a spoken line are written one a second, in silence (the reply already speaks)
                        let line = n.say.isEmpty ? (n.detail.isEmpty ? n.label : "\(n.label): \(n.detail)") : n.say
                        let spoken = n.say.isEmpty ? false : (await narrate?(line) ?? false)
                        model.diagramBeats[el.id] = k
                        if !spoken { try? await Task.sleep(nanoseconds: UInt64(max(1.0, Double(line.count) * 0.05) * 1e9)) }
                        k += 1; waited = 0
                        continue
                    }
                    guard streamingDiagram == el.id, waited < 300 else { break }     // at most 30 s for the next box
                    try? await Task.sleep(nanoseconds: 100_000_000); waited += 1
                }
                model.diagramBeats[el.id] = model.elements.first(where: { $0.id == el.id })?.nodes.count ?? el.nodes.count
            } else if el.kind == .explainer, let stages = el.spec["stages"] as? [[String: Any]], !stages.isEmpty {
                // Like a YouTube explainer: each stage is written the moment the voice says it.
                model.explainerBeats[el.id] = -1
                model.elements.append(el)
                try? await Task.sleep(nanoseconds: 700_000_000)        // title first
                for (k, st) in stages.enumerated() {
                    if Task.isCancelled { break }
                    let label = st["label"] as? String ?? "", detail = st["detail"] as? String ?? ""
                    let line = (st["say"] as? String) ?? (detail.isEmpty ? label : "\(label): \(detail)")
                    let spoken = await narrate?(line) ?? false
                    model.explainerBeats[el.id] = k
                    if !spoken { try? await Task.sleep(nanoseconds: UInt64(max(1.1, Double(line.count) * 0.055) * 1e9)) }
                }
                model.explainerBeats[el.id] = stages.count     // takeaway
            } else {
                if el.kind == .graphic, let i = model.elements.firstIndex(where: { $0.id == el.id }) {
                    model.elements[i] = el                     // the finished graphic takes over its live card
                } else {
                    model.elements.append(el)
                }
                try? await Task.sleep(nanoseconds: el.kind == .label ? 300_000_000 : 650_000_000)
            }
        }
        if !el.say.isEmpty && !spoken {
            let secs = min(3.0, max(1.2, Double(el.say.count) * 0.055))
            try? await Task.sleep(nanoseconds: UInt64(secs * 1e9))
        }
    }

    func setMarked(_ rect: CGRect?, display: CGRect?, path: [CGPoint] = []) {
        if let display { moveToScreen(display) }
        withAnimation(.easeOut(duration: 0.2)) { model.marked = rect; model.markedPath = rect == nil ? [] : path }
    }

    /// Wait until the current explanation has been drawn and fully spoken (used before scrolling on
    /// in a walkthrough, so a page is finished before the next one comes).
    func waitUntilPlayed() async {
        await drawing?.value
        var n = 0
        while isSpeakingCheck() && n < 900 && !Task.isCancelled { try? await Task.sleep(nanoseconds: 200_000_000); n += 1 }
        if !Task.isCancelled { try? await Task.sleep(nanoseconds: 600_000_000) }
    }

    /// Drawings still being placed / narrated.
    var isPlaying: Bool { drawing != nil && !drawingDone }

    /// Stop the narrated drawing queue now; finish any explainer instantly so nothing is left half-drawn.
    func stopPlayback() {
        drawing?.cancel()
        drawingDone = true
        streamingDiagram = nil; streamPatch = nil
        for (id, _) in model.diagramBeats {
            if let el = model.elements.first(where: { $0.id == id }) { model.diagramBeats[id] = el.nodes.count }
        }
        for (id, _) in model.explainerBeats {
            if let el = model.elements.first(where: { $0.id == id }), let st = el.spec["stages"] as? [[String: Any]] {
                model.explainerBeats[id] = st.count
            }
        }
        withAnimation(.easeOut(duration: 0.2)) { model.caption = nil }
    }

    func clear(keepAnswer: Bool = false) {
        drawing?.cancel()
        forgetAway()
        model.caption = nil
        let sheet = keepAnswer ? model.elements.first { $0.kind == .answer && $0.id == answerID } : nil
        clearDrawings()
        if let sheet, !sheet.pinned { model.elements.append(sheet); keepAnswerUp() } else { answerID = nil }
        plannedRects = []
        if !model.userStrokes.isEmpty { model.userStrokes = [] }
        buddyReturn()
    }

    /// Everything, sticky notes included (demo recordings, between scenes).
    func clearAll() {
        clear()
        withAnimation(.easeOut(duration: 0.25)) { model.elements.removeAll() }
    }

    /// Where a diagram or graphic card sits (same rules the views use).
    func panelFrame(_ el: OverlayElement) -> CGRect {
        let screen = model.canvas
        let wide = el.kind == .diagram || el.kind == .explainer
        let minW: CGFloat = wide ? 260 : 120, minH: CGFloat = wide ? 180 : 80
        let def = wide ? CGSize(width: el.kind == .explainer ? 560 : 620, height: el.kind == .explainer ? 420 : 380) : CGSize(width: 560, height: 360)
        let has = el.rect.width >= minW && el.rect.height >= minH
        var size = has ? el.rect.size : def
        if el.kind == .diagram { size.height = min(size.height, DiagramPanel(el: el, screen: screen).fittedHeight(width: size.width)) }   // hug the drawing
        let origin = has
            ? CGPoint(x: min(max(8, el.rect.minX), screen.width - size.width - 8),
                      y: min(max(36, el.rect.minY), screen.height - size.height - 8))
            : CGPoint(x: (screen.width - size.width) / 2, y: (screen.height - size.height) / 2)
        return CGRect(origin: origin, size: size)
    }

    func showUserStrokes(_ strokes: [PenStroke], display: CGRect) {
        moveToScreen(display)
        model.userStrokes = strokes
    }

    /// Cards take the mouse only while it is over them (drag / ×); everywhere else clicks pass through.
    private func updateCardHover() {
        guard let panel else { return }
        let m = mouseInPanel
        let over = model.elements.contains { Self.movable.contains($0.kind) && $0.rect.insetBy(dx: -6, dy: -6).contains(m) }
        if panel.ignoresMouseEvents == over { panel.ignoresMouseEvents = !over }
    }

    /// Explanations (diagrams, graphics, cards) stay until esc, a new question or 2 minutes.
    /// Pointing marks (highlights, arrows, circles) clear as soon as the user clicks or switches app.
    private static let lasting: Set<OverlayElement.Kind> = [.diagram, .graphic, .card, .steps, .sticky, .explainer, .margin, .answer]
    static let movable: Set<OverlayElement.Kind> = [.diagram, .graphic, .sticky, .explainer, .answer]
    var hasDrawings: Bool { model.elements.contains { !$0.pinned } || !model.userStrokes.isEmpty }

    /// A new question: pointing marks go, explanations stay so the user can ask about them.
    /// The last written answer goes too (it is in the chat), unless pinned.
    func newQuestion() {
        answerID = nil; plannedRects = []
        model.elements.removeAll { $0.kind == .answer && !$0.pinned }
        clearPointing()
    }
    /// The answer sheet being written for this question, and where this answer's drawings will go.
    var answerID: UUID?
    var plannedRects: [CGRect] = []
    var answerOnScreen: Bool { model.elements.contains { $0.kind == .answer } }
    func keepAnswerUp() { scheduleAutoClear() }

    /// What is on screen now, in words, so follow-up questions can refer to it.
    var describeDrawings: String {
        model.elements.filter { $0.kind != .answer }.map { e in
            switch e.kind {
            case .graphic: return "graphic \"\(e.title)\" (its html: \(e.html.prefix(5000)))"
            case .diagram: return "diagram \"\(e.title)\" with nodes \(e.nodes.map(\.label).joined(separator: ", "))"
            default: return "\(e.kind.rawValue) \"\(e.title)\""
            }
        }.joined(separator: "\n")
    }

    var currentGraphic: OverlayElement? { model.elements.first { $0.kind == .graphic } }

    func setRefining(_ on: Bool, tries: Int = 8) {
        guard let i = model.elements.firstIndex(where: { $0.kind == .graphic }) else {
            // The buddy may still be placing the sketch: try again shortly.
            if on, tries > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.setRefining(true, tries: tries - 1) } }
            return
        }
        model.elements[i].refining = on
        if on { scheduleAutoClear() }
    }

    /// Swap the sketch for the detailed version in the same place.
    func upgradeGraphic(html: String, title: String?) {
        guard let i = model.elements.firstIndex(where: { $0.kind == .graphic }), !html.isEmpty else { return }
        if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("UPGRADE graphic \(html.utf8.count) bytes") }
        var e = OverlayElement(kind: .graphic, rect: model.elements[i].rect, title: title ?? model.elements[i].title,
                               body: "", items: [])
        e.html = html
        e.bare = model.elements[i].bare
        withAnimation(.easeInOut(duration: 0.5)) { model.elements[i] = e }
        scheduleAutoClear()
    }

    private func clearDrawings() {
        drawing?.cancel()
        autoClear?.cancel()
        let keep = model.elements.filter(\.pinned)
        if keep.count != model.elements.count { model.elements = keep }
        if mode == .pointing { buddyReturn() }
    }

    /// Clear only the pointing marks; keep explanations on screen.
    private func clearPointing() {
        if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1", !away.isEmpty || !model.elements.isEmpty || !drawingDone { print("MARKS cleared by \(Thread.callStackSymbols.dropFirst().prefix(3).map { $0.split(separator: " ").dropFirst(3).first.map(String.init) ?? "" })") }
        forgetAway()
        let keep = model.elements.filter { Self.lasting.contains($0.kind) || $0.pinned }
        if keep.count != model.elements.count { model.elements = keep }
        if mode == .pointing { buddyReturn() }
        if keep.isEmpty { autoClear?.cancel() }
    }

    private func scheduleAutoClear() {
        autoClear?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.clear() }
        autoClear = w
        let lastingShown = model.elements.contains { Self.lasting.contains($0.kind) }
            || drawingKinds.contains { Self.lasting.contains($0) }
        DispatchQueue.main.asyncAfter(deadline: .now() + (lastingShown ? 120 : 30), execute: w)
    }
    private var drawingKinds: [OverlayElement.Kind] = []

    private func userClicked() {
        guard !model.elements.isEmpty || mode == .pointing else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.mode != .flying, self.drawing == nil || self.drawingDone else { return }
            self.clearPointing()
        }
    }
    private var drawingDone = true

    // MARK: a diagram drawn while Claude is still writing it
    /// The card whose boxes are still arriving (nil = none).
    private var streamingDiagram: UUID?
    /// The latest boxes for that card, kept here until the card is on screen.
    private var streamPatch: JSON?
    var isStreamingDiagram: Bool { streamingDiagram != nil }

    static func diagramParts(_ e: JSON) -> ([OverlayElement.Node], [OverlayElement.Edge]) {
        let nodes: [OverlayElement.Node] = (e["nodes"] as? [JSON] ?? []).compactMap { n in
            guard let id = (n["id"] as? String) ?? (n["label"] as? String) else { return nil }
            return .init(id: id, label: n["label"] as? String ?? id, detail: n["detail"] as? String ?? "",
                         shape: n["shape"] as? String ?? "box", say: n["say"] as? String ?? "")
        }
        let edges: [OverlayElement.Edge] = (e["edges"] as? [JSON] ?? []).compactMap { d in
            guard let f = d["from"] as? String, let t = d["to"] as? String else { return nil }
            return .init(from: f, to: t, label: d["label"] as? String ?? "")
        }
        return (nodes, edges)
    }

    /// More boxes (or the finished diagram) for the card being written. Boxes already spoken keep their place.
    func extendStreamingDiagram(_ e: JSON, final: Bool) {
        guard let id = streamingDiagram else { return }
        if final { streamingDiagram = nil }
        if let i = model.elements.firstIndex(where: { $0.id == id }) {
            Self.apply(e, to: &model.elements[i])
        } else {
            streamPatch = e                                   // the card is still queued: it opens with these
        }
    }

    /// The answer ended without finishing the diagram: draw what there is and stop waiting.
    func endStreamingDiagram() { streamingDiagram = nil }

    private static func apply(_ e: JSON, to el: inout OverlayElement) {
        let (nodes, edges) = diagramParts(e)
        guard nodes.count >= el.nodes.count else { return }   // never take boxes away mid-story
        withAnimation(.smooth(duration: 0.35)) {
            el.nodes = nodes; el.edges = edges
            if let t = e["title"] as? String, !t.isEmpty { el.title = t }
            if let b = e["body"] as? String { el.body = b }
        }
    }

    // MARK: Buddy cursor

    private var mouseInPanel: CGPoint {
        guard let f = panel?.frame else { return .zero }
        let m = NSEvent.mouseLocation
        return CGPoint(x: m.x - f.minX, y: f.maxY - m.y)
    }

    private func moveToScreen(_ frame: CGRect) {
        guard let p = panel, p.frame != frame else { return }
        p.setFrame(frame, display: true)
        model.canvas = frame.size
    }

    /// Energy: 60 fps only while the buddy is on screen or moving; 10 checks a second otherwise.
    private var tickIsFast = false
    private func setTick(fast: Bool) {
        if tick != nil && tickIsFast == fast { return }
        tick?.invalidate()
        tickIsFast = fast
        let t = Timer(timeInterval: fast ? 1.0 / 60.0 : 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        t.tolerance = fast ? 0.002 : 0.03
        RunLoop.main.add(t, forMode: .common)
        tick = t
    }

    private func step() {
        // Visible while listening/thinking/acting/pointing, then lingers 1.5 s.
        let phase = model.phase
        if phase != .idle || mode != .following { lingerUntil = Date().addingTimeInterval(1.5) }
        if lastPhase == .idle && phase != .idle && !model.buddyVisible {
            model.buddyPos = mouseInPanel + CGPoint(x: 16, y: 18)     // appear at the mouse, not fly in
        }
        lastPhase = phase
        let visible = AppSettings.shared.showBuddy || Date() < lingerUntil
        if model.buddyVisible != visible {
            withAnimation(.easeInOut(duration: visible ? 0.2 : 0.45)) { model.buddyVisible = visible }
        }
        updateCardHover()
        // Laser trail: while the buddy is flying, drawing or pointing, leave a short glowing trail that fades.
        if mode != .following {
            if model.laser.last.map({ ($0 - model.buddyPos).length > 1.5 }) ?? true {
                model.laser.append(model.buddyPos)
                if model.laser.count > 26 { model.laser.removeFirst(model.laser.count - 26) }
                // Keep it a short glow behind the tip, never a long line across the screen.
                var len: CGFloat = 0, keepFrom = 0
                for i in stride(from: model.laser.count - 1, to: 0, by: -1) {
                    len += (model.laser[i] - model.laser[i - 1]).length
                    if len > 140 { keepFrom = i; break }
                }
                if keepFrom > 0 { model.laser.removeFirst(keepFrom) }
            } else if !model.laser.isEmpty { model.laser.removeFirst() }
        } else if !model.laser.isEmpty {
            model.laser.removeFirst(min(3, model.laser.count))
        }
        let busy = visible || mode != .following || !model.elements.isEmpty || !model.laser.isEmpty
        setTick(fast: busy)
        if !busy { return }   // hidden: don't chase the mouse (no SwiftUI work at all)
        switch mode {
        case .following:
            // never while something is waiting to be drawn: the marks belong to the monitor the question was about
            if model.elements.isEmpty, drawingDone, away.isEmpty,
               let s = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }),
               s.notchFrame != panel?.frame {
                moveToScreen(s.notchFrame)
            }
            let target = mouseInPanel + CGPoint(x: 16, y: 18)
            let d = target - model.buddyPos
            if d.length < 0.3 { return }
            model.buddyPos = target          // exactly with the pointer, every frame (no chasing lag)
        case .flying:
            break
        case .pointing:
            let moved = (mouseInPanel - mouseAtPointStart).length
            if Date() > pointHoldUntil || moved > 160 { buddyReturn() }
        }
    }

    /// Fly along a gentle arc to `point` (overlay coordinates) and show `label`.
    func flyBuddy(to point: CGPoint, label: String, hold: Bool) async {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            // Reduce Motion: no flight, the buddy just appears at the spot.
            mode = .pointing
            model.buddyPos = point
            model.buddyBubble = label
            mouseAtPointStart = mouseInPanel
            pointHoldUntil = Date().addingTimeInterval(hold ? 8 : 1.2)
            return
        }
        mode = .flying
        model.buddyFlying = true
        model.buddyBubble = ""
        let start = model.buddyPos
        let end = point
        let lift = min(140, max(50, (end - start).length * 0.25))
        let control = CGPoint(x: (start.x + end.x) / 2, y: min(start.y, end.y) - lift)
        let frames = 36
        for i in 1...frames {
            let t = CGFloat(i) / CGFloat(frames)
            let e = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
            model.buddyPos = start * ((1 - e) * (1 - e)) + control * (2 * (1 - e) * e) + end * (e * e)
            model.buddyScale = 1 + 0.25 * sin(.pi * e)
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
        model.buddyScale = 1
        model.buddyBubble = label
        mode = .pointing
        mouseAtPointStart = mouseInPanel
        pointHoldUntil = Date().addingTimeInterval(hold ? 8 : 1.2)
    }

    func buddyReturn() {
        guard mode != .following else { return }
        mode = .following
        model.buddyFlying = false
        withAnimation(.easeOut(duration: 0.2)) { model.buddyBubble = "" }
    }
}

// MARK: - Vector helpers

extension CGPoint {
    static func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
    static func * (a: CGPoint, k: CGFloat) -> CGPoint { CGPoint(x: a.x * k, y: a.y * k) }
    var length: CGFloat { (x * x + y * y).squareRoot() }
}

// MARK: - Views

private let accent = Color(red: 0.56, green: 0.71, blue: 1.0)   // Feynix mint

struct OverlayView: View {
    @ObservedObject var model: OverlayModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if model.marked != nil, model.markedPath.count > 2 {
                MarkedPenLine(points: model.markedPath).transition(.opacity)
            } else if let m = model.marked {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(RoundedRectangle(cornerRadius: 10).fill(accent.opacity(0.06)))
                    .frame(width: m.width, height: m.height)
                    .offset(x: m.minX, y: m.minY)
                    .transition(.opacity)
            }
            ForEach(Array(model.userStrokes.enumerated()), id: \.offset) { _, st in
                UserStrokeView(stroke: st)
            }
            // the thread: a thin blue line from the notch to the first thing Notch is showing you
            if let target = model.elements.first(where: { $0.kind == .highlight || $0.kind == .point }) {
                ShowMeThread(canvas: model.canvas, target: target.kind == .point
                             ? CGRect(x: target.rect.minX - 26, y: target.rect.minY - 22, width: 52, height: 44) : target.rect)
                    .id(target.id)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
            ForEach(model.elements) { el in
                element(el)
            }
            ForEach(model.elements.filter { OverlayController.movable.contains($0.kind) }) { el in
                CardChrome(model: model, id: el.id, rect: el.rect, pinned: el.pinned)
            }
            // clicked part of a picture sketch: a dashed ring while Notch zooms into it
            if let id = model.exploringID, let label = model.exploringLabel,
               model.elements.first(where: { $0.id == id })?.kind != .diagram,
               let r = DiagramHit.frames[id]?.first(where: { $0.label == label })?.rect {
                ExploreRing(rect: r)
            }
            if let m = model.morph {
                ZoomMorph(spec: m) { if model.morph == m { model.morph = nil } }.id(m.id)
            }
            LaserTrail(points: model.laser)
            BuddyView(model: model)
                .modifier(BuddyOffset(motion: model.motion))
                .opacity(model.buddyVisible ? 1 : 0)
                .scaleEffect(model.buddyVisible ? 1 : 0.6, anchor: .topLeading)
            if model.actingIn != nil {
                if ProcessInfo.processInfo.environment["NOTCH_GLOW_BENCH"] == "old" { ActingGlowOld().allowsHitTesting(false) }
                else { ActingGlow().transition(.opacity).allowsHitTesting(false) }
            }
            if !model.plan.isEmpty {
                PlanList(items: model.plan, done: model.planDone)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, 44).padding(.trailing, 20)
                    .transition(.opacity.combined(with: .offset(y: -6)))
                    .allowsHitTesting(false)
            }
            if let c = model.caption, AppSettings.shared.captions {
                CaptionBar(text: c, word: model.captionWord)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 56)
                    .transition(.opacity.combined(with: .offset(y: 8)))
            }
        }
        .frame(width: model.canvas.width, height: model.canvas.height, alignment: .topLeading)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.elements.map(\.id))
    }

    @ViewBuilder
    private func element(_ el: OverlayElement) -> some View {
        let screen = model.canvas
        switch el.kind {
        case .highlight:
            HighlightView(title: el.title, labelBelow: el.rect.minY < 40)
                .frame(width: max(el.rect.width, 24), height: max(el.rect.height, 24))
                .offset(x: el.rect.minX, y: el.rect.minY)
                .transition(.opacity.combined(with: .scale(scale: 1.06)))
            if !el.title.isEmpty {
                ShowMeLabel(title: el.title, detail: el.body.isEmpty ? el.say : el.body)
                    .modifier(LabelBeside(target: el.rect, canvas: screen))
                    .transition(.opacity.combined(with: .offset(y: 4)))
            }
        case .point:
            InkTarget(title: el.title)
                .offset(x: el.rect.minX - 26, y: el.rect.minY - 22)
                .transition(.opacity)
        case .highlighter:
            HighlighterMark(rect: el.rect, tint: PenColor.of(el.color, default: .yellow))
        case .arrow, .circle, .underline, .label:
            AnnotationView(el: el)
        case .diagram:
            DiagramPanel(el: el, screen: screen, beat: model.diagramBeats[el.id],
                         focus: model.exploringID == el.id ? model.exploringLabel : nil)
        case .sticky:
            StickyNote(el: el)
        case .explainer:
            ExplainerView(el: el, narratedBeat: model.explainerBeats[el.id])
        case .margin:
            MarginNote(el: el, screen: screen)
        case .graphic:
            GraphicView(el: el, screen: screen)
        case .answer:
            AnswerSheetView(el: el)
        case .card, .steps:
            let w = el.rect.width > 40 ? el.rect.width : 320
            CardView(el: el)
                .frame(width: w, alignment: .leading)
                .offset(x: min(max(12, el.rect.minX), screen.width - w - 12),
                        y: min(max(12, el.rect.minY), screen.height - 200))
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

/// The little cursor that keeps you company.
struct BuddyView: View {
    @ObservedObject var model: OverlayModel

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            ZStack(alignment: .topLeading) {
                if model.phase == .acting && !model.buddyFlying {
                    BuddyActingRipple().offset(x: -15, y: -15).transition(.opacity)      // a click about to land
                }
                BuddyArrow()
                    .fill(LinearGradient(colors: [Color(white: 1), accent], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(BuddyArrow().stroke(Color.black.opacity(0.6), lineWidth: 1))
                    .frame(width: 15, height: 19)
                    .shadow(color: accent.opacity(0.8), radius: model.buddyFlying ? 9 : 4)
                    .modifier(BuddyBreath(on: model.phase == .thinking && !model.buddyFlying))   // alive, not a wait cursor
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
            }
            .frame(width: 20, height: 22, alignment: .topLeading)
            .scaleEffect(model.buddyScale, anchor: .topLeading)
            if model.phase == .listening {
                BuddyWave(level: model.audioLevel).frame(width: 28, height: 16).padding(.top, 6)
                    .transition(.opacity)
            } else if model.phase == .thinking && model.buddyBubble.isEmpty && !model.buddyFlying {
                BuddyThinkingDots().padding(.top, 8)
                    .transition(.scale(scale: 0.6, anchor: .topLeading).combined(with: .opacity))
            } else if !model.buddyBubble.isEmpty {
                InkTag(text: model.buddyBubble)
                    .padding(.top, 12)
                    .transition(.scale(scale: 0.6, anchor: .topLeading).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: model.buddyBubble)
        .animation(.easeOut(duration: 0.15), value: model.phase)
        .fixedSize()
    }
}

/// Classic arrow-cursor silhouette, tip at the top-left.
struct BuddyArrow: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let w = r.width, h = r.height
        p.move(to: CGPoint(x: 0, y: 0))
        p.addLine(to: CGPoint(x: 0, y: h * 0.86))
        p.addLine(to: CGPoint(x: w * 0.30, y: h * 0.64))
        p.addLine(to: CGPoint(x: w * 0.52, y: h))
        p.addLine(to: CGPoint(x: w * 0.68, y: h * 0.92))
        p.addLine(to: CGPoint(x: w * 0.47, y: h * 0.58))
        p.addLine(to: CGPoint(x: w, y: h * 0.58))
        p.closeSubpath()
        return p
    }
}

// MARK: - Buddy states (our own design): the buddy looks alive and says which state it is in, without covering the arrow.

/// Thinking: three dots beside the arrow ripple like a person about to speak (scale, lift and brightness travel
/// left to right), each with a soft glow in the accent colour. Still when Reduce Motion is on.
struct BuddyThinkingDots: View {
    var color: Color = accent
    private let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduce)) { t in
            let time = t.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4.5) {
                ForEach(0..<3, id: \.self) { i in
                    // a smooth bump that travels across the three dots every 1.15 s
                    let phase = (time / 1.15 - Double(i) * 0.17).truncatingRemainder(dividingBy: 1)
                    let k = reduce ? 0.6 : max(0, sin(phase * .pi * 2 - .pi / 2) * 0.5 + 0.5)
                    let bump = pow(k, 1.6)
                    Circle().fill(color)
                        .frame(width: 5.5, height: 5.5)
                        .scaleEffect(0.62 + 0.38 * bump)
                        .offset(y: -2.4 * bump)
                        .opacity(0.45 + 0.55 * bump)
                        .shadow(color: color.opacity(0.75 * bump), radius: 4 * bump)
                }
            }
            .padding(.horizontal, 7).padding(.vertical, 5)
            .background(NotchCut().fill(Color.black.opacity(0.82)).overlay(NotchCut().stroke(Color.white.opacity(0.12))))
        }
    }
}

/// Acting: a ripple goes out from the arrow's tip, like a click about to land.
struct BuddyActingRipple: View {
    var color: Color = accent
    private let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduce)) { t in
            let time = t.date.timeIntervalSinceReferenceDate
            ZStack {
                ForEach(0..<2, id: \.self) { i in
                    let u = reduce ? 0.4 : (time / 1.3 + Double(i) * 0.5).truncatingRemainder(dividingBy: 1)
                    Circle().stroke(color, lineWidth: 2 * (1 - u) + 0.6)
                        .frame(width: 6 + 22 * u, height: 6 + 22 * u)
                        .opacity((1 - u) * 0.9)
                }
                Circle().fill(color).frame(width: 5, height: 5).shadow(color: color, radius: 3)
            }
            .frame(width: 30, height: 30)
        }
    }
}

/// The arrow's glow breathes slowly while Notch thinks (alive, not a system wait cursor).
struct BuddyBreath: ViewModifier {
    let on: Bool
    var color: Color = accent
    private let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !on || reduce)) { t in
            let b = on ? (reduce ? 0.5 : sin(t.date.timeIntervalSinceReferenceDate / 1.6 * .pi * 2) * 0.5 + 0.5) : 0
            content.shadow(color: color.opacity(on ? 0.35 + 0.45 * b : 0), radius: on ? 5 + 7 * b : 0)
        }
    }
}

/// (old) spinner ring, kept for anything else that uses it
struct SpinnerRing: View {
    var body: some View {
        TimelineView(.animation) { t in
            Circle().trim(from: 0, to: 0.3)
                .stroke(accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(t.date.timeIntervalSinceReferenceDate * 360))
        }
    }
}

struct BuddyWave: View {
    let level: CGFloat
    var body: some View {
        TimelineView(.animation) { t in
            let time = t.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2) {
                ForEach(0..<5, id: \.self) { i in
                    let wobble = (sin(time * 8 + Double(i) * 1.3) + 1) / 2
                    Capsule().fill(accent)
                        .frame(width: 3, height: 3 + 13 * max(0.2, min(1, level * 3)) * (0.4 + 0.6 * wobble))
                }
            }
            .frame(maxHeight: .infinity)
        }
    }
}

/// "This one": a crisp white outline round the control (a dark halo keeps it visible on light apps), breathing gently.
struct HighlightView: View {
    let title: String
    var labelBelow = false
    @State private var pulse = false
    private let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    var body: some View {
        let shape = NotchCut(radius: 12, top: 3)                  // the notch's own cut, round the target
        shape.inset(by: -3)
            .stroke(Color.black.opacity(0.35), lineWidth: 5)
            .overlay(shape.inset(by: -3).stroke(Color.white, lineWidth: 2))
            .shadow(color: NotchStyle.brand.opacity(pulse ? 0.55 : 0.2), radius: pulse ? 12 : 5)
            .onAppear {
                guard !reduce else { return }
                withAnimation(.easeInOut(duration: 1.4).repeatForever()) { pulse = true }
            }
    }
}

/// The glass label beside a highlight: a blue dot, what to do (bold), and why (small).
struct ShowMeLabel: View {
    let title: String
    var detail: String = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 7) {
                Circle().fill(NotchStyle.brand).frame(width: 7, height: 7)
                    .shadow(color: NotchStyle.brand.opacity(0.8), radius: 3)
                Text(title).font(.notch(13.5, .semibold)).foregroundStyle(.white).lineLimit(2)
            }
            if !detail.isEmpty {
                Text(detail).font(.notch(12)).foregroundStyle(.white.opacity(0.7)).lineLimit(2)
                    .padding(.leading, 14)
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 9)
        .frame(maxWidth: 280, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .notchGlass(NotchCut(radius: 16), fallback: Color(white: 0.09).opacity(0.94))
        .notchRim(NotchCut(radius: 16))
        .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
    }
}

/// Puts the label left of the target if there is room (as in the mockup), else right, else below.
struct LabelBeside: ViewModifier {
    let target: CGRect
    let canvas: CGSize
    @State private var size: CGSize = CGSize(width: 240, height: 52)
    func body(content: Content) -> some View {
        content
            .background(GeometryReader { g in Color.clear.onAppear { size = g.size }.onChange(of: g.size) { _, s in size = s } })
            .offset(x: origin.x, y: origin.y)
    }
    private var origin: CGPoint {
        let gap: CGFloat = 14
        let y = min(max(8, target.midY - size.height / 2), canvas.height - size.height - 8)
        if target.minX - gap - size.width >= 8 { return CGPoint(x: target.minX - gap - size.width, y: y) }
        if target.maxX + gap + size.width <= canvas.width - 8 { return CGPoint(x: target.maxX + gap, y: y) }
        let x = min(max(8, target.midX - size.width / 2), canvas.width - size.width - 8)
        return CGPoint(x: x, y: min(target.maxY + gap, canvas.height - size.height - 8))
    }
}

/// A thin blue thread from the bottom of the notch to the target: you see where the answer came from and where
/// to look. It draws itself in, then softens so it never competes with the target.
struct ShowMeThread: View {
    let canvas: CGSize
    let target: CGRect
    @State private var drawn: CGFloat = 0
    @State private var settled = false
    private let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    var body: some View {
        let start = CGPoint(x: canvas.width / 2 + 60, y: 34)
        let end = CGPoint(x: target.midX, y: target.minY - 4)
        let below = end.y > start.y + 20
        let tip = below ? end : CGPoint(x: target.midX, y: target.maxY + 4)
        Path { p in
            p.move(to: start)
            p.addCurve(to: tip,
                       control1: CGPoint(x: start.x + (tip.x - start.x) * 0.55, y: start.y),
                       control2: CGPoint(x: tip.x, y: start.y + (tip.y - start.y) * 0.45))
        }
        .trim(from: 0, to: drawn)
        .stroke(NotchStyle.brand.opacity(settled ? 0.45 : 0.95), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        .shadow(color: NotchStyle.brand.opacity(0.5), radius: 4)
        .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
        .onAppear {
            withAnimation(.easeInOut(duration: reduce ? 0.01 : 0.55)) { drawn = 1 }
            withAnimation(.easeOut(duration: 0.8).delay(2.5)) { settled = true }
        }
    }
}

// MARK: - Notch's own marks: a teacher's pen and paper (not a copy of anyone's gel pills or rings)

/// A small paper tag with ink text; a short mint pen stroke writes itself under the words when it appears.
struct InkTag: View {
    let text: String
    var size: CGFloat = 13
    @State private var written: CGFloat = 0
    private static let paper = Color(red: 0.969, green: 0.949, blue: 0.906)
    private static let ink = Color(red: 0.12, green: 0.12, blue: 0.12)
    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(Self.ink)
            .padding(.horizontal, 11).padding(.top, 5.5).padding(.bottom, 8)
            .overlay(alignment: .bottom) {
                // the pen underline: thin, a little wavy, drawn left to right
                GeometryReader { g in
                    FreehandShape(source: Self.underline(width: g.size.width - 22), progress: written, size: 2.1, thinning: 0.4)
                        .fill(accent)
                        .offset(x: 11, y: g.size.height - 6)
                }
            }
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Self.paper))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Self.ink.opacity(0.14), lineWidth: 0.8))
            .shadow(color: .black.opacity(0.22), radius: 7, y: 3)
            .fixedSize()
            .onAppear { withAnimation(.easeInOut(duration: 0.55).delay(0.12)) { written = 1 } }
    }
    static func underline(width w: CGFloat) -> Path {
        var p = Path()
        for i in 0...24 {
            let f = CGFloat(i) / 24
            let pt = CGPoint(x: w * f, y: 1.2 * sin(f * .pi * 3))
            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
        }
        return p
    }
}

/// "Click here": the pen circles the exact spot once (like a teacher), then the ink glows softly and holds still.
/// A step like "2. Click Code" gets a small numbered nib badge on the loop.
struct InkTarget: View {
    let title: String
    @State private var drawn: CGFloat = 0
    @State private var glow = false
    private let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private var step: String? {
        guard let r = title.range(of: #"^\s*(step\s*)?(\d{1,2})[.):]\s*"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return title[r].filter(\.isNumber)
    }
    private var label: String {
        guard let r = title.range(of: #"^\s*(step\s*)?\d{1,2}[.):]\s*"#, options: [.regularExpression, .caseInsensitive]) else { return title }
        return String(title[r.upperBound...])
    }
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            ZStack(alignment: .topTrailing) {
                FreehandShape(source: AnnotationView.scribbleEllipse(around: CGRect(x: 20, y: 17, width: 12, height: 10)), progress: drawn, size: 3.4)
                    .fill(accent)
                    .shadow(color: accent.opacity(glow ? 0.75 : 0.35), radius: glow ? 7 : 4)
                    .frame(width: 52, height: 44)
                if let n = step {
                    Text(n).font(.notch(10.5, .heavy)).foregroundStyle(Color(red: 0.02, green: 0.16, blue: 0.11))
                        .frame(width: 18, height: 18).background(Circle().fill(accent))
                        .overlay(Circle().stroke(Color.black.opacity(0.25), lineWidth: 0.6))
                        .offset(x: 6, y: -6).opacity(drawn > 0.9 ? 1 : 0)
                }
            }
            if !label.isEmpty { InkTag(text: label) }
        }
        .onAppear {
            withAnimation(.easeInOut(duration: reduce ? 0.01 : 0.6)) { drawn = 1 }
            guard !reduce else { return }
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true).delay(0.7)) { glow = true }
        }
    }
}

/// (old) pulse pointer, kept for anything else that uses it
struct PointerView: View {
    let title: String
    @State private var pulse = false
    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            ZStack {
                Circle().stroke(accent, lineWidth: 3).frame(width: 28, height: 28)
                    .scaleEffect(pulse ? 1.5 : 1).opacity(pulse ? 0 : 1)
                Circle().fill(accent).frame(width: 12, height: 12)
            }
            .frame(width: 28, height: 28)
            if !title.isEmpty {
                Text(title)
                    .font(.notch(13, .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(NotchCut().fill(Color.black.opacity(0.85)))
                    .fixedSize()
            }
        }
        .onAppear { withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) { pulse = true } }
    }
}

struct CardView: View {
    let el: OverlayElement
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !el.title.isEmpty {
                Text(el.title).font(.notch(15, .semibold)).foregroundStyle(.white)
            }
            if !el.body.isEmpty {
                Text(el.body).font(.notch(13)).foregroundStyle(.white.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(el.items.enumerated()), id: \.offset) { i, item in
                HStack(alignment: .top, spacing: 8) {
                    Text(el.kind == .steps ? "\(i + 1)" : "•")
                        .font(.notch(12, .bold))
                        .foregroundStyle(.black)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(accent))
                    Text(item).font(.notch(13)).foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(.ultraThinMaterial)
                .environment(\.colorScheme, .dark)
                .overlay(RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.55)))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.14)))
        )
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
    }
}

/// The user's freehand mark, redrawn as a soft pen line.
struct MarkedPenLine: View {
    let points: [CGPoint]
    var body: some View {
        let p = Path { p in
            p.move(to: points[0])
            for i in 1..<points.count {
                let mid = CGPoint(x: (points[i - 1].x + points[i].x) / 2, y: (points[i - 1].y + points[i].y) / 2)
                p.addQuadCurve(to: mid, control: points[i - 1])
            }
        }
        ZStack {
            p.stroke(Color.black.opacity(0.45), style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
            p.stroke(Color.white, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
        }
        .shadow(color: .black.opacity(0.35), radius: 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

/// The user's own pen stroke, drawn as it was on screen.
struct UserStrokeView: View {
    let stroke: PenStroke
    var body: some View {
        let pts = stroke.points
        let p = Path { p in
            guard let f = pts.first else { return }
            p.move(to: f)
            for i in 1..<max(1, pts.count) {
                let mid = CGPoint(x: (pts[i - 1].x + pts[i].x) / 2, y: (pts[i - 1].y + pts[i].y) / 2)
                p.addQuadCurve(to: mid, control: pts[i - 1])
            }
            if let l = pts.last { p.addLine(to: l) }
        }
        ZStack {
            if stroke.style == .marker {
                p.stroke(Color(nsColor: stroke.color).opacity(0.38), style: StrokeStyle(lineWidth: 20, lineCap: .square, lineJoin: .round))
            } else {
                p.stroke(Color.black.opacity(0.25), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                p.stroke(Color(nsColor: stroke.color), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

/// Always-visible controls on a diagram/graphic card: × to close, drag anywhere to move,
/// and a short tip for the first seconds so people know both.
struct CardChrome: View {
    @ObservedObject var model: OverlayModel
    let id: UUID
    let rect: CGRect
    var pinned = false
    @State private var dragStart: CGPoint?
    @State private var showTip = true
    @State private var hovering = false
    @State private var turning: CGSize?          // 3D: the last drag translation while turning the model
    @State private var lastHover = Date.distantPast
    /// A 3D card: dragging its body turns the model; its top edge moves the card.
    private var is3D: Bool { model.elements.first { $0.id == id }?.html.contains("Kit3D") ?? false }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.white.opacity(0.001)                      // catches the drag; looks like nothing
                .contentShape(Rectangle())
                .simultaneousGesture(SpatialTapGesture().onEnded { v in
                    // click a box in a diagram: Notch zooms into that part and explains it
                    let p = CGPoint(x: rect.minX + v.location.x, y: rect.minY + v.location.y)
                    if let label = DiagramHit.node(in: id, at: p) { model.explore?(id, label) }
                })
                .gesture(DragGesture(minimumDistance: 2)
                    .onChanged { v in
                        if is3D && v.startLocation.y > 52 && dragStart == nil {      // turn the model, not the card
                            let last = turning ?? .zero
                            WebGraphic.js(id, "window.__k3d&&__k3d.orbit(\(v.translation.width - last.width),\(v.translation.height - last.height))")
                            turning = v.translation; showTip = false
                            NSCursor.closedHand.set()
                            return
                        }
                        guard let i = model.elements.firstIndex(where: { $0.id == id }) else { return }
                        if dragStart == nil { dragStart = model.elements[i].rect.origin }
                        let o = dragStart ?? .zero
                        model.elements[i].rect.origin = CGPoint(x: o.x + v.translation.width, y: o.y + v.translation.height)
                        showTip = false
                    }
                    .onEnded { _ in dragStart = nil; turning = nil })
                .simultaneousGesture(TapGesture(count: 2).onEnded { if is3D { WebGraphic.js(id, "window.__k3d&&__k3d.home()") } })
                .onContinuousHover { phase in
                    guard is3D else { return }
                    switch phase {
                    case .active(let p):
                        guard Date().timeIntervalSince(lastHover) > 1.0 / 30 else { return }       // 30 checks a second
                        lastHover = Date()
                        WebGraphic.js(id, "window.__k3d&&__k3d.hover(\(p.x),\(p.y))")
                    case .ended:
                        WebGraphic.js(id, "window.__k3d&&__k3d.hover(-1,-1)")
                    }
                }
                .onHover { h in
                    hovering = h
                    if h { NSCursor.openHand.set() } else { NSCursor.arrow.set() }
                }
            HStack(spacing: 6) {
                Button {
                    if let i = model.elements.firstIndex(where: { $0.id == id }) { model.elements[i].pinned.toggle() }
                } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin")
                        .font(.notch(11, .bold))
                        .foregroundStyle(pinned ? Color(nsColor: .systemRed) : .white)
                        .rotationEffect(.degrees(pinned ? 0 : 30))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.black.opacity(hovering || pinned ? 0.75 : 0.55)))
                }
                .buttonStyle(.plain)
                .help(pinned ? "Unpin" : "Pin: keep it on screen until you close it")
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { model.elements.removeAll { $0.id == id } }
                    NSCursor.arrow.set()
                } label: {
                    Image(systemName: "xmark")
                        .font(.notch(11, .bold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.black.opacity(hovering ? 0.75 : 0.55)))
                }
                .buttonStyle(.plain)
                .help("Close")
            }
            .padding(10)
            .offset(x: rect.height < 220 ? 22 : 0, y: rect.height < 220 ? -22 : 0)   // small notes: just outside the corner
        }
        .overlay(alignment: .bottom) {
            if showTip, model.elements.first(where: { $0.id == id })?.kind != .answer {
                Text(is3D ? "Drag to turn it, top edge moves it, double-click resets" : "Drag to move, pin to keep, × to close")
                    .font(.notch(12, .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(NotchCut().fill(Color.black.opacity(0.72)))
                    .offset(y: 34)
                    .transition(.opacity)
            }
        }
        .frame(width: rect.width, height: rect.height)
        .offset(x: rect.minX, y: rect.minY)
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { withAnimation(.easeOut(duration: 0.3)) { showTip = false } }
        }
    }
}

/// A yellow sticky note, slightly tilted, in Notch's handwriting. Stays until closed.
struct StickyNote: View {
    let el: OverlayElement
    @State private var shown = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !el.title.isEmpty {
                Text(el.title).font(.custom("Virgil", size: 19)).foregroundStyle(Color(white: 0.12))
                    .padding(.bottom, 2)
            }
            if el.items.isEmpty {
                Text(el.body).font(.custom("Virgil", size: 15.5)).foregroundStyle(Color(white: 0.18))
                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            } else {
                // A real checklist: hand-drawn boxes, one thing per line.
                ForEach(Array(el.items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        RoundedRectangle(cornerRadius: 3).stroke(Color(white: 0.2), lineWidth: 1.6)
                            .frame(width: 13, height: 13).offset(y: 1)
                        Text(item).font(.custom("Virgil", size: 15.5)).foregroundStyle(Color(white: 0.16))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.top, 20).padding(.bottom, 12)
        .frame(width: el.rect.width, height: el.rect.height, alignment: .topLeading)
        .background(
            Rectangle().fill(LinearGradient(colors: [Color(red: 1, green: 0.93, blue: 0.55), Color(red: 1, green: 0.88, blue: 0.42)],
                                            startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(0.22), radius: 10, x: 2, y: 6)
        )
        .overlay(alignment: .top) {
            if el.pinned {
                Circle().fill(Color(red: 0.95, green: 0.3, blue: 0.3)).frame(width: 12, height: 12)
                    .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1).offset(y: -4)
            }
        }
        .rotationEffect(.degrees(-1.2))
        .scaleEffect(shown ? 1 : 0.9)
        .opacity(shown ? 1 : 0)
        .offset(x: el.rect.minX, y: el.rect.minY)
        .allowsHitTesting(false)
        .onAppear { withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { shown = true } }
    }
}

/// A highlighter swipe over text: translucent yellow, drawn left to right like a real marker.
struct HighlighterMark: View {
    let rect: CGRect
    var tint: Color = Color(red: 1, green: 0.88, blue: 0.2)
    @State private var on = false
    var body: some View {
        // A clean marker band over the whole line: see-through, rounded chisel ends, a soft bright
        // edge so it reads on dark pages as well as light ones. Drawn left to right.
        let h = rect.height + 6, w = rect.width + 10
        MarkerStroke()
            .fill(tint.opacity(0.30))
            .overlay(MarkerStroke().stroke(tint.opacity(0.55), lineWidth: 1))
            .frame(width: w, height: h)
            .mask(alignment: .leading) { Rectangle().frame(width: on ? w : 0) }
            .offset(x: rect.minX - 5, y: rect.minY - 3)
            .allowsHitTesting(false)
            .onAppear { withAnimation(.easeOut(duration: min(0.7, 0.25 + w / 900))) { on = true } }
    }
}

/// Chisel-tip marker shape: slanted ends and a slightly uneven top/bottom edge.
struct MarkerStroke: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let s: CGFloat = min(6, r.height * 0.35)
        p.move(to: CGPoint(x: r.minX + s, y: r.minY + 1))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.midX, y: r.minY + 2))
        p.addLine(to: CGPoint(x: r.maxX - s, y: r.maxY - 1))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY), control: CGPoint(x: r.midX, y: r.maxY - 2))
        p.closeSubpath()
        return p
    }
}

/// Laser-pointer trail: a short glowing line behind the buddy that fades from tail to tip.
struct LaserTrail: View {
    let points: [CGPoint]
    var body: some View {
        // Vector segments, not a Canvas: a Canvas re-rasterised (and re-sized) every frame while the pointer flies made the
        // graphics system allocate a new buffer each frame (~430 MB spike on 4K, measured with NOTCH_SPIKE_TEST).
        let n = points.count
        ZStack(alignment: .topLeading) {
            if n > 1 {
                ForEach(1..<n, id: \.self) { i in
                    let a = Double(i) / Double(n)
                    let seg = Path { p in p.move(to: points[i - 1]); p.addLine(to: points[i]) }
                    seg.stroke(Color(red: 1, green: 0.25, blue: 0.3).opacity(0.25 * a), style: StrokeStyle(lineWidth: 10 * a, lineCap: .round))
                    seg.stroke(Color(red: 1, green: 0.35, blue: 0.38).opacity(0.9 * a), style: StrokeStyle(lineWidth: 3.2 * a + 0.6, lineCap: .round))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Pen colours with meaning (so colour tells you something, like a good teacher's pens).
enum PenColor {
    static func of(_ name: String, default d: Color) -> Color {
        switch name.lowercased() {
        // brand drawing inks (9 Dec): no yellow or orange on screen; "yellow" (the model's habit for highlights) draws in Sky
        case "yellow", "sky": return Color(red: 0x5A / 255, green: 0xC8 / 255, blue: 0xFA / 255)
        case "green": return Color(red: 0.25, green: 0.78, blue: 0.45)
        case "red": return Color(red: 0.96, green: 0.33, blue: 0.33)
        case "blue": return Color(red: 0.30, green: 0.58, blue: 0.98)
        case "orange", "coral": return Color(red: 1, green: 0x8A / 255, blue: 0x5B / 255)
        case "pink": return Color(red: 1, green: 0.45, blue: 0.70)
        default: return d
        }
    }
    static let yellow = Color(red: 0x5A / 255, green: 0xC8 / 255, blue: 0xFA / 255)   // name kept; it is Sky now
}

/// A soft light round the screen edge while Notch acts: you always know who is driving.
/// Notch's mint, held still.
struct ActingGlow: View {
    // Drawn once and held still: a full-screen blurred layer that turned or breathed cost the window server
    // every frame while Notch acted (the old turning version is ActingGlowOld, kept for NOTCH_GLOW_BENCH).
    var body: some View {
        GeometryReader { g in
            let w = min(22.0, min(g.size.width, g.size.height) * 0.02)
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(AngularGradient(colors: [Color(red: 0.56, green: 0.71, blue: 1.0), Color(red: 0.24, green: 0.48, blue: 1.0),
                                                      Color(red: 0.56, green: 0.71, blue: 1.0).opacity(0.25), Color(red: 0.56, green: 0.71, blue: 1.0)],
                                              center: .center, angle: .degrees(30)), lineWidth: w)
                .blur(radius: w * 0.7)
                .opacity(0.7)
                .drawingGroup()
        }
        .ignoresSafeArea()
    }
}

/// The plan of a longer task: done items get a tick, the current one is bright, the rest wait.
struct PlanList: View {
    let items: [String]
    let done: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, t in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    ZStack {
                        Circle().strokeBorder(.white.opacity(i < done ? 0 : 0.35), lineWidth: 1.2)
                        if i < done {
                            Circle().fill(NotchStyle.brand)
                            Image(systemName: "checkmark").font(.system(size: 8, weight: .heavy)).foregroundStyle(.white)
                        }
                    }
                    .frame(width: 15, height: 15)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                    Text(t)
                        .font(.system(size: 13, weight: i == done ? .semibold : .regular))
                        .foregroundStyle(.white.opacity(i < done ? 0.5 : (i == done ? 1 : 0.7)))
                        .strikethrough(i < done, color: .white.opacity(0.35))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(width: 280, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.82)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.08)))
    }
}

/// YouTube-style captions: the sentence being spoken, the current word lit up.
struct CaptionBar: View {
    let text: String
    let word: NSRange
    var body: some View {
        let ns = text as NSString
        let safe = NSIntersectionRange(word, NSRange(location: 0, length: ns.length))
        let before = ns.substring(to: safe.location)
        let current = ns.substring(with: safe)
        let after = ns.substring(from: safe.location + safe.length)
        (Text(before).foregroundColor(.white)
         + Text(current).foregroundColor(NotchStyle.brandLight)          // brand blue, never yellow
         + Text(after).foregroundColor(.white.opacity(0.88)))
            .font(.notch(22, .bold))
            .multilineTextAlignment(.center)
            .lineSpacing(3)
            .padding(.horizontal, 20).padding(.vertical, 11)
            .frame(maxWidth: 860)
            // no box: a soft dark halo keeps the words readable on white pages, maps and photos
            .shadow(color: .black.opacity(1.0), radius: 1, y: 1)
            .shadow(color: .black.opacity(0.9), radius: 3)
            .shadow(color: .black.opacity(0.55), radius: 10)
            .fixedSize(horizontal: false, vertical: true)
            .allowsHitTesting(false)
    }
}

/// "Read with me": a small paper note beside an equation, joined to it by a thin line,
/// saying what it does in plain words and what its symbols mean.
struct MarginNote: View {
    let el: OverlayElement
    let screen: CGSize
    @State private var on = false
    var body: some View {
        let w: CGFloat = 260
        let rightSpace = screen.width - el.rect.maxX
        let toRight = rightSpace > w + 40
        // sit in the page's free right margin (not over the text), joined by a long thin leader
        let x = toRight ? screen.width - w - 22 : max(10, el.rect.minX - w - 28)
        let y = max(40, el.rect.midY - 30)
        ZStack(alignment: .topLeading) {
            // thin leader from the note to the equation
            Path { p in
                p.move(to: CGPoint(x: toRight ? el.rect.maxX + 4 : el.rect.minX - 4, y: el.rect.midY))
                p.addLine(to: CGPoint(x: toRight ? x : x + w, y: y + 18))
            }
            .trim(from: 0, to: on ? 1 : 0)
            .stroke(Color(red: 0.13, green: 0.70, blue: 0.50), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [3, 4]))
            RoundedRectangle(cornerRadius: 4).stroke(Color(red: 0.13, green: 0.70, blue: 0.50).opacity(0.6), lineWidth: 1.4)
                .frame(width: el.rect.width + 10, height: el.rect.height + 8)
                .offset(x: el.rect.minX - 5, y: el.rect.minY - 4)
                .opacity(on ? 1 : 0)
            VStack(alignment: .leading, spacing: 4) {
                if !el.title.isEmpty {
                    Text(el.title).font(Paper.font(15)).foregroundStyle(Paper.muted)
                }
                Text(el.body).font(Paper.font(16.5)).foregroundStyle(Paper.ink).fixedSize(horizontal: false, vertical: true)
                ForEach(Array(el.items.prefix(3).enumerated()), id: \.offset) { _, it in
                    Text(it).font(Paper.font(14)).foregroundStyle(Color(red: 0.37, green: 0.36, blue: 0.70))
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .frame(width: w, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Paper.paper))
            .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
            .offset(x: x, y: y)
            .opacity(on ? 1 : 0).scaleEffect(on ? 1 : 0.96, anchor: toRight ? .leading : .trailing)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .onAppear { withAnimation(.spring(duration: 0.4, bounce: 0.15)) { on = true } }
    }
}

struct ExploreRing: View {
    let rect: CGRect
    @State private var pulse = false
    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .stroke(Color(red: 1.0, green: 0.62, blue: 0.2), style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [7, 6]))
            .frame(width: rect.width + 16, height: rect.height + 16)
            .position(x: rect.midX, y: rect.midY)
            .opacity(pulse ? 1 : 0.35)
            .animation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true), value: pulse)
            .onAppear { pulse = true }
            .allowsHitTesting(false)
    }
}

/// The clicked part grows into the next card: a paper shape morphs from the part's box to the card's frame
/// (~0.45 s, passing through a readable in-between), holds a beat, then fades as the new card is written.
struct ZoomMorph: View {
    let spec: OverlayModel.Morph
    let done: () -> Void
    @State private var t: CGFloat = 0
    @State private var fade = false
    var body: some View {
        let r = CGRect(x: spec.from.minX + (spec.to.minX - spec.from.minX) * t,
                       y: spec.from.minY + (spec.to.minY - spec.from.minY) * t,
                       width: spec.from.width + (spec.to.width - spec.from.width) * t,
                       height: spec.from.height + (spec.to.height - spec.from.height) * t)
        RoundedRectangle(cornerRadius: 10 + 4 * t, style: .continuous)
            .fill(Paper.paper)
            .overlay(RoundedRectangle(cornerRadius: 10 + 4 * t, style: .continuous)
                .stroke(Color(red: 1.0, green: 0.62, blue: 0.2).opacity(1 - Double(t) * 0.8), lineWidth: 3))
            .shadow(color: .black.opacity(0.18), radius: 24 * t, y: 8 * t)
            .frame(width: r.width, height: r.height)
            .position(x: r.midX, y: r.midY)
            .opacity(fade ? 0 : 1)
            .allowsHitTesting(false)
            .onAppear {
                withAnimation(.timingCurve(0.34, 1.2, 0.64, 1, duration: 0.5)) { t = 1 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) {
                    withAnimation(.easeOut(duration: 0.3)) { fade = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { done() }
                }
            }
    }
}

/// Dev only (NOTCH_GLOW_BENCH=old|new): the previous turning glow, kept to measure the window-server cost against.
struct ActingGlowOld: View {
    @State private var turn = 0.0
    @State private var breathe = false
    var body: some View {
        GeometryReader { g in
            let w = min(26.0, min(g.size.width, g.size.height) * 0.025)
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(AngularGradient(colors: [Color(red: 0.56, green: 0.71, blue: 1.0), Color(red: 0.24, green: 0.48, blue: 1.0),
                                                      Color(red: 0.56, green: 0.71, blue: 1.0).opacity(0.25), Color(red: 0.56, green: 0.71, blue: 1.0)],
                                              center: .center, angle: .degrees(turn)), lineWidth: w)
                .blur(radius: w * 0.7)
                .opacity(breathe ? 0.85 : 0.55)
        }
        .ignoresSafeArea()
        .onAppear {
            withAnimation(.linear(duration: 12).repeatForever(autoreverses: false)) { turn = 360 }
            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) { breathe = true }
        }
    }
}
