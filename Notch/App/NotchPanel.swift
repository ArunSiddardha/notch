//
//  NotchPanel.swift
//  Dynamic-Island-style notch. One black shape that springs between states:
//  idle pill → listening / thinking (wider pill) → peek (reply preview) →
//  expanded panel. The window never resizes (that is what looks janky);
//  only the SwiftUI shape animates, and clicks pass through everywhere
//  outside the shape.
//

import AppKit
import AVFoundation
import Combine
import SwiftUI

final class NotchWindow: NSPanel {
    // A test copy (devRun) is invisible: it must never take the user's clicks or typing from the real Notch below it.
    override var canBecomeKey: Bool { !AppDelegate.devRun }
    override var canBecomeMain: Bool { false }
    override var ignoresMouseEvents: Bool {
        get { super.ignoresMouseEvents }
        set { super.ignoresMouseEvents = AppDelegate.devRun ? true : newValue }
    }
}

enum NotchTab: String { case home, chat }

enum IslandMode: Equatable { case idle, live, listening, thinking, peek, expanded, ask, event, glance }

@MainActor
final class NotchUIState: ObservableObject {
    @Published var expanded = false
    @Published var showSettings = false
    @Published var showHistory = false
    @Published var showOnboarding = false
    @Published var draft = ""
    @Published var hovering = false
    /// Resting the pointer on the notch opens a small glance (time, next meeting, what's live); a click opens the panel.
    @Published var glance = false
    @Published var peekText: String?
    @Published var tab: NotchTab = .chat   // open as the slim bar; Home is one tap away
    @Published var dropTargeted = false
    /// N44: the open notch in its large size (the header's ⤢ button), remembered between launches (not by test copies)
    @Published var large = UserDefaults.standard.bool(forKey: "notchLarge") {
        didSet { if !AppDelegate.devRun { UserDefaults.standard.set(large, forKey: "notchLarge") } }
    }
    @Published var editingHome = false
    @Published var audioLevel: CGFloat = 0
    /// Measured height of the chat messages, so the panel can hug its content.
    @Published var chatContentHeight: CGFloat = 0
    @Published var homeContentHeight: CGFloat = 0
    /// Extra height while the user types a long message (the bar grows, like Spotlight).
    @Published var composerExtra: CGFloat = 0
    /// Demo recordings: the choice chip being "tapped" right now (drawn pressed for a moment).
    @Published var pressedChip: String?
}

enum NotchMetrics {
    /// The real camera housing (width between the two menu-bar areas, height of the safe-area inset), so the
    /// closed island sits exactly on it and disappears into the hardware. Screens without a notch: our default.
    @MainActor static var hardware: CGSize {
        if ProcessInfo.processInfo.environment["NOTCH_FAKE_NOTCH"] != nil { return CGSize(width: 185, height: 32) }
        guard let s = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }),
              let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea else { return CGSize(width: 220, height: 32) }
        let w = s.frame.width - l.width - r.width
        return w > 120 && w < 320 ? CGSize(width: w.rounded(), height: s.safeAreaInsets.top) : CGSize(width: 220, height: 32)
    }
    /// Height of the camera housing on a notched screen (0 elsewhere): grown-out content starts below it.
    @MainActor static var cameraInset: CGFloat {
        if ProcessInfo.processInfo.environment["NOTCH_FAKE_NOTCH"] != nil { return 32 }
        return NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 })?.safeAreaInsets.top ?? 0
    }
}

@MainActor
final class NotchController {
    let ui = NotchUIState()
    private let agent: Agent
    private(set) var window: NotchWindow!
    private var bag = Set<AnyCancellable>()
    private var outsideClickMonitor: Any?
    private var mouseMonitors: [Any] = []
    private var peekHide: DispatchWorkItem?
    /// N42: the panel was opened by resting the pointer (or dragging a file) on the notch, not by a click
    private var openedByHover = false
    /// the user clicked or typed in a hover-opened panel: it then stays open until a click outside
    private var engaged = false
    private var hoverCloseTimer: DispatchWorkItem?
    /// dev only: a pretend pointer for NOTCH_HOVER_TEST (the user's real mouse is never moved)
    static var testMouse: NSPoint?
    func runHoverTest() {
        setvbuf(stdout, nil, _IONBF, 0)
        var fails = 0
        func check(_ name: String, _ ok: Bool) { print("HOVERTEST \(ok ? "PASS" : "FAIL")  \(name)"); if !ok { fails += 1 } }
        let f = window.frame
        let onNotch = NSPoint(x: f.midX, y: f.maxY - 10), away = NSPoint(x: f.midX, y: f.maxY - 900)
        func at(_ p: NSPoint) { Self.testMouse = p; updateHover() }
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            AppSettings.hoverOpensTest = .full
            // a fast pass across the notch does not open it
            at(NSPoint(x: f.midX - 300, y: f.maxY - 10)); await wait(0.01); at(onNotch); await wait(0.02); at(away); await wait(0.5)
            check("a fast pass does not open", !ui.expanded)
            // resting opens the FULL panel, without taking the keyboard
            at(onNotch); await wait(0.1); at(onNotch); await wait(0.5)
            check("resting 0.3 s opens the full panel", ui.expanded && openedByHover)
            check("hover-open leaves the keyboard alone", !window.isKeyWindow)
            // moving away closes it after the 0.5 s grace, not before
            at(away); await wait(0.2)
            check("still open 0.2 s after leaving", ui.expanded)
            at(onNotch); await wait(0.6)
            check("coming back cancels the close", ui.expanded)
            at(away); await wait(0.8)
            check("closes 0.5 s after leaving", !ui.expanded)
            // clicked or typed in: stays open after leaving
            await wait(0.5); at(onNotch); await wait(0.1); at(onNotch); await wait(0.5)
            engaged = true                                            // what a click / key in the panel sets
            at(away); await wait(0.9)
            check("used (clicked/typed): stays open after leaving", ui.expanded)
            collapse(); await wait(0.5)
            // a click-open is never closed by moving away
            at(away); expand(); await wait(0.2); at(onNotch); await wait(0.2); at(away); await wait(0.9)
            check("click-open is not closed by leaving", ui.expanded)
            collapse(); await wait(0.6)
            // dragging a file onto the notch opens it
            ui.dropTargeted = true; await wait(0.3)
            check("dragging a file onto the notch opens it", ui.expanded)
            ui.dropTargeted = false; collapse(); await wait(0.6)
            // Glance setting: resting opens the glance, not the panel
            AppSettings.hoverOpensTest = .glance
            at(away); await wait(0.5); at(onNotch); await wait(0.1); at(onNotch); await wait(0.5)
            check("setting Glance: resting opens the glance", ui.glance && !ui.expanded)
            at(away); await wait(0.5)
            // Nothing: resting does nothing
            AppSettings.hoverOpensTest = .off
            at(onNotch); await wait(0.1); at(onNotch); await wait(0.6)
            check("setting Nothing: resting does nothing", !ui.glance && !ui.expanded)
            at(away)
            AppSettings.hoverOpensTest = nil
            print("HOVERTEST \(fails == 0 ? "ALL PASS" : "\(fails) FAILED")")
            NSApp.terminate(nil)
        }
    }
    private var appBeforeExpand: NSRunningApplication?
    var onMark: (() -> Void)?
    var onMicToggle: (() -> Void)?
    var onLiveToggle: (() -> Void)?
    let onboarding = OnboardingModel()

    /// First run: open the notch on the setup steps.
    func startOnboarding() {
        onboarding.step = 0
        ui.showSettings = false; ui.showHistory = false
        ui.showOnboarding = true
        expand()
    }
    func finishOnboarding() {
        OnboardingModel.done = true
        ui.showOnboarding = false
        collapse(force: true)          // setup over: the notch closes, nothing left open
    }

    /// Dev snapshots: the user may be clicking elsewhere while a test renders.
    var ignoreOutsideClicks = false

    /// The notch window: big enough for the open panel. Large mode (N44) needs most of the screen's height.
    static var largeMode = UserDefaults.standard.bool(forKey: "notchLarge")
    static var canvas: CGSize {
        guard largeMode else { return CGSize(width: 800, height: 600) }
        let s = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main ?? NSScreen.screens[0]
        return CGSize(width: 960, height: max(600, min(1000, (s.notchFrame.height * 0.86).rounded())))
    }
    /// Switch between the normal and the large open notch.
    func setLarge(_ on: Bool) {
        Self.largeMode = on
        place()
        withAnimation(NotchView.openSpring) { ui.large = on }
    }
    static let collapsedSize = CGSize(width: 660, height: 540)   // snapshot size
    static let expandedSize = CGSize(width: 660, height: 540)

    init(agent: Agent) {
        self.agent = agent
        let w = NotchWindow(contentRect: .zero,
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.level = .popUpMenu
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.isMovable = false
        w.ignoresMouseEvents = true
        w.acceptsMouseMovedEvents = true      // keep tracking the pointer while it is over the island itself
        w.contentView = FirstClickHostingView(rootView: NotchView(ui: ui, agent: agent, controller: self))
        window = w

        ui.$expanded.removeDuplicates().sink { [weak self] e in
            DispatchQueue.main.async { self?.didChangeExpanded(e) }
        }.store(in: &bag)
        // Permission questions come as a small pill out of the notch (like Face ID / Apple Pay),
        // never the big panel: the screen stays visible and ⏎ / esc answer it.
        agent.$approval.combineLatest(agent.$consent, agent.$accessAsk.map { $0 != nil })
            .map { $0 != nil || $1 != nil || $2 }
            .removeDuplicates()
            .sink { [weak self] asking in DispatchQueue.main.async { self?.askChanged(asking) } }
            .store(in: &bag)
        // Choices on the peek card: keep it up long enough to pick one.
        agent.$nextSteps.sink { [weak self] steps in
            DispatchQueue.main.async {
                guard let self, !steps.isEmpty else { return }
                // Notch asked something: show the question with its choices
                if self.ui.peekText == nil, let q = self.agent.lines.last(where: { $0.role == .assistant && !$0.rich })?.text,
                   q.hasSuffix("?"), !self.agent.overlay.answerOnScreen { self.peek(q) }
                guard self.ui.peekText != nil else { return }
                self.schedulePeekHide(after: 30)
            }
        }.store(in: &bag)
        // A reply that arrives while collapsed peeks out for a few seconds.
        agent.$lines.sink { [weak self] lines in
            guard let self, let last = lines.last, last.role == .assistant || last.role == .error else { return }
            DispatchQueue.main.async {
                // Words belong on the screen (the answer sheet, or captions while Notch talks), not in the notch.
                if last.role == .assistant, self.agent.wordsOnScreen { self.ui.peekText = nil; return }
                self.peek(last.text)
            }
        }.store(in: &bag)

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }
        installMouseTracking()
        place()
        window.orderFrontRegardless()
        // Re-check "full screen?" when the user switches apps or spaces.
        let wsc = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            wsc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshFullScreen()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self?.refreshFullScreen() }   // after the space animation
                }
            }
        }
        // Show again the moment Notch has something to do.
        agent.$phase.combineLatest(ui.$expanded, ui.$peekText)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.updateVisibility() } }
            .store(in: &bag)
        IslandEvents.shared.$current.map { $0?.id }.removeDuplicates()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.updateVisibility() } }
            .store(in: &bag)
        refreshFullScreen()
    }

    private var screen: NSScreen {
        NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main ?? NSScreen.screens[0]
    }

    private func place() {
        let s = screen.notchFrame
        let c = Self.canvas
        window.setFrame(CGRect(x: s.midX - c.width / 2, y: s.maxY - c.height, width: c.width, height: c.height),
                        display: true)
    }

    // MARK: Modes and sizes

    var mode: IslandMode {
        if agent.approval != nil || agent.consent != nil || agent.accessAsk != nil { return .ask }
        if ui.expanded { return .expanded }
        switch agent.phase {
        case .listening: return .listening
        case .thinking, .acting: return .thinking
        case .idle:
            if IslandEvents.shared.current != nil { return .event }      // a notification / live event grows out of the notch
            if ui.glance && ui.peekText == nil { return .glance }
            if ui.peekText != nil { return .peek }
            if agent.readingMode || agent.speaking { return .thinking }   // "Reading with you" / "Explaining", Stop
            return ModuleCenter.shared.live != nil ? .live : .idle
        }
    }

    /// Width of each side of the closed notch that shows a live glyph (left) and indicator (right).
    static let wing: CGFloat = 40
    /// The notification banner: one line of body 66 pt (+4 for two lines); a summary grows 18 pt per extra line, up to 4.
    static let bannerGap: CGFloat = 8
    static var bannerHeight: CGFloat {
        let body = IslandEvents.shared.current?.body ?? ""
        let lines = body.isEmpty ? 0 : min(4, body.split(separator: "\n").count)
        return lines == 0 ? 66 : 80 + CGFloat(max(0, lines - 1)) * 18
    }

    static func size(for mode: IslandMode, hovering: Bool) -> CGSize {
        switch mode {
        case .idle:
            // closed = exactly the hardware notch, hover or not: the resting notch never draws outside the real one
            return NotchMetrics.hardware
        case .live:
            // at rest a running activity stays inside the hardware notch; its glyphs slide out either side only on hover
            let hw = NotchMetrics.hardware
            return hovering ? CGSize(width: hw.width + 2 * Self.wing, height: hw.height) : hw
        // on a notched screen the text row sits below the camera, so the notch never hides what you said
        case .listening: return CGSize(width: 420, height: 42 + NotchMetrics.cameraInset)
        case .thinking: return CGSize(width: 440, height: 42 + NotchMetrics.cameraInset)
        case .peek: return CGSize(width: 480, height: 104)
        case .expanded: return largeMode ? CGSize(width: 900, height: canvas.height - 20) : CGSize(width: 640, height: 480)
        case .ask: return CGSize(width: 460, height: 132)
        case .event:
            // Apple-style: the closed notch stays as it is and the notification hangs below it as its own glass banner
            return CGSize(width: 460, height: NotchMetrics.hardware.height + Self.bannerGap + Self.bannerHeight)
        case .glance: return CGSize(width: GlanceView.width, height: GlanceView.height(live: GlanceView.hasLiveRow) + max(0, NotchMetrics.cameraInset - 12))
        }
    }

    /// Size including the open panel, which only grows as big as its content:
    /// a slim bar for a quick question, taller as the chat grows, full size only for
    /// Home, Settings and approvals (things the user opened on purpose).
    func size(for mode: IslandMode, hovering: Bool) -> CGSize {
        if mode == .peek {
            // hug the text: one line, two lines or three (no empty band under a short answer)
            let n = (ui.peekText ?? "").count
            let hasChips = agent.phase == .idle && !agent.nextSteps.isEmpty                     // choice chips under the answer
            let map = peekMap != nil                                                        // the trip's map, growing as you plan
            let text: CGFloat = map ? (n <= 90 ? 74 : n <= 150 ? 98 : 124) : (n <= 52 ? 56 : n <= 110 ? 74 : n <= 150 ? 94 : 110)
            return CGSize(width: hasChips || map ? 600 : 480, height: max(text, map ? 112 : 0) + (hasChips ? 36 : 0))
        }
        guard mode == .expanded else { return Self.size(for: mode, hovering: hovering) }
        let full = Self.size(for: .expanded, hovering: hovering)
        if ui.showSettings || ui.showHistory || ui.showOnboarding { return full }
        if ui.tab == .home {
            // Hug the cards (header + cards + composer), scroll beyond the cap.
            let content = ui.homeContentHeight > 0 ? ui.homeContentHeight : 300
            if ui.large { return CGSize(width: full.width, height: min(full.height, 150 + content)) }
            return CGSize(width: 640, height: min(400, 150 + content))      // wide and short (macOS density); cards scroll
        }
        var h: CGFloat = 150                                   // header + composer
        let hasChat = !agent.lines.isEmpty || agent.phase != .idle
        if hasChat { h += max(56, ui.chatContentHeight + 14) }          // grows to the panel's full height, then scrolls
        if agent.markedRegion != nil { h += 40 }
        if !agent.attachments.isEmpty { h += 40 }
        h += ui.composerExtra
        return CGSize(width: ui.large ? full.width : 640, height: min(full.height, h))
    }

    /// A map that was just pinned (in the last 2 minutes) rides along on the answer card, so a trip being planned
    /// together is visible without opening Home.
    var peekMap: NSImage? {
        guard let p = ModuleCenter.shared.modules.first(where: { $0.id == "places" }) as? PlacesModule,
              let at = p.searchedAt, at >= agent.topicStarted,
              Date().timeIntervalSince(at) < 600, !TripBoard.shared.isVisible else { return nil }    // the big board shows it
        return p.map
    }

    /// The island's current rect in screen coordinates.
    /// Bottom edge of the island on screen (the answer card included), so other cards can sit below it.
    var islandBottomY: CGFloat { islandRect.minY }

    private var islandRect: CGRect {
        let size = self.size(for: mode, hovering: ui.hovering)
        let f = window.frame
        return CGRect(x: f.midX - size.width / 2, y: f.maxY - size.height, width: size.width, height: size.height)
    }

    // MARK: Actions

    func expand() {
        ui.glance = false
        agent.prewarm()          // opening the chat usually means a question is coming
        ui.peekText = nil
        ui.expanded = true
    }
    func collapse(force: Bool = false) {
        guard force || (agent.approval == nil && agent.consent == nil) else { return }
        ui.editingHome = false
        openedByHover = false; engaged = false
        hoverCloseTimer?.cancel(); hoverCloseTimer = nil
        ui.expanded = false
        ui.showSettings = false
        ui.showHistory = false
    }
    func toggle() { ui.expanded ? collapse() : expand() }

    /// The peek is one plain paragraph: no "## ", "**", list markers or link syntax showing as raw markdown.
    static func plain(_ md: String) -> String {
        var lines: [String] = []
        for raw in md.split(separator: "\n") {
            var l = raw.trimmingCharacters(in: .whitespaces)
            while l.hasPrefix("#") { l.removeFirst() }
            if l.hasPrefix("- ") || l.hasPrefix("* ") || l.hasPrefix("• ") { l = String(l.dropFirst(2)) }
            if let r = l.range(of: #"^\d+\.\s"#, options: .regularExpression) { l.removeSubrange(r) }
            l = l.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "").replacingOccurrences(of: "`", with: "")
            l = l.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
            l = l.trimmingCharacters(in: .whitespaces)
            if !l.isEmpty { lines.append(l.hasSuffix(".") || l.hasSuffix(":") || l.hasSuffix("?") || l.hasSuffix("!") ? l : l + ".") }
        }
        return lines.joined(separator: " ")
    }

    private func peek(_ raw: String) {
        guard !ui.expanded else { return }
        let text = Self.plain(raw)
        guard !text.isEmpty else { return }
        ui.peekText = text
        // stay long enough to read it (≈ 3.5 words a second), longer when Notch asked something back,
        // and never vanish while the pointer is on it
        let words = text.split(separator: " ").count
        let asks = text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
        schedulePeekHide(after: (asks || !agent.nextSteps.isEmpty) ? 30 : min(25, max(7, Double(words) / 3.5 + 3)))
    }
    private func schedulePeekHide(after secs: Double) {
        peekHide?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.ui.hovering { self.schedulePeekHide(after: 2); return }
            self.ui.peekText = nil
        }
        peekHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + secs, execute: work)
    }

    private func didChangeExpanded(_ e: Bool) {
        if e {
            let front = NSWorkspace.shared.frontmostApplication
            if front?.bundleIdentifier != Bundle.main.bundleIdentifier { appBeforeExpand = front }
            window.ignoresMouseEvents = false
            // a hover-open only shows the panel: typing keeps going to the user's app until they click into it
            if openedByHover { window.orderFrontRegardless() } else { window.makeKeyAndOrderFront(nil) }
            installOutsideClickMonitor()
        } else {
            // the open panel took the keyboard; closing must hand it back, or the user's typing goes nowhere.
            // NOT when the panel closed to show a permission pill: the pill needs the keyboard (⏎/esc answer it),
            // and handing it to the app underneath sent the user's ⏎ into that app instead.
            let asking = agent.approval != nil || agent.consent != nil || agent.accessAsk != nil
            if window.isKeyWindow && !asking {
                window.orderOut(nil)
                appBeforeExpand?.activate()
            }
            appBeforeExpand = nil
            window.orderFrontRegardless()
            removeOutsideClickMonitor()
            updateHover()
        }
    }

    // MARK: Mouse: hover + click-through outside the island

    private func installMouseTracking() {
        let handler: (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.updateHover() }
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: handler) {
            mouseMonitors.append(g)
        }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved], handler: { e in handler(e); return e }) {
            mouseMonitors.append(l)
        }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown], handler: { [weak self] e in
            MainActor.assumeIsolated {
                guard let self, self.ui.expanded, e.window === self.window else { return }
                self.engaged = true; self.hoverCloseTimer?.cancel(); self.hoverCloseTimer = nil
            }
            return e
        }) { mouseMonitors.append(l) }
        ui.$dropTargeted.removeDuplicates()
            .sink { [weak self] on in
                DispatchQueue.main.async {
                    guard let self, on, !self.ui.expanded, AppSettings.hoverOpens != .off,
                          self.agent.approval == nil, self.agent.consent == nil else { return }
                    self.openedByHover = true; self.engaged = false
                    withAnimation(NotchView.openSpring) { self.expand() }
                }
            }
            .store(in: &bag)
    }

    private var glanceTimer: DispatchWorkItem?
    private var lastMouse: (p: NSPoint, t: TimeInterval)?
    private var glanceClosedAt: TimeInterval = 0
    private func updateHover() {
        // hit zone: the island plus 8 pt (the hardware notch is hard to land on exactly)
        let m = Self.testMouse ?? NSEvent.mouseLocation, now = ProcessInfo.processInfo.systemUptime
        let inside = islandRect.insetBy(dx: -8, dy: -8).contains(m)
        // pointer speed: a fast pass across the top of the screen is not intent to open
        var speed = 0.0
        if let l = lastMouse, now > l.t { speed = hypot(m.x - l.p.x, m.y - l.p.y) / (now - l.t) }
        lastMouse = (m, now)
        if ui.hovering != inside {
            ui.hovering = inside
            if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("HOVER \(inside) mouse=\(m) island=\(islandRect)") }
        }
        IslandEvents.shared.paused = inside && mode == .event          // reading it: keep it open
        // the glance opens after a 0.3 s rest on the notch (the pointer slowed down, not passing through),
        // never within 0.4 s of closing (no flicker at the edge), and closes 0.12 s after leaving
        let hoverOpens = AppSettings.hoverOpens
        if inside && (mode == .idle || mode == .live) && !ui.glance && hoverOpens != .off {
            if speed > 260 || glanceTimer == nil || now - glanceClosedAt < 0.4 {
                glanceTimer?.cancel()
                let wait = max(0.3, 0.4 - (now - glanceClosedAt))
                let w = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.glanceTimer = nil
                    guard self.ui.hovering, !self.ui.expanded, !self.ui.glance else { return }
                    if hoverOpens == .full {
                        self.openedByHover = true; self.engaged = false
                        withAnimation(NotchView.openSpring) { self.expand() }
                    } else {
                        withAnimation(NotchView.openSpring) { self.ui.glance = true }
                    }
                }
                glanceTimer = w; DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: w)
            }
        } else if !inside && ui.glance {
            glanceTimer?.cancel()
            let w = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.glanceTimer = nil
                guard !self.ui.hovering else { return }
                self.glanceClosedAt = ProcessInfo.processInfo.systemUptime
                withAnimation(NotchView.closeSpring) { self.ui.glance = false }
            }
            glanceTimer = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: w)
        } else if !inside { glanceTimer?.cancel(); glanceTimer = nil }   // a cancelled hover never animates
        if ui.expanded && openedByHover && !engaged {
            if inside { hoverCloseTimer?.cancel(); hoverCloseTimer = nil }
            else if hoverCloseTimer == nil {
                let w = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.hoverCloseTimer = nil
                    guard self.ui.expanded, self.openedByHover, !self.engaged, !self.ui.hovering, !self.ui.dropTargeted,
                          self.agent.phase == .idle, !self.ui.showSettings, !self.ui.showHistory, !self.ui.editingHome,
                          !self.ui.showOnboarding else { return }
                    self.glanceClosedAt = ProcessInfo.processInfo.systemUptime
                    withAnimation(NotchView.closeSpring) { self.collapse() }
                }
                hoverCloseTimer = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
            }
        }
        window.ignoresMouseEvents = !(ui.expanded || inside || mode == .ask)
        updateVisibility()
    }

    // MARK: Stay out of the way

    private var hasNotch: Bool { screen.safeAreaInsets.top > 0 || ProcessInfo.processInfo.environment["NOTCH_FAKE_NOTCH"] != nil }
    private var fullScreenNow = false
    private var hiddenNow = false

    /// Out of sight when it isn't needed: during full-screen apps, and (on Macs/screens without a notch)
    /// whenever it's idle — it shows again on hover at the top centre, on the hotkey, or when it's working.
    func updateVisibility() {
        let idle = mode == .idle || mode == .live
        let hide = idle && !ui.hovering && (fullScreenNow || !hasNotch)
        pendingHide?.cancel(); pendingHide = nil
        guard hide != hiddenNow else { return }
        if hide && !fullScreenNow {
            // Let the close finish first: the panel glides into the small pill, THEN the pill fades away.
            let w = DispatchWorkItem { [weak self] in self?.applyVisibility(hidden: true) }
            pendingHide = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: w)
            return
        }
        applyVisibility(hidden: hide)
    }

    private var pendingHide: DispatchWorkItem?

    private func applyVisibility(hidden hide: Bool) {
        guard hide != hiddenNow else { return }
        if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" {
            print("VISIBILITY \(hide ? "hidden" : "shown") mode=\(mode) hovering=\(ui.hovering) fullScreen=\(fullScreenNow) hasNotch=\(hasNotch)")
        }
        hiddenNow = hide
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = hide ? 0.35 : 0.15
            ctx.timingFunction = CAMediaTimingFunction(name: hide ? .easeIn : .easeOut)
            window.animator().alphaValue = (hide || AppDelegate.hidden) ? 0 : 1
        }
    }

    private func refreshFullScreen() {
        let fs = PersonalContext.frontAppIsFullScreen(on: screen)
        if fs != fullScreenNow, ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" {
            print("FULLSCREEN \(fs) front=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
        }
        fullScreenNow = fs
        updateVisibility()
    }

    // MARK: Permission pill

    private var reopenAfterAsk = false
    private var appBeforeAsk: NSRunningApplication?

    private func askChanged(_ asking: Bool) {
        if asking {
            reopenAfterAsk = ui.expanded && agent.consent != nil   // a question typed in the panel: come back to the answer
            if ui.expanded { ui.expanded = false }
            let front = NSWorkspace.shared.frontmostApplication
            if front?.bundleIdentifier != Bundle.main.bundleIdentifier { appBeforeAsk = front }
            window.ignoresMouseEvents = false
            // Key without activating Notch, so ⏎ and esc answer the pill and never type into the user's app.
            window.makeKeyAndOrderFront(nil)
        } else {
            if window.isKeyWindow, !ui.expanded { window.orderOut(nil); appBeforeAsk?.activate(); window.orderFrontRegardless() }
            appBeforeAsk = nil
            if reopenAfterAsk { reopenAfterAsk = false; expand() }
            updateHover()
        }
    }

    private func installOutsideClickMonitor() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                // Close on any click elsewhere, also while Notch is thinking, acting or still drawing: the work carries
                // on and shows in the closed notch. Only an open Allow/Deny question (collapse() keeps it) and the
                // talk keys being held keep it open.
                guard let self, self.agent.phase != .listening, !self.ignoreOutsideClicks, !self.ui.showOnboarding else { return }
                self.collapse()
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let m = outsideClickMonitor { NSEvent.removeMonitor(m) }
        outsideClickMonitor = nil
    }
}

// MARK: - Shape

/// Notch silhouette: flush with the top edge, small concave "shoulders" at
/// the top corners (like the hardware notch), rounded bottom corners.
struct IslandShape: Shape {
    var top: CGFloat
    var bottom: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(top, bottom) }
        set { top = newValue.first; bottom = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        var p = Path()
        let t = min(top, r.width / 4), b = min(bottom, r.height / 2, r.width / 4)
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + t, y: r.minY + t), control: CGPoint(x: r.minX + t, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + t, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: r.minX + t + b, y: r.maxY), control: CGPoint(x: r.minX + t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - t, y: r.maxY - b), control: CGPoint(x: r.maxX - t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t, y: r.minY + t))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - t, y: r.minY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Views

private let mint = NotchStyle.mint
/// Apple-style spring; a gentle fade instead when the user turned on Reduce Motion.
private var island: Animation {
    NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        ? .easeInOut(duration: 0.15)
        : .spring(response: 0.42, dampingFraction: 0.8)
}

struct NotchView: View {
    @ObservedObject var ui: NotchUIState
    @ObservedObject var agent: Agent
    @ObservedObject var center = ModuleCenter.shared
    @ObservedObject var settings = AppSettings.shared
    @ObservedObject var events = IslandEvents.shared
    let controller: NotchController
    @State private var confirmBypassOff = false
    @State private var lastMode: IslandMode = .idle

    static func rank(_ m: IslandMode) -> Int {
        switch m { case .idle: 0; case .live: 1; case .listening, .thinking, .glance: 2; case .peek, .ask, .event: 3; case .expanded: 4 }
    }
    static var openSpring: Animation {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.42, dampingFraction: 0.8)
    }
    static var closeSpring: Animation {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 1)
    }

    private var mode: IslandMode { controller.mode }

    var body: some View {
        let size = controller.size(for: mode, hovering: ui.hovering || ui.dropTargeted)
        let shoulder: CGFloat = mode == .expanded ? 14 : 8
        ZStack(alignment: .top) {
            if mode == .event, let e = events.current {
                // the closed notch, untouched, and Apple's notification as a Liquid Glass banner hanging just below it
                let hw = NotchMetrics.hardware
                VStack(spacing: NotchController.bannerGap) {
                    IslandShape(top: 8, bottom: hw.height / 2).fill(Color.black).frame(width: hw.width, height: hw.height)
                    IslandEventView(e: e, waiting: events.waiting)
                        .frame(width: size.width, height: NotchController.bannerHeight)
                        .notchGlass(cornerRadius: 22)
                        .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
                        .transition(.asymmetric(
                            insertion: .modifier(active: SoftFocus(amount: 1, scale: 0.9), identity: SoftFocus(amount: 0, scale: 0.9))
                                .combined(with: .offset(y: -18)),
                            removal: .modifier(active: SoftFocus(amount: 1, scale: 0.9), identity: SoftFocus(amount: 0, scale: 0.9))
                                .combined(with: .offset(y: -18))))
                        .id(e.id)
                }
            } else {
                IslandBackground(shape: IslandShape(top: shoulder, bottom: mode == .expanded ? 26 : mode == .ask ? 30 : (mode == .peek || mode == .glance) ? 24 : size.height / 2),
                                 glass: Glass.on && [.expanded, .peek, .ask, .glance].contains(mode))
                    .shadow(color: .black.opacity(mode == .expanded || mode == .peek || mode == .ask ? 0.35 : 0), radius: 16, y: 6)
                if mode == .listening || mode == .thinking {
                    EdgeGlow(shape: IslandShape(top: shoulder, bottom: size.height / 2), thinking: mode == .thinking)
                        .transition(.opacity.animation(.easeOut(duration: 0.25)))
                }
                content
                    .padding(.horizontal, shoulder)
                    .clipShape(IslandShape(top: shoulder, bottom: mode == .expanded ? 26 : mode == .ask ? 30 : 20))
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(mode == .event ? AnyShape(Rectangle()) : AnyShape(IslandShape(top: shoulder, bottom: 20)))
        .onTapGesture { if mode != .expanded { controller.expand() } }
        .onDrop(of: [.fileURL], isTargeted: $ui.dropTargeted) { providers in
            // Drop files on the notch → keep them on the shelf.
            let shelf = ModuleCenter.shared.modules.compactMap { $0 as? ShelfModule }.first
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async { shelf?.add([url]) }
                }
            }
            return shelf != nil
        }
        .overlay(alignment: .bottom) {
            if ui.dropTargeted {
                Text("Drop to keep on the shelf")
                    .font(.notch(12, .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .notchPrimary()
                    .offset(y: 34)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .frame(width: NotchController.canvas.width, height: NotchController.canvas.height, alignment: .top)
        // Open with a little life (small bounce), close by gliding shut (no bounce, a bit quicker) — like the iPhone island.
        .animation(Self.rank(mode) >= Self.rank(lastMode) ? Self.openSpring : Self.closeSpring, value: mode)
        .onChange(of: mode) { _, m in lastMode = m }
        .animation(island, value: ui.hovering)
    }

    /// One state's content leaves almost at once and the next one fades in just after,
    /// so two states never show on top of each other ("double text").
    /// Like the iPhone island: new content comes in from a soft blur and slightly small; old content
    /// blurs, shrinks into the island and fades — never two states on top of each other.
    static let swap: AnyTransition = .asymmetric(
        insertion: .modifier(active: SoftFocus(amount: 1), identity: SoftFocus(amount: 0))
            .animation(.smooth(duration: 0.32).delay(0.1)),
        removal: .modifier(active: SoftFocus(amount: 1), identity: SoftFocus(amount: 0))
            .animation(.easeIn(duration: 0.12)))

    @ViewBuilder
    private var content: some View {
        switch mode {
        case .idle:
            HStack {
                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(maxHeight: .infinity)
            .transition(Self.swap)
        case .live:
            // Live Activity: module views either side of the hardware notch.
            HStack(spacing: 0) {
                if ui.hovering || ui.dropTargeted {
                center.live?.compactLeading.frame(width: NotchController.wing - 12, alignment: .center)
                Spacer(minLength: 0)
                center.live?.compactTrailing.frame(width: NotchController.wing - 12, alignment: .center)
                }
            }
            .padding(.horizontal, 10)
            .frame(maxHeight: .infinity)
            .transition(Self.swap)
        case .listening:
            HStack(spacing: 12) {
                Text(agent.liveTranscript.isEmpty ? "Listening" : agent.liveTranscript)
                    .font(.system(size: 14, weight: agent.liveTranscript.isEmpty ? .semibold : .medium)).foregroundStyle(.white)
                    .lineLimit(1).truncationMode(.head)
                Spacer(minLength: 0)
                ToneSymbol(tone: .listening)
            }
            .padding(.leading, 20).padding(.trailing, 16)
            .frame(height: 42).frame(maxHeight: .infinity, alignment: .bottom)
            .transition(Self.swap)
        case .thinking:
            let tone: IslandTone = agent.phase == .acting ? .acting
                : (agent.phase == .idle && agent.speaking) ? .speaking
                : (agent.readingMode && agent.phase == .idle) ? .reading : .thinking
            let detail = agent.islandNote ?? agent.lookingAt.map { "Looking at \($0)" } ?? (tone == .speaking ? agent.receipt : nil)
            HStack(spacing: 10) {
                if let app = agent.lookingAt {
                    // Like the camera dot: you always know when Notch has your screen.
                    // the real icon of the app Notch is looking at, as the Dynamic Island shows its source app
                    Group {
                        if let icon = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == app })?.icon
                            ?? NSWorkspace.shared.runningApplications.first(where: { $0.activationPolicy == .regular && ($0.localizedName ?? "").localizedCaseInsensitiveContains(app) })?.icon {
                            Image(nsImage: icon).resizable().interpolation(.high).frame(width: 18, height: 18)
                        } else {
                            Image(systemName: "display").font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.8))
                        }
                    }
                    .help("Notch is looking at \(app)").accessibilityLabel("Looking at \(app)")
                }
                Text(tone.word).font(.notch(14, .semibold)).foregroundStyle(.white)
                    .contentTransition(.opacity)
                if let detail, detail.trimmingCharacters(in: CharacterSet(charactersIn: ".… ")).caseInsensitiveCompare(tone.word) != .orderedSame {
                    Text(detail).font(.notch(12.5, .medium)).foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1).truncationMode(.tail)
                        .contentTransition(.opacity)
                }
                Spacer(minLength: 6)
                ToneSymbol(tone: tone)
                Button {
                    if agent.phase == .idle && agent.speaking { agent.interrupt() }
                    else if agent.readingMode && agent.phase == .idle { agent.stopReading() } else { agent.stop() }
                } label: {
                    Image(systemName: "stop.fill").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.white.opacity(0.85))
                        .frame(width: 22, height: 22).background(Circle().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(PressableStyle())
                .help(agent.readingMode ? "Stop reading with me (⌃⌥R)" : "Stop (esc)").accessibilityLabel(agent.readingMode ? "Stop reading with me" : "Stop")
            }
            .padding(.leading, 20).padding(.trailing, 10)
            .frame(height: 42).frame(maxHeight: .infinity, alignment: .bottom)
            .animation(.smooth(duration: 0.35), value: tone)
            .transition(Self.swap)
        case .peek:
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 12) {
                    Orb(size: 20, active: false).padding(.top, 1)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(ui.peekText ?? "")
                            .font(.notch(13)).foregroundStyle(.white)
                            .lineLimit(controller.peekMap != nil ? 4 : 3)
                            .fixedSize(horizontal: false, vertical: true)
                        if (ui.peekText ?? "").count > (controller.peekMap != nil ? 190 : 150) {      // a long answer: say where the rest is
                            Text("Click to read the full answer").font(.notch(11, .medium)).foregroundStyle(.white.opacity(0.55))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let map = controller.peekMap {
                        Image(nsImage: map).resizable().aspectRatio(contentMode: .fill)
                            .frame(width: 176, height: 88)
                            .clipShape(NotchCut(radius: 12, top: 3))
                            .notchRim(NotchCut(radius: 12, top: 3))
                            .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    }
                }
                if agent.phase == .idle && !agent.nextSteps.isEmpty {   // choices right on the card (plan with me, run it in the background...)
                    NextStepPills(items: agent.nextSteps, pressed: ui.pressedChip) { s in ui.peekText = nil; agent.askNext(s) }
                        .padding(.leading, 32)
                }
            }
            .animation(.smooth(duration: 0.35), value: controller.peekMap != nil)
            .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 10)
            .frame(maxHeight: .infinity, alignment: .center)
            .transition(Self.swap)
        case .event:
            EmptyView()                                   // drawn as the glass banner below the notch (see body)
        case .glance:
            GlanceView().padding(.top, max(0, NotchMetrics.cameraInset - 12)).transition(Self.swap)
        case .ask:
            AskPill(agent: agent)
                .transition(Self.swap)
        case .expanded:
            expandedBody
                .transition(.asymmetric(
                    insertion: .modifier(active: SoftFocus(amount: 1, scale: 0.94), identity: SoftFocus(amount: 0, scale: 0.94))
                        .animation(.smooth(duration: 0.36).delay(0.08)),
                    removal: .modifier(active: SoftFocus(amount: 1, scale: 0.9), identity: SoftFocus(amount: 0, scale: 0.9))
                        .animation(.easeIn(duration: 0.08))))
        }
    }

    private var expandedBody: some View {
        VStack(spacing: 0) {
            header
                .overlay {
                    // Pinned to the centre so it never shifts between screens.
                    if ui.showOnboarding {
                        Text("Welcome").font(.notch(13, .semibold)).foregroundStyle(.white)
                    } else if ui.showSettings || ui.showHistory {
                        Text(ui.showSettings ? "Settings" : "Chats").font(.notch(13, .semibold)).foregroundStyle(.white)
                    } else {
                        TabSwitch(tab: $ui.tab)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 36)
                .padding(.bottom, 8)
            if ui.showSettings {
                SettingsView()
                    .frame(maxHeight: .infinity, alignment: .top)
                    .transition(.opacity)
            } else if ui.showOnboarding {
                OnboardingView(model: controller.onboarding,
                               tryIt: { q in controller.finishOnboarding(); ui.tab = .chat; agent.ask(q) },   // answer peeks/draws without the big panel
                               finish: { controller.finishOnboarding() })
                    .frame(maxHeight: .infinity)
                    .transition(.opacity)
            } else if ui.showHistory {
                HistoryView(agent: agent) { ui.showHistory = false; ui.tab = .chat }
                    .frame(maxHeight: .infinity, alignment: .top)
                    .transition(.opacity)
            } else {
                Group {
                    if ui.tab == .home && agent.approval == nil && agent.consent == nil { homePage }
                    else { transcript }
                }
                .transition(.opacity)
                VStack(spacing: 8) {
                    if let c = agent.consent {
                        ConsentView(consent: c, agent: agent)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if let a = agent.approval {
                        ApprovalView(approval: a, agent: agent)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if agent.markedRegion != nil { markedChip.transition(.opacity) }
                    if !agent.attachments.isEmpty { filesChip.transition(.opacity) }
                    composer
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 18)
                .frame(minWidth: 0, maxWidth: .infinity)
            }
        }
        .animation(island, value: ui.showSettings)
        .animation(island, value: ui.showHistory)
        .animation(island, value: ui.tab)
        .animation(island, value: agent.approval?.id)
        .animation(island, value: agent.consent?.id)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Orb(size: 18, active: agent.phase != .idle, still: agent.phase == .idle)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text("Notch").font(.notch(14, .semibold)).foregroundStyle(.white)
                    if settings.bypassApprovals && !ui.showOnboarding {
                        // Tap once: "Turn off?"; tap again: off. No hidden menus.
                        Button {
                            if confirmBypassOff { settings.bypassApprovals = false; confirmBypassOff = false }
                            else {
                                confirmBypassOff = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { confirmBypassOff = false }
                            }
                        } label: {
                            Group {
                                if confirmBypassOff {
                                    Text("Ask first?").font(.notch(10.5, .semibold)).foregroundStyle(.white)
                                        .padding(.horizontal, 7).padding(.vertical, 2).notchPrimary()
                                } else {
                                    Image(systemName: "bolt.fill").font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.45))
                                }
                            }
                        }
                        .buttonStyle(PressableStyle())
                        .help("Acting without asking (sending, paying, deleting still ask). Click to turn off.")
                    }
                }
                if !statusText.isEmpty {
                    Text(statusText).font(.notch(11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                        .contentTransition(.opacity)
                }
            }
            .frame(maxWidth: 150, alignment: .leading)   // never runs into the centred tabs
            Spacer(minLength: 0)
            if !ui.showOnboarding { headerButtons } else {
                // Always a way out of setup.
                iconButton("xmark", help: "Close setup (esc)") { controller.finishOnboarding() }
            }
        }
    }

    private var headerButtons: some View {
            HStack(spacing: 6) {
                iconButton("square.and.pencil", help: "New chat") { agent.newConversation(); ui.tab = .chat; ui.showHistory = false }
                iconButton(ui.showHistory ? "xmark" : "bubble.left.and.bubble.right", help: "Chats") {
                    ui.showSettings = false; ui.showHistory.toggle()
                }
                iconButton(ui.showSettings ? "xmark" : "gearshape", help: "Settings") { ui.showHistory = false; ui.showSettings.toggle() }
                iconButton(ui.large ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                           help: ui.large ? "Make smaller" : "Make bigger") { controller.setLarge(!ui.large) }
                iconButton("chevron.up", help: "Close") { controller.collapse() }
            }
    }

    private var statusText: String {
        switch agent.phase {
        case .idle: return ""
        case .listening: return "Listening…"
        case .thinking: return "Thinking…"
        case .acting: return agent.approval != nil ? "Needs your OK" : "Working… esc to stop"
        }
    }

    private var greeting: String {
        let first = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        let h = Calendar.current.component(.hour, from: Date())
        let part = h < 5 ? "Hello" : h < 12 ? "Good morning" : h < 17 ? "Good afternoon" : "Good evening"
        return first.isEmpty ? part : "\(part), \(first)"
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(greeting).font(.notch(22, .semibold)).foregroundStyle(.white)
            Text("I can see your screen when you allow it, point at things, and do tasks for you.")
                .font(.notch(13)).foregroundStyle(.white.opacity(0.55))
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                suggestion("eye", "What am I looking at?") { agent.ask("What am I looking at?") }
                suggestion("viewfinder", "Mark something to ask about") { controller.onMark?() }
                suggestion("hand.point.up.left", "Show me how to do something here") {
                    ui.draft = "Show me how to "
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func suggestion(_ icon: String, _ text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 12, weight: .medium)).frame(width: 16)
                Text(text).font(.notch(13, .medium))
            }
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(NotchCut().fill(Color.white.opacity(0.07)))
            .overlay(NotchCut().stroke(Color.white.opacity(0.08)))
            .contentShape(NotchCut())
        }
        .buttonStyle(PressableStyle())
    }

    private var transcript: some View {
        Group {
            if agent.lines.isEmpty && agent.phase == .idle {
                Color.clear.frame(height: 0)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(Array(agent.lines.enumerated()), id: \.element.id) { i, line in
                                MessageRow(line: line, onUndo: { agent.undoTyping($0) },
                                           showAvatar: i == 0 || agent.lines[i - 1].role != .assistant).id(line.id)
                                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 8)), removal: .opacity))
                            }
                            if agent.phase == .listening, !agent.liveTranscript.isEmpty {
                                MessageRow(line: ChatLine(role: .user, text: agent.liveTranscript)).opacity(0.55)
                            }
                            if agent.phase == .thinking { TypingRow().id("typing") }
                            if agent.phase == .idle && !agent.nextSteps.isEmpty {
                                NextStepPills(items: agent.nextSteps, pressed: ui.pressedChip) { agent.askNext($0) }
                                    .transition(.opacity.combined(with: .offset(y: 6)))
                            }
                            Color.clear.frame(height: 4).id("bottom")
                        }
                        .padding(.horizontal, 18)
                        .padding(.top, 6)
                        .background(GeometryReader { g in
                            Color.clear.preference(key: ChatHeightKey.self, value: g.size.height)
                        })
                        .animation(island, value: agent.lines.count)
                        .animation(island, value: agent.phase)
                    }
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.05),
                                                 .init(color: .black, location: 0.95), .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
                    .onPreferenceChange(ChatHeightKey.self) { h in
                        let r = (h / 8).rounded() * 8
                        if abs(r - ui.chatContentHeight) >= 8 { withAnimation(island) { ui.chatContentHeight = r } }
                    }
                    .onAppear { DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) } }
                    .onChange(of: ui.expanded) { _, open in if open { DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) } } }
                    .onChange(of: ui.large) { _, _ in DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { proxy.scrollTo("bottom", anchor: .bottom) } }
                    .onChange(of: agent.lines.count) { _, _ in
                        withAnimation(island) { proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                    .onChange(of: agent.phase) { _, _ in
                        withAnimation(island) { proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    /// Home: the everyday cards (now playing, timers, reminders, calendar, time, shelf).
    private var homePage: some View {
        ScrollView(showsIndicators: false) {
            let cards = ui.editingHome ? center.cards : center.liveCards
            VStack(spacing: 10) {
                if !ui.editingHome {
                    PermissionHealthStrip()
                    homeHero.padding(.bottom, cards.isEmpty ? 4 : 10)
                }
                if ui.editingHome { HStack {
                    Text(ui.editingHome ? "Drag to reorder, ⊖ to hide" : homeTitle)
                        .font(.notch(12, .medium)).foregroundStyle(.white.opacity(0.6))
                        .contentTransition(.opacity)
                    Spacer()
                    Button { withAnimation(island) { ui.editingHome.toggle() } } label: {
                        Text(ui.editingHome ? "Done" : "Edit")
                            .font(.notch(12, .semibold))
                            .foregroundStyle(ui.editingHome ? .white : .white.opacity(0.8))
                            .padding(.horizontal, 12).padding(.vertical, 4)
                            .background(NotchCut().fill(ui.editingHome ? AnyShapeStyle(NotchStyle.primaryFill) : AnyShapeStyle(Color.white.opacity(0.1))))
                    }
                    .buttonStyle(PressableStyle())
                }
                .padding(.horizontal, 4) }

                if ui.editingHome {
                    masonry(cards)
                } else {
                    // Hierarchy: what's happening now, then today's plan, then things kept for you.
                    ForEach(HomeSection.allCases, id: \.self) { sec in
                        let group = cards.filter { HomeSection.of($0.id) == sec }
                        if !group.isEmpty {
                            HomeSectionHeader(section: sec, detail: sec == .today ? homeTitle : nil).padding(.top, 4)
                            if group.count == 1 { editable(group[0]) } else { masonry(group) }
                        }
                    }
                    Button { withAnimation(island) { ui.editingHome = true } } label: {
                        Label("Edit Home", systemImage: "slider.horizontal.3")
                            .font(.notch(11.5, .medium)).foregroundStyle(.white.opacity(0.45))
                    }
                    .buttonStyle(PressableStyle())
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 6)
                }

                if ui.editingHome {
                    let hidden = center.ordered.filter { center.hidden.contains($0.id) }
                    if !hidden.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("ADD TO HOME").font(.notch(10.5, .semibold)).kerning(0.6)
                                .foregroundStyle(.white.opacity(0.6))
                            FlowRow(items: hidden.map { ($0.id, $0.title, $0.symbol) }) { item in
                                Button { withAnimation(island) { center.setShown(item.0, true) } } label: {
                                    Label(item.1, systemImage: item.2)
                                        .font(.notch(12, .medium)).foregroundStyle(.white)
                                        .padding(.horizontal, 12).padding(.vertical, 7)
                                        .background(NotchCut().fill(Color.white.opacity(0.1)))
                                        .overlay(NotchCut().stroke(Color.white.opacity(0.1)))
                                }
                                .buttonStyle(PressableStyle())
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                    Text("Tip: you can also say “add weather to Home” or “put timers first”.")
                        .font(.notch(11.5)).foregroundStyle(.white.opacity(0.6))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 2)
            .padding(.bottom, 12)
            .animation(island, value: cards.map(\.id))
            .background(GeometryReader { g in Color.clear.preference(key: HomeHeightKey.self, value: g.size.height) })
        }
        .onPreferenceChange(HomeHeightKey.self) { h in
            let r = (h / 8).rounded() * 8
            if abs(r - ui.homeContentHeight) >= 8 { withAnimation(island) { ui.homeContentHeight = r } }
        }
        .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.975),
                                     .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
        .padding(.bottom, 6)
        .frame(maxHeight: .infinity)
    }

    /// Home's front door: an SF Pro greeting on the plain surface and three suggestions as Apple capsule buttons.
    private var homeHero: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(greeting + ".").font(.notch(20, .semibold)).tracking(-0.3).foregroundStyle(.primary)
            Text("What shall we look at, learn or get done?")
                .font(.notch(12)).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                heroChip("What's on my screen?", symbol: "eye") { agent.ask("What am I looking at? Explain it.") }
                heroChip("Show me in 3D", symbol: "cube") { ui.tab = .chat; ui.draft = "Show me in 3D how " }
                heroChip("Plan my day", symbol: "calendar") { agent.ask("Plan my day from my calendar and reminders.") }
            }
            .padding(.top, 6)
        }
        .padding(.horizontal, 4).padding(.top, 2).padding(.bottom, 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.colorScheme, .dark)
    }

    /// A suggestion as an Apple capsule button: SF Symbol + SF Pro 13 on a quiet white fill.
    private func heroChip(_ text: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).symbolVariant(.fill).font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(NotchStyle.brandLight)
                Text(text).font(.notch(12.5, .semibold)).foregroundStyle(.white)
            }
            .padding(.horizontal, 12).frame(height: 28)
            .background { GlassControlBackground(shape: NotchCut()) }
            .contentShape(NotchCut())
        }
        .buttonStyle(PressableStyle())
    }

    private var homeTitle: String {
        let f = DateFormatter(); f.dateFormat = "EEEE, d MMMM"
        return f.string(from: Date())
    }

    @ViewBuilder
    /// Two top-aligned columns, filled alternately.
    private func masonry(_ cards: [(id: String, view: AnyView)]) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 10) {
                ForEach(Array(cards.enumerated()).filter { $0.offset % 2 == 0 }, id: \.element.id) { editable($0.element) }
            }
            VStack(spacing: 10) {
                ForEach(Array(cards.enumerated()).filter { $0.offset % 2 == 1 }, id: \.element.id) { editable($0.element) }
            }
        }
    }

    @ViewBuilder
    private func editable(_ c: (id: String, view: AnyView)) -> some View {
        if ui.editingHome {
            JiggleCard(seed: c.id.hashValue) {
                c.view.allowsHitTesting(false)
            }
            .overlay(alignment: .topLeading) {
                Button { withAnimation(island) { center.setShown(c.id, false) } } label: {
                    Image(systemName: "minus").font(.system(size: 10, weight: .heavy)).foregroundStyle(.black)
                        .frame(width: 20, height: 20).background(Circle().fill(Color.white))
                        .shadow(color: .black.opacity(0.4), radius: 3)
                }
                .buttonStyle(PressableStyle())
                .offset(x: -6, y: -6)
            }
            .onDrag { NSItemProvider(object: c.id as NSString) }
            .onDrop(of: [.text], isTargeted: nil) { providers in
                _ = providers.first?.loadObject(ofClass: NSString.self) { obj, _ in
                    guard let dragged = obj as? String, dragged != c.id else { return }
                    DispatchQueue.main.async { withAnimation(island) { center.move(dragged, before: c.id) } }
                }
                return true
            }
        } else {
            c.view
        }
    }

    private var filesChip: some View {
        HStack(spacing: 6) {
            Image(systemName: "doc.on.doc").font(.system(size: 11, weight: .semibold))
            Text(agent.attachments.count == 1 ? agent.attachments[0].lastPathComponent
                 : "\(agent.attachments.count) files, ask anything about them")
                .font(.notch(12, .medium)).lineLimit(1)
            Spacer()
            Button { agent.attachments = [] } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                .buttonStyle(.plain)
        }
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(NotchCut().fill(Color.white.opacity(0.1)))
    }

    private var markedChip: some View {
        HStack(spacing: 6) {
            Image(systemName: "viewfinder").font(.system(size: 11, weight: .semibold))
            Text("Marked area, only this part is shared").font(.notch(12, .medium))
            Spacer()
            Button { agent.markedRegion = nil } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                .buttonStyle(.plain)
        }
        .foregroundStyle(mint)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(NotchCut().fill(mint.opacity(0.12)))
    }

    /// Composer: grows to four lines; mark + mic on the left, send on the right.
    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            composerButton("viewfinder", help: "Mark an area (⌃⌥M)", active: agent.markedRegion != nil) { controller.onMark?() }
            TextField("Ask anything, or tell me what to do", text: $ui.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.notch(settings.largeText ? 16 : 13))
                .foregroundStyle(.white)
                .lineLimit(1...8)
                .fixedSize(horizontal: false, vertical: true)    // always its natural height (never squeezed to one line)
                .padding(.vertical, 7)
                // Measure how tall the text WANTS to be (not the squeezed field), so the bar grows to fit it.
                .background(alignment: .topLeading) {
                    Text(ui.draft.isEmpty ? " " : ui.draft + " ")
                        .font(.notch(settings.largeText ? 16 : 13))
                        .lineLimit(8)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 7)
                        .hidden()
                        .background(GeometryReader { g in Color.clear.preference(key: ComposerHeightKey.self, value: g.size.height) })
                }
                .onPreferenceChange(ComposerHeightKey.self) { h in
                    let single: CGFloat = settings.largeText ? 33 : 30
                    let extra = max(0, ((h - single) / 2).rounded(.up) * 2)
                    if abs(extra - ui.composerExtra) >= 2 { withAnimation(island) { ui.composerExtra = extra } }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .onSubmit(send)
            if !agent.liveChat {
                composerButton(agent.phase == .listening ? "stop.fill" : "mic", help: "Talk, tap again to send (or hold \(TalkKeys.current.short))",
                               active: agent.phase == .listening) { controller.onMicToggle?() }
            }
            liveButton
            if agent.phase == .thinking || agent.phase == .acting {
                // While it's working, the send button becomes Stop (always visible, not only Esc).
                Button { agent.stop() } label: {
                    Image(systemName: "stop.fill").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .notchPrimary(radius: 11)
                }
                .buttonStyle(PressableStyle())
                .help("Stop (esc)").accessibilityLabel("Stop")
                .transition(.scale.combined(with: .opacity))
            } else {
                Button(action: send) {
                    Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold))
                        .foregroundStyle(canSend ? .white : .white.opacity(0.45))
                        .frame(width: 26, height: 26)
                        .background(NotchCut(radius: 11).fill(canSend ? AnyShapeStyle(NotchStyle.primaryFill) : AnyShapeStyle(Color.white.opacity(0.08))))
                        .notchRim(NotchCut(radius: 11), strong: canSend)
                }
                .buttonStyle(PressableStyle())
                .disabled(!canSend)
                .help("Send (return)").accessibilityLabel("Send")
                .animation(.easeOut(duration: 0.15), value: canSend)
            }
        }
        .padding(.leading, 6).padding(.trailing, 6).padding(.vertical, 4)
        .frame(minWidth: 0, maxWidth: .infinity)
        .background(NotchCut(radius: 18).fill(Color.black.opacity(0.28)))
        .notchRim(NotchCut(radius: 18))
    }

    /// Live voice chat: a pill that says what's happening; tap to start or end.
    private var liveButton: some View {
        Button { controller.onLiveToggle?() } label: {
            HStack(spacing: 6) {
                if agent.liveChat {
                    Waveform(level: agent.phase == .listening ? ui.audioLevel : 0.05).frame(width: 22, height: 14)
                    Text(liveLabel).font(.notch(12, .semibold))
                } else {
                    Image(systemName: "waveform").font(.system(size: 12, weight: .semibold))
                    Text("Live").font(.notch(12, .semibold))
                }
            }
            .foregroundStyle(agent.liveChat ? .white : .white.opacity(0.75))
            .padding(.horizontal, 10).frame(height: 26)
            .background(NotchCut().fill(agent.liveChat ? AnyShapeStyle(NotchStyle.primaryFill) : AnyShapeStyle(Color.white.opacity(0.08))))
            .notchRim(NotchCut(), strong: agent.liveChat)
        }
        .buttonStyle(PressableStyle())
        .help(agent.liveChat ? "End live chat (Esc, or say “bye”)" : "Live chat: just talk, I answer out loud and keep listening")
        .animation(island, value: agent.liveChat)
    }

    private var liveLabel: String {
        switch agent.phase {
        case .listening: return "Listening"
        case .thinking: return "Thinking"
        case .acting: return "Working"
        case .idle: return agent.isSpeaking ? "Speaking, tap to end" : "Live, tap to end"
        }
    }

    private var canSend: Bool { !ui.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func composerButton(_ icon: String, help: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 13, weight: .medium))
                .foregroundStyle(active ? mint : .white.opacity(0.6))
                .frame(width: 26, height: 26)
                .background(Circle().fill(active ? mint.opacity(0.15) : .clear))
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle()).help(help).accessibilityLabel(a11y(help))
    }

    private func send() {
        let t = ui.draft
        guard !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        ui.draft = ""
        ui.tab = .chat
        agent.ask(t)
    }

    private func iconButton(_ name: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.78)).frame(width: 28, height: 28)
                .background { GlassControlBackground(shape: Circle()) }
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle()).help(help).accessibilityLabel(a11y(help))
    }
}

/// VoiceOver name from a tooltip: the words without the keyboard hint in brackets.
func a11y(_ help: String) -> String {
    help.replacingOccurrences(of: #"\s*\([^)]*\)\s*$"#, with: "", options: .regularExpression)
}

/// Subtle press feedback, like iOS.
/// iOS-style gentle wiggle while editing Home.
struct JiggleCard<Content: View>: View {
    let seed: Int
    @ViewBuilder let content: () -> Content
    @State private var on = false
    var body: some View {
        content()
            .rotationEffect(.degrees(on ? 0.6 : -0.6))
            .animation(.easeInOut(duration: 0.14 + Double(abs(seed) % 5) * 0.01).repeatForever(autoreverses: true), value: on)
            .onAppear { on = true }
    }
}

/// Simple wrapping row of chips.
struct FlowRow<Item, Cell: View>: View {
    let items: [Item]
    @ViewBuilder let cell: (Item) -> Cell
    var body: some View {
        // Lightweight: 3 per row is enough for a handful of hidden cards.
        VStack(alignment: .leading, spacing: 8) {
            ForEach(0..<((items.count + 2) / 3), id: \.self) { r in
                HStack(spacing: 8) {
                    ForEach(r * 3..<min(r * 3 + 3, items.count), id: \.self) { i in cell(items[i]) }
                }
            }
        }
    }
}

/// Home | Chat segmented switch, Apple style.
struct TabSwitch: View {
    @Binding var tab: NotchTab
    @Namespace private var ns
    var body: some View {
        HStack(spacing: 2) {
            ForEach([NotchTab.home, .chat], id: \.self) { t in
                Button { withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { tab = t } } label: {
                    Text(t == .home ? "Home" : "Chat")
                        .font(.notch(12, .semibold))
                        .foregroundStyle(tab == t ? .white : .white.opacity(0.7))
                        .padding(.horizontal, 14).padding(.vertical, 5)
                        .background {
                            if tab == t { NotchCut().fill(NotchStyle.brand.opacity(0.32)).overlay(NotchCut().strokeBorder(LinearGradient(colors: [.clear, NotchStyle.brandLight], startPoint: .top, endPoint: .bottom), lineWidth: 1.2)).shadow(color: NotchStyle.brand.opacity(0.6), radius: 7, y: 3).matchedGeometryEffect(id: "tab", in: ns) }
                        }
                        .contentShape(NotchCut())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(NotchCut(radius: 15).fill(Color.black.opacity(0.35)))
        .notchRim(NotchCut(radius: 15))
    }
}

struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// One message: user on the right in a soft bubble; Notch on the left,
/// plain text like Apple's own apps; status and errors as quiet pills.
struct MessageRow: View {
    let line: ChatLine
    var onUndo: ((ChatLine) -> Void)? = nil
    /// Only the first of several replies in a row shows the nib, like a person talking in one breath.
    var showAvatar = true
    @ObservedObject private var settings = AppSettings.shared
    private var k: CGFloat { settings.largeText ? 1.22 : 1 }
    @ViewBuilder private var avatar: some View {
        if showAvatar { Orb(size: 16, active: false, still: true).padding(.top, 2) }
        else { Color.clear.frame(width: 16, height: 1) }
    }
    /// "Looked at Safari, picture deleted": every answer that used the screen says which app, quietly.
    @ViewBuilder private var receipt: some View {
        if let app = line.lookedAt {
            HStack(spacing: 5) {
                Image(systemName: "eye").font(.system(size: 9.5 * k, weight: .semibold))
                Text("Looked at \(app), picture deleted").font(.system(size: 11 * k, weight: .medium))
            }
            .foregroundStyle(.white.opacity(0.42))
            .help("Notch took one picture of \(app) for this answer and deleted it right after.")
        }
    }

    var body: some View {
        switch line.role {
        case .user:
            HStack {
                Spacer(minLength: 60)
                Text(line.text)
                    .font(.system(size: 14 * k))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.12)))
                    .textSelection(.enabled)
            }
        case .assistant where line.rich || RichAnswer.looksRich(line.text):
            HStack(alignment: .top, spacing: 10) {
                avatar
                VStack(alignment: .leading, spacing: 6) {
                    RichAnswer(text: line.text, k: k)
                    receipt
                }
            }
        case .assistant:
            HStack(alignment: .top, spacing: 10) {
                avatar
                VStack(alignment: .leading, spacing: 6) {
                    Text(line.text)
                        .font(.system(size: 14.5 * k))
                        .lineSpacing(3)
                        .foregroundStyle(.white.opacity(0.95))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    receipt
                }
            }
        case .status where line.usage:
            // what this answer cost, quietly: tokens in (cache share), out, ≈ $, time
            HStack(spacing: 5) {
                Image(systemName: "gauge.with.dots.needle.33percent").font(.system(size: 9.5 * k, weight: .semibold))
                Text(line.text).font(.system(size: 11 * k, weight: .medium).monospacedDigit())
            }
            .foregroundStyle(.white.opacity(0.38))
            .padding(.leading, 26)
            .help("Tokens this answer used (measured by Claude Code). Turn off in Settings.")
        case .status:
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark").font(.system(size: 10 * k, weight: .bold))
                    Text(line.text).font(.system(size: 12 * k, weight: .medium)).lineLimit(2)
                }
                .foregroundStyle(.white.opacity(0.65))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(NotchCut().fill(Color.white.opacity(0.06)))
                if line.undoTyping > 0, let onUndo {
                    Button { onUndo(line) } label: {
                        Label("Undo typing", systemImage: "arrow.uturn.backward")
                            .font(.system(size: 12 * k, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(NotchCut().fill(Color.white.opacity(0.14)))
                    }
                    .buttonStyle(PressableStyle())
                    .help("Undo what Notch typed (⌘Z in that app)").accessibilityLabel("Undo what Notch typed")
                }
            }
            .padding(.leading, 26)
        case .error:
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill").font(.system(size: 13 * k))
                    .foregroundStyle(NotchStyle.amber)
                Text(line.text).font(.system(size: 13 * k)).foregroundStyle(.white.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(NotchStyle.amber.opacity(0.12)))
            .padding(.leading, 26)
        }
    }
}

/// Follow-ups under the answer: small glass pills, the first one in Notch's mint. Tap to ask it (or just say it).
struct NextStepPills: View {
    let items: [String]
    var pressed: String? = nil
    let onTap: (String) -> Void
    @State private var shown = false
    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, s in
                Button { onTap(s) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: i == 0 ? "arrow.turn.down.right" : "sparkle").font(.system(size: 9.5, weight: .bold))
                        Text(s).font(.notch(12, .semibold)).lineLimit(1)
                    }
                    .foregroundStyle(Color.white.opacity(i == 0 ? 1 : 0.9))
                    .padding(.horizontal, 11).frame(height: 26)
                    .background(NotchCut().fill(i == 0 ? AnyShapeStyle(NotchStyle.primaryFill) : AnyShapeStyle(Color.white.opacity(0.10))))
                    .overlay(NotchCut().stroke(Color.white.opacity(i == 0 ? 0 : 0.14)))
                }
                .buttonStyle(PressableStyle())
                .scaleEffect(pressed == s ? 0.93 : 1)
                .overlay(NotchCut().stroke(NotchStyle.brandLight, lineWidth: pressed == s ? 2 : 0))
                .animation(.spring(duration: 0.22), value: pressed)
                .help("Ask: \(s)")
                .opacity(shown ? 1 : 0).offset(y: shown ? 0 : 6)
                .animation(.spring(duration: 0.38, bounce: 0.25).delay(Double(i) * 0.07), value: shown)
            }
            Spacer(minLength: 0)
        }
        .onAppear { shown = true }
    }
}

struct TypingRow: View {
    var body: some View {
        HStack(spacing: 10) {
            Orb(size: 16, active: true)
            TimelineView(.animation) { t in
                let x = t.date.timeIntervalSinceReferenceDate
                Text("Thinking")
                    .font(.notch(13, .medium))
                    .foregroundStyle(
                        LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.9), .white.opacity(0.35)],
                                       startPoint: UnitPoint(x: (x.truncatingRemainder(dividingBy: 1.6)) / 1.6 * 2 - 1, y: 0),
                                       endPoint: UnitPoint(x: (x.truncatingRemainder(dividingBy: 1.6)) / 1.6 * 2, y: 0)))
            }
        }
    }
}

struct Waveform: View {
    let level: CGFloat
    var color: Color = mint
    var body: some View {
        TimelineView(.animation) { t in
            let time = t.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0..<6, id: \.self) { i in
                    let wobble = (sin(time * 7 + Double(i) * 1.1) + 1) / 2
                    Capsule().fill(color)
                        .frame(width: 3.5, height: 4 + 14 * max(0.15, min(1, level * 3)) * (0.4 + 0.6 * wobble))
                }
            }
            .frame(maxHeight: .infinity)
        }
    }
}

/// Notch's mark, alive: the D1 "Drop" (a white capsule, the notch, with a blue drop under it). Our own design.
struct Orb: View {
    let size: CGFloat
    let active: Bool
    /// Still marks (e.g. beside old messages) draw once and cost nothing.
    var still: Bool = false
    var body: some View {
        if still {
            DropMark(size: size, drop: 0, glow: 0.35)
        } else {
            DropMotion(size: size, active: active)
        }
    }
}

/// The mark is drawn once and only moved (the drop bobs as a transform). Redrawing a Canvas many times a second
/// made SwiftUI re-rasterise it on the GPU constantly: ~400 MB graphics-memory bursts every few seconds (measured).
struct DropMotion: View {
    let size: CGFloat
    let active: Bool
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        DropMark(size: size, drop: on ? (active ? 1 : 0.35) : 0, glow: active ? (on ? 0.9 : 0.5) : 0.4)
            .onAppear { start() }
            .onChange(of: active) { _, _ in start() }
    }
    private func start() {
        guard !reduceMotion else { on = false; return }
        on = false
        withAnimation(.easeInOut(duration: active ? 0.55 : 2.4).repeatForever(autoreverses: true)) { on = true }
    }
}

/// The D1 mark in a square of `size`: capsule 500×168 and drop r72 on the 1024 icon grid (assets/logo-source.html).
/// `drop` 0…1 moves the drop down a little (it "drips"); `glow` is the blue glow under it.
struct DropMark: View {
    let size: CGFloat
    var drop: CGFloat = 0
    var glow: Double = 0.4
    var body: some View {
        let k = size / 520                       // the mark (500 × 364 on the grid) fills the square with a margin
        VStack(spacing: 0) {
            Capsule()
                .fill(LinearGradient(colors: [.white, Color(red: 0.89, green: 0.90, blue: 0.93)], startPoint: .top, endPoint: .bottom))
                .frame(width: 500 * k, height: 168 * k)
            Circle()
                .fill(RadialGradient(colors: [Color(red: 0.50, green: 0.66, blue: 1.0), NotchStyle.brand, Color(red: 0.14, green: 0.35, blue: 0.84)],
                                     center: UnitPoint(x: 0.38, y: 0.3), startRadius: 0, endRadius: 115 * k))
                .frame(width: 144 * k, height: 144 * k)
                .shadow(color: NotchStyle.brand.opacity(glow), radius: 26 * k)
                .padding(.top, 52 * k)
                .offset(y: drop * 22 * k)
        }
        .frame(width: size, height: size)
    }
}

struct ThinkingDots: View {
    var body: some View {
        TimelineView(.animation) { t in
            let time = t.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { i in
                    Circle().fill(mint)
                        .frame(width: 6, height: 6)
                        .opacity(0.35 + 0.65 * (sin(time * 5 - Double(i) * 0.8) + 1) / 2)
                }
            }
        }
    }
}

struct StatusDot: View {
    let phase: Agent.Phase
    var body: some View {
        Circle().fill(color).frame(width: 8, height: 8)
            .shadow(color: color.opacity(0.8), radius: phase == .idle ? 0 : 5)
    }
    private var color: Color {
        switch phase {
        case .idle: return .white.opacity(0.35)
        case .listening: return NotchStyle.brand
        case .thinking: return .white.opacity(0.85)
        case .acting: return NotchStyle.brandLight
        }
    }
}

struct ApprovalView: View {
    let approval: PendingApproval
    let agent: Agent
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill").font(.system(size: 12)).foregroundStyle(.white)
                    .frame(width: 24, height: 24).background(Circle().fill(Color.white.opacity(0.12)))
                Text(approval.title).font(.notch(13, .semibold)).foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(approval.detail).font(.notch(12)).foregroundStyle(.white.opacity(0.6))
                .lineLimit(6).padding(.leading, 32)
            HStack(spacing: 8) {
                Spacer()
                Button { agent.resolveApproval(false) } label: { pill("Not now", primary: false) }
                    .buttonStyle(PressableStyle()).keyboardShortcut(.cancelAction)
                Button { agent.resolveApproval(true) } label: { pill("Allow", primary: true) }
                    .buttonStyle(PressableStyle()).keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.white.opacity(0.10)))
    }
}

func pill(_ text: String, primary: Bool) -> some View {
    Text(text)
        .font(.notch(13, .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 16).padding(.vertical, 7)
        .background(NotchCut().fill(primary ? AnyShapeStyle(NotchStyle.primaryFill) : AnyShapeStyle(Color.white.opacity(0.12))))
        .notchRim(NotchCut(), strong: primary)
        .contentShape(NotchCut())
}

struct ConsentView: View {
    let consent: PendingConsent
    let agent: Agent
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "eye").font(.system(size: 12)).foregroundStyle(.white)
                    .frame(width: 24, height: 24).background(Circle().fill(Color.white.opacity(0.12)))
                Text("Look at \(consent.appName)?").font(.notch(13, .semibold)).foregroundStyle(.white)
            }
            Text("One screenshot goes to Claude to answer you, then it's gone. Messages, mail and password apps are always blacked out.")
                .font(.notch(12)).foregroundStyle(.white.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 32)
            HStack(spacing: 8) {
                Button { agent.resolveConsent(.deny) } label: { pill("Don't", primary: false) }
                    .buttonStyle(PressableStyle()).keyboardShortcut(.cancelAction)
                Spacer()
                Button { agent.resolveConsent(.always) } label: { pill("Always for \(consent.appName)", primary: false) }
                    .buttonStyle(PressableStyle())
                Button { agent.resolveConsent(.once) } label: { pill("Allow once", primary: true) }
                    .buttonStyle(PressableStyle()).keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.white.opacity(0.10)))
    }
}

struct SettingsView: View {
    @ObservedObject var settings = AppSettings.shared
    @ObservedObject var center = ModuleCenter.shared
    var body: some View {
        Form {
            Picker("Use", selection: $settings.provider) {
                Text("My Claude subscription (Claude Code)").tag("subscription")
                Text("My Anthropic API key").tag("apikey")
            }
            if settings.provider == "apikey" {
                SecureField("Anthropic API key", text: $settings.anthropicKey)
            }
            Picker("Model", selection: $settings.model) {
                ForEach(AppSettings.models) { Text($0.label).tag($0.id) }
            }
            Picker("Effort", selection: $settings.effort) {
                Text("Low (fast)").tag("low"); Text("Medium").tag("medium"); Text("High").tag("high")
            }
            Toggle(isOn: $settings.smartModels) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Smart model choice")
                    Text("Haiku for quick jobs (timers, music), Sonnet for most help, your chosen model for hard thinking. Saves your plan's usage.")
                        .font(.notch(11)).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $settings.fastFirst) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Answer fast, then improve drawings")
                    Text("Quick answer in seconds; your chosen model then redraws graphics in more detail.")
                        .font(.notch(11)).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $settings.showTokenUse) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Show token use")
                    Text("A small line under each answer and finished task: tokens, cache share, ≈ cost, time.")
                        .font(.notch(11)).foregroundStyle(.secondary)
                }
            }
            TalkKeysSetting()
            Toggle("Large text", isOn: $settings.largeText)
            Toggle("Written answers on my screen", isOn: $settings.answersOnScreen)
            Toggle("Captions of what I say", isOn: $settings.captions)
            SoundModePicker()
            Toggle("Speak replies", isOn: $settings.speakReplies)
            VoicePicker()
            Toggle("Always show the buddy cursor", isOn: $settings.showBuddy)
            if settings.bypassApprovals {
                Toggle(isOn: .constant(false)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ask before looking at my screen")
                        Text("Off while Bypass mode is on").font(.notch(11)).foregroundStyle(.secondary)
                    }
                }.disabled(true)
            } else {
                Toggle("Ask before looking at my screen", isOn: $settings.askBeforeLooking)
            }
            Toggle(isOn: $settings.bypassApprovals) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bypass mode: just do it, don't ask")
                    Text("Clicks, typing and looking happen without the Allow card. Sending, paying, buying and deleting still ask. Private apps stay hidden. Esc stops me.")
                        .font(.notch(11)).foregroundStyle(.secondary)
                }
            }
            .tint(.orange)
            Toggle(isOn: $settings.useSharedMemory) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Use what my other agents remember")
                    Text(Memory.sources.isEmpty ? "None found yet: Claude Code, Hermes and OpenClaw are read when present."
                         : "Found: " + Memory.sources.joined(separator: ", ") + ". Read on this Mac; only a short summary is sent.")
                        .font(.notch(11)).foregroundStyle(.secondary)
                }
            }
            ImportSkillsToggle()
            Button("Forget apps I said \"Always\" to") { Privacy.forgetAllowedApps() }
            Section("Your other agents") { BringInSettingsRow() }
            Section("Apps agents can use") { ConnectorsSettings() }
            Section("Look") { GlassSetting() }
            Section("In the notch") { HoverOpensSetting(); NotchMomentsSettings() }
            Section("Usage (last 7 days)") { UsageHistoryView() }
            Section("Claude Code") { ClaudeApprovalsSettings(); TerminalAccessRow() }
            Section("Other agents") { AgentBridgeSettings() }
            Section("Faster clicks") { FastClicksSettings() }
            Section("On Home") {
                ForEach(ModuleCenter.shared.modules.map { ($0.id, $0.title, $0.symbol) }, id: \.0) { m in
                    Toggle(isOn: Binding(get: { !center.hidden.contains(m.0) },
                                         set: { center.setShown(m.0, $0) })) {
                        Label(m.1, systemImage: m.2)
                    }
                }
            }
            HStack {
                Button("Set up again…") { NotificationCenter.default.post(name: .init("NotchStartOnboarding"), object: nil) }
                Button("Grant permissions…") {
                    CGRequestScreenCaptureAccess()
                    let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                    AXIsProcessTrustedWithOptions(opts)
                    if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                        NSWorkspace.shared.open(u)
                    }
                }
                Spacer()
                Button("Check for updates") { Updater.shared.checkNow() }
                Button("Remove Notch…") { Task { await NotchUninstaller.run() } }
                Button("Quit Notch") { NSApp.terminate(nil) }
            }
            Text(settings.provider == "subscription"
                 ? "Uses the Claude Code login on this Mac. Usage counts against your Claude plan."
                 : "Your key is stored in the macOS Keychain and requests go straight to Anthropic.")
                .font(.notch(11)).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .environment(\.colorScheme, .dark)
    }
}

private struct ChatHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Every past conversation, newest first. Tap to reopen and continue; search; delete.
struct HistoryView: View {
    @ObservedObject var agent: Agent
    @ObservedObject var store = ChatStore.shared
    let opened: () -> Void
    @State private var query = ""
    @State private var confirmClear = false

    private var filtered: [SavedChat] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return store.chats }
        return store.chats.filter { c in c.title.lowercased().contains(q) || c.lines.contains { $0.text.lowercased().contains(q) } }
    }

    private var groups: [(String, [SavedChat])] {
        let cal = Calendar.current
        var order: [String] = []
        var map: [String: [SavedChat]] = [:]
        for c in filtered {
            let key = cal.isDateInToday(c.updated) ? "Today" : cal.isDateInYesterday(c.updated) ? "Yesterday"
                : c.updated > Date().addingTimeInterval(-7 * 86400) ? "This week" : "Earlier"
            if map[key] == nil { order.append(key) }
            map[key, default: []].append(c)
        }
        return order.map { ($0, map[$0]!) }
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                TextField("Search your chats", text: $query).textFieldStyle(.plain)
                    .font(.notch(13)).foregroundStyle(.white)
                if !store.chats.isEmpty {
                    Button(confirmClear ? "Delete all?" : "Clear all") {
                        if confirmClear { store.deleteAll(); confirmClear = false } else { confirmClear = true }
                    }
                    .buttonStyle(.plain).font(.notch(11, .medium))
                    .foregroundStyle(confirmClear ? .red : .white.opacity(0.5))
                }
            }
            .padding(.horizontal, 12).frame(height: 34)
            .background(NotchCut().fill(Color.white.opacity(0.07)))
            .padding(.horizontal, 16)

            if filtered.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "bubble.left.and.bubble.right").font(.system(size: 22)).foregroundStyle(.white.opacity(0.3))
                    Text(store.chats.isEmpty ? "Your chats will appear here." : "No chats match.")
                        .font(.notch(13)).foregroundStyle(.white.opacity(0.6))
                    Text("They're kept only on this Mac.").font(.notch(11)).foregroundStyle(.white.opacity(0.6))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 4, pinnedViews: []) {
                        ForEach(groups, id: \.0) { g in
                            Text(g.0.uppercased()).font(.notch(10.5, .semibold)).kerning(0.6)
                                .foregroundStyle(.white.opacity(0.6))
                                .padding(.horizontal, 6).padding(.top, 8).padding(.bottom, 2)
                            ForEach(g.1) { c in row(c) }
                        }
                    }
                    .padding(.horizontal, 12).padding(.bottom, 16)
                }
            }
        }
    }

    static func when(_ d: Date) -> String {
        let cal = Calendar.current
        let time = d.formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(d) { return time }
        if cal.isDateInYesterday(d) { return "Yesterday \(time)" }
        if d > Date().addingTimeInterval(-6 * 86400) { return d.formatted(.dateTime.weekday(.wide)) }
        return d.formatted(.dateTime.day().month(.abbreviated))
    }

    private func row(_ c: SavedChat) -> some View {
        let current = c.id == agent.chatID
        return Button { agent.open(c); opened() } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(c.title).font(.notch(13.5, .semibold)).foregroundStyle(.white).lineLimit(1)
                    Text(c.preview).font(.notch(12)).foregroundStyle(.white.opacity(0.55)).lineLimit(2)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 6) {
                    Text(Self.when(c.updated)).font(.notch(11)).foregroundStyle(.white.opacity(0.6))
                    if current {
                        Text("Open").font(.notch(10, .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 1).background(NotchCut().fill(mint))
                    }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(current ? 0.10 : 0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .contextMenu {
            Button("Open") { agent.open(c); opened() }
            Button("Delete", role: .destructive) { store.delete(c.id) }
        }
    }
}

private struct HomeHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct ComposerHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The permission pill: one line of what, one line of detail, two answers with their keys.
struct AskPill: View {
    @ObservedObject var agent: Agent

    var body: some View {
        if agent.accessAsk != nil { accessBody } else { mainBody }
    }

    /// The app Notch is about to work in (the frontmost one that isn't Notch).
    private var targetApp: String {
        let app = NSWorkspace.shared.frontmostApplication
        guard let app, app.bundleIdentifier != Bundle.main.bundleIdentifier, let n = app.localizedName else { return "this app" }
        return n
    }

    /// "Let me click and type in <App>?" — asked the first time it's needed, never during setup.
    private var accessBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 11) {
                Image(systemName: "hand.point.up.left.fill")
                    .font(.notch(13, .semibold)).foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(mint))
                VStack(alignment: .leading, spacing: 2) {
                    Text(agent.accessWaiting ? "Add Notch in Settings, then come back" : "Let me click and type in \(targetApp)?")
                        .font(.notch(14, .semibold)).foregroundStyle(.white).lineLimit(1)
                    Text(agent.accessWaiting
                         ? (PermissionHelper.plusOnly ? "Click +, choose Notch, pick Choose Apps, add \(targetApp), Ask First. I'll carry on."
                                                      : "\(PermissionHelper.Kind.accessibility.listName) → turn on Notch. I'll carry on.")
                         : "macOS shows a strong warning: that's its standard message. I only act when you ask.")
                        .font(.notch(12)).foregroundStyle(.white.opacity(0.6)).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Spacer()
                Button { agent.declineAccessibility() } label: { keyPill("Just show me", key: "esc", primary: false) }
                    .buttonStyle(PressableStyle()).keyboardShortcut(.cancelAction)
                Button { agent.openAccessibilitySettings() } label: {
                    keyPill(agent.accessWaiting ? "Waiting…" : "Continue", key: agent.accessWaiting ? nil : "⏎", primary: true)
                }
                .buttonStyle(PressableStyle()).keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 18).padding(.top, 34).padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var mainBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 11) {
                Image(systemName: agent.consent != nil ? "eye.fill" : "cursorarrow.click.2")
                    .font(.notch(13, .semibold)).foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(mint))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.notch(14, .semibold)).foregroundStyle(.white).lineLimit(1)
                    Text(detail).font(.notch(12)).foregroundStyle(.white.opacity(0.6)).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                if let c = agent.consent {
                    Button { agent.resolveConsent(.always) } label: { keyPill("Always", key: nil, primary: false) }
                        .buttonStyle(PressableStyle()).help("Always allow looking at \(c.appName)")
                    Spacer()
                    Button { agent.resolveConsent(.deny) } label: { keyPill("Don't", key: "esc", primary: false) }
                        .buttonStyle(PressableStyle()).keyboardShortcut(.cancelAction)
                    Button { agent.resolveConsent(.once) } label: { keyPill("Allow this session", key: "⏎", primary: true) }
                        .buttonStyle(PressableStyle()).keyboardShortcut(.defaultAction)
                } else {
                    if let ex = agent.approval?.expires {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            Text("asks again later, \(max(0, Int(ex.timeIntervalSince(ctx.date).rounded())))s")
                                .font(.notch(11, .medium)).foregroundStyle(.white.opacity(0.4)).monospacedDigit()
                        }
                    }
                    Spacer()
                    Button { agent.resolveApproval(false) } label: { keyPill("Not now", key: "esc", primary: false) }
                        .buttonStyle(PressableStyle()).keyboardShortcut(.cancelAction)
                    Button { agent.resolveApproval(true) } label: { keyPill("Do it", key: "⏎", primary: true) }
                        .buttonStyle(PressableStyle()).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(.horizontal, 18).padding(.top, 34).padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var title: String {
        if let c = agent.consent { return "Look at \(c.appName)?" }
        return agent.approval?.title ?? "Do this?"
    }

    private var detail: String {
        if agent.consent != nil { return "Screenshots aren't kept. Messages, Mail and password apps stay hidden." }
        let steps = (agent.approval?.detail ?? "").split(separator: "\n").map { String($0) }
        guard let first = steps.first else { return "" }
        let clean = first.replacingOccurrences(of: #"^\d+\.\s*"#, with: "", options: .regularExpression)
        return steps.count > 1 ? "\(clean), +\(steps.count - 1) more" : clean
    }

    private func keyPill(_ text: String, key: String?, primary: Bool) -> some View {
        HStack(spacing: 6) {
            Text(text).font(.notch(13, .semibold))
            if let key {
                Text(key).font(.notch(10.5, .semibold))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.white.opacity(primary ? 0.2 : 0.12)))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14).frame(height: 30)
        .background(NotchCut().fill(primary ? AnyShapeStyle(NotchStyle.primaryFill) : AnyShapeStyle(Color.white.opacity(0.12))))
        .notchRim(NotchCut(), strong: primary)
        .contentShape(NotchCut())
    }
}

/// Blur + fade + slight scale toward the top, as one "soft focus" amount (0 = sharp and full size).
struct SoftFocus: ViewModifier {
    var amount: CGFloat
    var scale: CGFloat = 0.96
    func body(content: Content) -> some View {
        content
            .blur(radius: amount * 5)
            .opacity(1 - amount)
            .scaleEffect(1 - (1 - scale) * amount, anchor: .top)
    }
}

/// Pick Notch's voice (natural neural/Siri voices only) and hear it.
struct VoicePicker: View {
    @State private var chosen = UserDefaults.standard.string(forKey: "voiceID") ?? (Narrator.bestVoices.first?.identifier ?? "")
    private let narrator = Narrator()
    var body: some View {
        let voices = Narrator.bestVoices
        HStack {
            Picker("Voice", selection: $chosen) {
                ForEach(voices, id: \.identifier) { v in
                    Text("\(v.name.replacingOccurrences(of: " (Premium)", with: "")), \(v.language)\(v.identifier.contains("siri") ? ", Siri" : v.quality == .premium || v.identifier.contains("neural") ? ", natural" : "")")
                        .tag(v.identifier)
                }
            }
            .onChange(of: chosen) { _, id in
                UserDefaults.standard.set(id, forKey: "voiceID")
                if let v = AVSpeechSynthesisVoice(identifier: id) { narrator.preview(v) }
            }
            Button("Play") { if let v = AVSpeechSynthesisVoice(identifier: chosen) { narrator.preview(v) } }
        }
        if voices.count < 3 {
            Text("More natural voices: System Settings → Accessibility → Spoken Content → System voice → Manage Voices.")
                .font(.notch(11)).foregroundStyle(.secondary)
        }
    }
}

/// The full written answer as a card: headings, numbered steps, bullets, bold key terms (Apple style: no colour on text).
struct RichAnswer: View {
    let text: String
    var k: CGFloat = 1
    var boxed = true          // false on the on-screen answer sheet, which is its own panel
    static func looksRich(_ t: String) -> Bool {
        t.contains("\n- ") || t.contains("\n1. ") || t.hasPrefix("## ") || t.contains("\n## ") || t.hasPrefix("1. ")
    }
    private static let mint = NotchStyle.mint
    private func inline(_ s: String) -> Text {
        var a = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
        for run in a.runs where run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
            a[run.range].foregroundColor = .white          // bold stays bold, never coloured (colour is for state only)
        }
        return Text(a)
    }
    var body: some View {
        let rows = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        VStack(alignment: .leading, spacing: 7 * k) {
            ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                if r.hasPrefix("## ") || r.hasPrefix("### ") {
                    inline(String(r.drop(while: { $0 == "#" }).dropFirst()))
                        .font(.system(size: 15 * k, weight: .semibold)).foregroundStyle(.white)
                        .padding(.top, boxed || i == 0 ? 2 : 10).padding(.bottom, 2)
                        .padding(.trailing, !boxed && i == 0 ? 64 : 0)       // room for pin and ×
                } else if let m = r.range(of: #"^\d+[.)] "#, options: .regularExpression) {
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Text(r[m].trimmingCharacters(in: CharacterSet(charactersIn: ". )")) + ".")
                            .font(.system(size: 13 * k).monospacedDigit()).foregroundStyle(.white.opacity(0.5))
                            .frame(minWidth: 16 * k, alignment: .trailing)
                        inline(String(r[m.upperBound...])).font(.system(size: 13 * k)).foregroundStyle(.white.opacity(0.93))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if r.hasPrefix("- ") || r.hasPrefix("• ") || r.hasPrefix("* ") {
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Circle().fill(.white.opacity(0.45)).frame(width: 5, height: 5).offset(y: -2)
                        inline(String(r.dropFirst(2))).font(.system(size: 13 * k)).foregroundStyle(.white.opacity(0.9))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, 6)
                } else {
                    inline(r).font(.system(size: 13 * k)).lineSpacing(3).foregroundStyle(.white.opacity(0.95))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .textSelection(.enabled)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(boxed ? 0.06 : 0)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white.opacity(boxed ? 0.08 : 0), lineWidth: 0.5))
    }
}

// MARK: - Island state strip: one clear word, one moving sign, one colour per state (our palette).

enum IslandTone: Equatable {
    case listening, thinking, acting, speaking, reading
    var color: Color {
        switch self {
        // one blue family: no violet (system audio recording) or orange (mic dot) beside the notch
        case .listening: return NotchStyle.brand
        case .thinking: return .white.opacity(0.85)
        case .acting: return NotchStyle.brand
        case .speaking: return NotchStyle.brandLight
        case .reading: return NotchStyle.brand
        }
    }
    var word: String {
        switch self {
        case .listening: return "Listening"
        case .thinking: return "Thinking"
        case .acting: return "Working"
        case .speaking: return "Explaining"
        case .reading: return "Reading with you"
        }
    }
    /// The SF Symbol that animates beside the word (Apple's own variable-colour motion, like Live Activities).
    var symbol: String {
        switch self {
        case .listening: return "waveform"
        case .thinking: return "ellipsis"
        case .acting: return "ellipsis"
        case .speaking: return "speaker.wave.2.fill"
        case .reading: return "book.fill"
        }
    }
}

/// The state's SF Symbol in its system colour, animated with variable colour (still when Reduce Motion is on).
struct ToneSymbol: View {
    let tone: IslandTone
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        // one orb that changes how it moves (NotchOrb.swift), instead of a different symbol per state
        NotchOrb(mode: tone == .thinking ? .thinking : tone == .acting ? .working : tone == .listening ? .listening : .speaking,
                 level: tone == .listening ? 0.55 : 0, size: 18)
            .frame(width: 28, height: 22)
            .accessibilityHidden(true)
    }
}

/// A soft wash of the state's colour rising from the right edge of the island.
struct StateGlow: View {
    let tone: IslandTone
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            let breathe = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.5 : (sin(t * 1.8) + 1) / 2
            GeometryReader { g in
                RadialGradient(colors: [tone.color.opacity(0.42 + 0.18 * breathe), tone.color.opacity(0.0)],
                               center: UnitPoint(x: 1.02, y: 0.5), startRadius: 0, endRadius: min(170, g.size.width * 0.42))
                    .blendMode(.plusLighter)
            }
        }
        .allowsHitTesting(false)
        .animation(.smooth(duration: 0.4), value: tone)
    }
}

/// The moving sign for each state: rising bars (listening/speaking), travelling dots (thinking/working).
struct StateIndicator: View {
    let tone: IslandTone
    var body: some View {
        TimelineView(.animation) { tl in
            let t = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : tl.date.timeIntervalSinceReferenceDate
            switch tone {
            case .speaking, .listening, .reading:
                HStack(spacing: 3) {
                    ForEach(0..<4, id: \.self) { i in
                        let v = (sin(t * 8 + Double(i) * 1.3) + sin(t * 3.1 + Double(i))) / 4 + 0.5
                        Capsule().fill(tone.color).frame(width: 3, height: 4 + 11 * v)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            case .thinking, .acting:
                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { i in
                        let v = (sin(t * 4.5 - Double(i) * 0.9) + 1) / 2
                        Circle().fill(tone.color).frame(width: 5.5, height: 5.5)
                            .opacity(0.3 + 0.7 * v).offset(y: -2 * v)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            }
        }
    }
}

// MARK: - Notch's ink motif: the pen acts out what it's doing (our identity: a teacher with pen and paper).

/// A short mint ink stroke beside the state word, drawn in tapered ink:
/// listening = the ink squiggles with your voice; thinking = the nib dots ink; explaining = an underline writes
/// itself; working = an ink arrow draws towards the task.
struct InkMotif: View {
    let tone: IslandTone
    var level: CGFloat = 0
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 40.0)) { tl in
            let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let t = still ? 0.6 : tl.date.timeIntervalSinceReferenceDate
            GeometryReader { g in
                let w = g.size.width, h = g.size.height, mid = h / 2
                switch tone {
                case .listening, .reading:
                    let amp = (tone == .reading ? 0.25 : max(0.18, min(1, level * 3))) * h * 0.42
                    FreehandShape(source: Path { p in
                        for i in 0...40 {
                            let x = CGFloat(i) / 40 * w
                            let y = mid + sin(Double(i) * 0.75 + t * 9) * amp * (0.55 + 0.45 * sin(Double(i) * 0.31 + t * 2.3))
                            if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                        }
                    }, size: 2.6, thinning: 0.5).fill(mint)
                case .thinking:
                    // the nib taps down dots of ink, one after another, then lifts them away
                    let phase = (t * 1.6).truncatingRemainder(dividingBy: 4)
                    ForEach(0..<4, id: \.self) { i in
                        let on = phase > Double(i) * 0.7
                        Circle().fill(mint)
                            .frame(width: 6, height: 6)
                            .scaleEffect(on ? 1 : 0.2).opacity(on ? 1 : 0)
                            .position(x: w * (0.18 + 0.21 * CGFloat(i)), y: mid + (i % 2 == 0 ? 2 : -2))
                            .animation(.spring(duration: 0.3, bounce: 0.5), value: on)
                    }
                case .speaking:
                    let k = CGFloat((t * 0.7).truncatingRemainder(dividingBy: 1.3) / 1.0)
                    FreehandShape(source: Path { p in
                        p.move(to: CGPoint(x: 2, y: mid + 3))
                        p.addCurve(to: CGPoint(x: w - 2, y: mid + 1), control1: CGPoint(x: w * 0.35, y: mid - 4), control2: CGPoint(x: w * 0.65, y: mid + 7))
                    }, progress: min(1, max(0.02, k)), size: 3, thinning: 0.45).fill(mint)
                case .acting:
                    let k = CGFloat((t * 0.9).truncatingRemainder(dividingBy: 1.4) / 1.0)
                    let p0 = Path { p in
                        p.move(to: CGPoint(x: 2, y: mid + 4))
                        p.addCurve(to: CGPoint(x: w - 8, y: mid - 2), control1: CGPoint(x: w * 0.4, y: mid + 9), control2: CGPoint(x: w * 0.7, y: mid - 7))
                    }
                    FreehandShape(source: p0, progress: min(1, max(0.02, k)), size: 2.8, thinning: 0.4).fill(mint)
                    if k > 1 {
                        FreehandShape(source: Path { p in
                            p.move(to: CGPoint(x: w - 15, y: mid - 8)); p.addLine(to: CGPoint(x: w - 7, y: mid - 2)); p.addLine(to: CGPoint(x: w - 16, y: mid + 3))
                        }, size: 2.6, thinning: 0.3, taperStart: 0.1, taperEnd: 0.2).fill(mint)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// A hand-drawn ink underline (for the greeting).
struct InkUnderline: View {
    @State private var on = false
    var body: some View {
        GeometryReader { g in
            FreehandShape(source: Path { p in
                p.move(to: CGPoint(x: 2, y: g.size.height * 0.6))
                p.addCurve(to: CGPoint(x: g.size.width - 2, y: g.size.height * 0.4),
                           control1: CGPoint(x: g.size.width * 0.3, y: g.size.height * 0.95), control2: CGPoint(x: g.size.width * 0.7, y: g.size.height * 0.1))
            }, progress: on ? 1 : 0.02, size: 3, thinning: 0.5)
            .fill(Color(red: 0.24, green: 0.72, blue: 0.53))
            .animation(.easeOut(duration: 0.7).delay(0.15), value: on)
        }
        .onAppear { on = true }
    }
}

// MARK: - Home hierarchy

enum HomeSection: CaseIterable {
    case now, today, kept
    static func of(_ id: String) -> HomeSection {
        switch id {
        case "agents", "codesessions", "timers", "focus", "nowplaying", "places": return .now
        case "calendar", "reminders", "routines", "review", "weather", "timetracking", "usage": return .today
        case "lessons": return .kept
        default: return .kept
        }
    }
    var title: String {
        switch self {
        case .now: return "Now"
        case .today: return "Today"
        case .kept: return "Kept for you"
        }
    }
    var symbol: String {
        switch self {
        case .now: return "dot.radiowaves.left.and.right"
        case .today: return "sun.max"
        case .kept: return "tray"
        }
    }
}

/// Section title: a small mint ink mark, the word in the hand, and a faint rule (the notebook again).
struct HomeSectionHeader: View {
    let section: HomeSection
    var detail: String? = nil
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: section.symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
            Text(section.title).font(.notch(11, .semibold)).foregroundStyle(.white.opacity(0.6))
            if let detail { Text(detail).font(.notch(11.5, .medium)).foregroundStyle(.white.opacity(0.4)) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
    }
}

// MARK: - The island's surface: black where it meets the real notch, Liquid Glass where it opens out

/// Closed and status states are pure black (they continue the camera housing). Opened states (panel, peek,
/// notification, question) flow out of a black band at the top into Apple's Liquid Glass below, so the island
/// still grows from the notch but the open part feels like macOS 26.
struct IslandBackground<S: Shape>: View {
    let shape: S
    let glass: Bool
    var body: some View {
        if glass {
            ZStack(alignment: .top) {
                Color.clear.notchGlass(shape, tint: Color.black.opacity(0.72))   // dark enough to read over busy apps
                // only the camera housing stays black: a notch-sized shape at the top centre, softly blended
                // into the glass (a full-width black band read as a dark smear across the panel)
                let hw = NotchMetrics.hardware
                IslandShape(top: 6, bottom: hw.height / 2).fill(Color.black)
                    .frame(width: hw.width + 8, height: hw.height)
                    .blur(radius: 3)
                    .clipShape(shape)
            }
        } else {
            shape.fill(Color.black)
        }
    }
}

// MARK: - Glance: what you'd want to know at a look, without opening anything

/// The hover glance: a small dashboard that drops out of the notch. Four cards in a row (what's playing, a focus
/// timer, the weather, a clock with the next event) and, when something is running, one slim line of live items.
/// Each card does its one job in place (play/pause, start focus); a click anywhere else opens Notch.
struct GlanceView: View {
    @ObservedObject var center = ModuleCenter.shared
    static let width: CGFloat = 780
    static let cardHeight: CGFloat = 132
    static func height(live: Bool) -> CGFloat { 34 + cardHeight + (live ? 34 : 14) }
    /// true when the glance shows the live row (sizes the island before the view exists)
    static var hasLiveRow: Bool {
        ModuleCenter.shared.visibleModules.contains { $0.livePriority > 0 && !["calendar", "nowplaying", "focus"].contains($0.id) }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            VStack(spacing: 10) {
                GeometryReader { geo in
                    // the music card gets 1.75 shares of the row, the others one each
                    let unit = (geo.size.width - 30) / 4.75
                    HStack(spacing: 10) {
                        GlanceMusicCard(music: module(NowPlayingModule.self)).frame(width: unit * 1.75)
                        GlanceFocusCard(focus: module(FocusModule.self), now: tl.date).frame(width: unit)
                        GlanceWeatherCard(weather: module(WeatherModule.self)).frame(width: unit)
                        GlanceClockCard(now: tl.date, next: nextEvent).frame(width: unit)
                    }
                }
                .frame(height: Self.cardHeight)
                if !liveModules.isEmpty {
                    HStack(spacing: 16) {
                        ForEach(liveModules.prefix(3), id: \.id) { m in
                            HStack(spacing: 6) {
                                m.compactLeading; m.compactTrailing
                                Text(m.glanceLine ?? m.title).font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                            }
                            .padding(.horizontal, 9).frame(height: 24)
                            .background(Capsule().fill(Color.white.opacity(0.085)))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.07), lineWidth: 0.5))
                        }
                        Spacer(minLength: 0)
                        Text("Click to open").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.35))
                    }
                    .padding(.horizontal, 6)
                }
            }
            .padding(.horizontal, 18).padding(.top, 34).padding(.bottom, 12)
            .accessibilityHint("Click to open Notch")
        }
    }
    private func module<T>(_ t: T.Type) -> T? { center.modules.first { $0 is T } as? T }
    private var nextEvent: CalEvent? { module(CalendarModule.self)?.upcoming.first }
    private var liveModules: [any NotchModule] {
        center.visibleModules.filter { $0.livePriority > 0 && !["calendar", "nowplaying", "focus"].contains($0.id) }
            .sorted { $0.livePriority > $1.livePriority }
    }
    static func when(_ e: CalEvent, now: Date) -> String {
        if e.start <= now { return "Now, ends \(e.end.formatted(date: .omitted, time: .shortened))" }
        let m = Int(e.start.timeIntervalSince(now) / 60)
        return m < 60 ? "In \(m) min" : e.start.formatted(date: .omitted, time: .shortened)
    }
}

// Glance cards: the card look (fill, hairline, staggered entrance, album-colour progress, light big numerals,
// red weekday, timer ring) follows Glance for Mac by Aryan Subhash (MIT, github.com/glanceformac/glance).
// See THIRD-PARTY-NOTICES.md.
private enum GlanceLook {
    static let card = Color.white.opacity(0.085)
    static let stroke = Color.white.opacity(0.07)
    static let secondary = Color.white.opacity(0.55)
    static let tertiary = Color.white.opacity(0.3)
    static let accent = Color(nsColor: .systemBlue)
    static let red = Color(red: 1, green: 0.32, blue: 0.3)
}

/// The shared look of a glance card: a faint fill and a hairline; the cards rise in one after another.
private struct GlanceCard<Content: View>: View {
    var index = 0
    @ViewBuilder var content: Content
    @State private var appeared = false
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(GlanceLook.card.opacity(hover ? 1.5 : 1)))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(GlanceLook.stroke, lineWidth: 0.5))
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : 10)
            .scaleEffect(appeared ? 1 : 0.96, anchor: .top)
            .onAppear {
                guard !reduceMotion else { appeared = true; return }
                withAnimation(.spring(response: 0.42, dampingFraction: 0.78).delay(0.06 + Double(index) * 0.035)) { appeared = true }
            }
            .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
    }
}

private struct GlancePress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.86 : 1)
            .animation(.spring(response: 0.2, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

private extension NSImage {
    /// The artwork's average colour, lifted so it reads on black.
    var glanceAccent: Color {
        var px = [UInt8](repeating: 0, count: 4)
        guard let cg = cgImage(forProposedRect: nil, context: nil, hints: nil),
              let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .white }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        NSColor(red: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(nsColor: NSColor(hue: h, saturation: min(s * 1.2, 0.85), brightness: max(b, 0.8), alpha: 1))
    }
}

private struct GlanceMusicCard: View {
    let music: NowPlayingModule?
    var body: some View {
        GlanceCard(index: 0) {
            let m = music
            let has = m?.hasTrack ?? false
            let art = has ? m?.artwork : m?.lastArtwork
            let title = has ? (m?.trackTitle ?? "") : (m?.lastTitle ?? "")
            let artist = has ? (m?.artist ?? "") : (m?.lastArtist ?? "")
            let tint = art?.glanceAccent ?? .white
            HStack(spacing: 12) {
                Group {
                    if let art { Image(nsImage: art).resizable().interpolation(.high).aspectRatio(contentMode: .fill) }
                    else {
                        ZStack {
                            LinearGradient(colors: [Color(white: 0.3), Color(white: 0.16)], startPoint: .topLeading, endPoint: .bottomTrailing)
                            Image(systemName: "music.note").font(.system(size: 34, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                        }
                    }
                }
                .frame(width: 84, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: art == nil ? .black.opacity(0.3) : tint.opacity(0.45), radius: art == nil ? 6 : 12, y: 3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title.isEmpty ? "Nothing playing" : title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    Text(has ? artist : (title.isEmpty ? "Play something" : "Last played")).font(.system(size: 11)).foregroundStyle(GlanceLook.secondary).lineLimit(1)
                    Spacer(minLength: 4)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(GlanceLook.tertiary.opacity(0.6))
                            Capsule().fill(art == nil ? Color.white.opacity(0.85) : tint).frame(width: g.size.width * (has ? 0.35 : 0))
                        }
                    }.frame(height: 3)
                    Spacer(minLength: 6)
                    HStack(spacing: 0) {
                        control("backward.fill", 13) { m?.previous() }
                        Spacer(minLength: 0)
                        Button { m?.playPause() } label: {
                            Image(systemName: (m?.isPlaying ?? false) ? "pause.fill" : "play.fill").font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.black).frame(width: 34, height: 34).background(Circle().fill(.white))
                                .contentTransition(.symbolEffect(.replace))
                        }.buttonStyle(GlancePress()).help((m?.isPlaying ?? false) ? "Pause" : "Play")
                        Spacer(minLength: 0)
                        control("forward.fill", 13) { m?.next() }
                    }
                    .padding(.horizontal, 4).disabled(!has).opacity(has ? 1 : 0.4)
                }
                .frame(maxHeight: .infinity)
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Now playing")
    }
    private func control(_ s: String, _ size: CGFloat, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: s).font(.system(size: size)).foregroundStyle(.white).frame(width: 30, height: 26).contentShape(Rectangle())
        }.buttonStyle(GlancePress())
    }
}

private struct GlanceFocusCard: View {
    let focus: FocusModule?
    let now: Date
    var body: some View {
        GlanceCard(index: 1) {
            VStack(spacing: 6) {
                ZStack {
                    Circle().stroke(GlanceLook.tertiary.opacity(0.5), lineWidth: 3)
                    Circle().trim(from: 0, to: progress)
                        .stroke(focus?.current?.phase == .rest ? Color.orange : GlanceLook.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90)).animation(.linear(duration: 1), value: progress)
                    Text(timeText).font(.system(size: 14, weight: .medium).monospacedDigit()).foregroundStyle(.white)
                        .contentTransition(.numericText(countsDown: true))
                }
                .frame(width: 66, height: 66)
                HStack(spacing: 8) {
                    Button { toggle() } label: {
                        Image(systemName: running ? "pause.fill" : "play.fill").font(.system(size: 11)).foregroundStyle(.white)
                            .frame(width: 26, height: 20).background(Capsule().fill(GlanceLook.accent))
                    }.buttonStyle(GlancePress()).help(running ? "Pause" : "Start 25 minutes of focus")
                    Button { focus?.stop() } label: {
                        Image(systemName: "arrow.counterclockwise").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 24, height: 20).background(Capsule().fill(GlanceLook.card))
                    }.buttonStyle(GlancePress()).help("Reset")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Focus timer, \(timeText)")
    }
    private var running: Bool { focus?.current != nil && focus?.current?.paused == nil }
    private var progress: Double { focus?.current.map { focus?.progress($0) ?? 0 } ?? 0 }
    private func toggle() {
        guard let f = focus else { return }
        if f.current == nil { f.begin(.focus, minutes: 25, label: "") } else { f.togglePause() }
    }
    private var timeText: String {
        guard let f = focus, let s = f.current else { return "25:00" }
        let r = Int(f.remaining(s).rounded(.up))
        return String(format: "%d:%02d", r / 60, r % 60)
    }
}

private struct GlanceWeatherCard: View {
    let weather: WeatherModule?
    var body: some View {
        GlanceCard(index: 2) {
            let w = weather?.glanceInfo
            HStack(alignment: .top) {
                Text(w.map { $0.city.isEmpty ? "Weather" : $0.city } ?? "Weather").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Spacer(minLength: 2)
                Image(systemName: w?.symbol ?? "cloud.sun.fill").symbolRenderingMode(.multicolor).font(.system(size: 16))
            }
            Spacer(minLength: 0)
            if let w {
                Text(w.temp).font(.system(size: 36, weight: .light)).foregroundStyle(.white).contentTransition(.numericText())
                Text(w.words).font(.system(size: 11)).foregroundStyle(GlanceLook.secondary).lineLimit(1)
                Text(w.range.replacingOccurrences(of: "H ", with: "H:").replacingOccurrences(of: "L ", with: "L:"))
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(GlanceLook.secondary)
            } else {
                Text(weather?.glanceNeedsSetup == true ? "Allow location in Settings" : "Loading…").font(.system(size: 11)).foregroundStyle(GlanceLook.secondary)
                Spacer(minLength: 0)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct GlanceClockCard: View {
    let now: Date
    let next: CalEvent?
    var body: some View {
        GlanceCard(index: 3) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(now.formatted(.dateTime.weekday(.wide)).uppercased()).font(.system(size: 10, weight: .bold)).foregroundStyle(GlanceLook.red)
                    Text(now.formatted(.dateTime.day())).font(.system(size: 32, weight: .light)).foregroundStyle(.white)
                }
                Spacer(minLength: 4)
                AnalogClock(date: now).frame(width: 46, height: 46)
            }
            Spacer(minLength: 0)
            if let ev = next {
                HStack(alignment: .top, spacing: 5) {
                    RoundedRectangle(cornerRadius: 1).fill(ev.color).frame(width: 3, height: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(ev.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                        Text(GlanceView.when(ev, now: now)).font(.system(size: 10)).foregroundStyle(GlanceLook.secondary).lineLimit(1)
                    }
                }
            } else {
                Text("No more events").font(.system(size: 11)).foregroundStyle(GlanceLook.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A plain analog face: hour ticks, hour and minute hands, a thin blue second hand.
struct AnalogClock: View {
    let date: Date
    var body: some View {
        Canvas { ctx, size in
            let r = min(size.width, size.height) / 2, c = CGPoint(x: size.width / 2, y: size.height / 2)
            ctx.fill(Path(ellipseIn: CGRect(x: 0, y: 0, width: r * 2, height: r * 2)), with: .color(.white.opacity(0.09)))
            for i in 0..<12 {
                let a = Double(i) / 12 * 2 * .pi
                var p = Path()
                p.move(to: CGPoint(x: c.x + sin(a) * r * 0.78, y: c.y - cos(a) * r * 0.78))
                p.addLine(to: CGPoint(x: c.x + sin(a) * r * 0.9, y: c.y - cos(a) * r * 0.9))
                ctx.stroke(p, with: .color(.white.opacity(i % 3 == 0 ? 0.7 : 0.3)), lineWidth: i % 3 == 0 ? 1.6 : 1)
            }
            let cal = Calendar.current
            let h = Double(cal.component(.hour, from: date) % 12), m = Double(cal.component(.minute, from: date)), s = Double(cal.component(.second, from: date))
            func hand(_ frac: Double, _ len: CGFloat, _ w: CGFloat, _ col: Color) {
                let a = frac * 2 * .pi
                var p = Path(); p.move(to: c); p.addLine(to: CGPoint(x: c.x + sin(a) * r * len, y: c.y - cos(a) * r * len))
                ctx.stroke(p, with: .color(col), style: StrokeStyle(lineWidth: w, lineCap: .round))
            }
            hand((h + m / 60) / 12, 0.5, 3, .white)
            hand((m + s / 60) / 60, 0.72, 2, .white)
            hand(s / 60, 0.8, 1, Color(red: 0.36, green: 0.56, blue: 1))
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - 2.5, y: c.y - 2.5, width: 5, height: 5)), with: .color(.white))
        }
        .accessibilityHidden(true)
    }
}

/// A soft blue light traced along the notch's edge while Notch listens (steady) or thinks (it slowly travels round).
struct EdgeGlow: View {
    let shape: IslandShape
    let thinking: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !thinking || reduceMotion)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            let blue = Color(red: 0.30, green: 0.52, blue: 1)
            let fill: AnyShapeStyle = thinking && !reduceMotion
                ? AnyShapeStyle(AngularGradient(colors: [blue, blue.opacity(0.15), Color(red: 0.55, green: 0.75, blue: 1), blue.opacity(0.15), blue],
                                                center: .center, angle: .degrees(t.truncatingRemainder(dividingBy: 3) / 3 * 360)))
                : AnyShapeStyle(blue)
            ZStack {
                shape.stroke(fill, lineWidth: 4).blur(radius: 6).opacity(0.7)
                shape.stroke(fill, lineWidth: 1.2).opacity(0.9)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}


/// A small interactive glass control (chips, header buttons): real Liquid Glass when it's on,
/// otherwise a quiet fill with an inset hairline that never gets clipped.
struct GlassControlBackground<S: InsettableShape>: View {
    let shape: S
    var body: some View {
        if Glass.on {
            Color.clear.notchGlass(shape, interactive: true).notchRim(shape)
        } else {
            shape.fill(Color.white.opacity(0.10))
                .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom), lineWidth: 0.75))
        }
    }
}

/// Settings › Sounds: Off, Subtle, Full, with a one-line description and a preview on change.
struct SoundModePicker: View {
    @State private var mode = Sounds.mode
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Sounds", selection: $mode) {
                ForEach(SoundMode.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: mode) { _, m in Sounds.mode = m; Sounds.preview(m) }
            Text(mode.help).font(.notch(11)).foregroundStyle(.secondary)
        }
    }
}
