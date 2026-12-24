//
//  TypewriterModule.swift
//  A quiet writing desk that drops from the notch: one sheet of paper, a typewriter face, a desk lamp, and
//  key sounds made on the fly (no sound files). Distraction-free: no formatting, no toolbar to fiddle with.
//    • Three papers: Ivory, Kraft, Night. The lamp throws a warm pool of light across the sheet (on/off).
//    • Typewriter scrolling: the line being typed stays at the same height, the paper moves up.
//    • Sounds: a key strike (slightly different every time), a heavier space bar, a carriage return with a bell.
//      Synthesised in code; off when the Mac's sound mode for Notch is Off, or with the speaker button.
//    • Sheets save as you type, on this Mac only: ~/Library/Application Support/Notch/typewriter/*.txt
//  Open with "typewriter" (voice or text), from its Home card, or ⌘N inside for a new sheet. Esc closes.
//  Our own design.
//

import AppKit
@preconcurrency import AVFoundation
import SwiftUI

// MARK: - module

@MainActor
final class TypewriterModule: NotchModule {
    let id = "typewriter"
    let title = "Typewriter"
    let symbol = "keyboard"
    var livePriority: Int { 0 }
    var compactLeading: AnyView? { nil }
    var compactTrailing: AnyView? { nil }
    var card: AnyView? { AnyView(TypewriterCard(desk: TypewriterDesk.shared)) }
    var quiet: Bool { false }
    func start() {
        TypewriterDesk.shared.loadSheets()
        if let out = ProcessInfo.processInfo.environment["NOTCH_TYPEWRITER_SNAP"] { Self.snapshot(to: out) }
        if let out = ProcessInfo.processInfo.environment["NOTCH_TYPEWRITER_TYPE"] { Self.typeTest(to: out) }
        if let out = ProcessInfo.processInfo.environment["NOTCH_TYPEWRITER_DEMO"] { Self.demo(to: out) }
        if let out = ProcessInfo.processInfo.environment["NOTCH_TYPEWRITER_SOUNDS"] { TypewriterDesk.shared.clicks.export(to: out); print("TYPEWRITER SOUNDS done"); NSApp.terminate(nil) }
    }

    /// Dev: a filmed demo. Opens the real desk on screen, types a short passage with human timing, changes paper,
    /// starts a new sheet and closes. Sounds are not played: each one is logged with its time to events.jsonl, to be
    /// laid onto the screen recording. Nothing is saved.
    private static func demo(to dir: String) {
        let d = TypewriterDesk.shared
        var lines: [String] = []
        let t0 = Date().timeIntervalSince1970
        let filmed = ProcessInfo.processInfo.environment["NOTCH_RECORD"] != nil      // Notch's recorder takes the sound too
        if !filmed { d.demoLog = { lines.append("{\"t\": \(Date().timeIntervalSince1970 - t0), \"kind\": \"\($0)\"}") } }
        d.sounds = true
        d.paper = .ivory; d.lamp = true; d.fontSize = 20
        d.currentID = TypewriterDesk.newID(); d.text = ""
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            d.open()
            if let w = d.window, let s = w.screen {
                lines.insert("{\"window\": [\(w.frame.minX), \(s.frame.maxY - w.frame.maxY), \(w.frame.width), \(w.frame.height)], \"scale\": \(s.backingScaleFactor)}", at: 0)
            }
            func find(_ v: NSView) -> TypewriterNSTextView? { (v as? TypewriterNSTextView) ?? v.subviews.lazy.compactMap(find).first }
            var steps: [(Double, @MainActor () -> Void)] = []
            func type(_ text: String) {
                for ch in text {
                    var gap = Double.random(in: 0.07...0.15)
                    if ".,".contains(ch) { gap += 0.22 } else if ch == " " { gap += 0.03 } else if ch == "\n" { gap += 0.45 }
                    steps.append((gap, { d.window?.contentView.flatMap(find)?.devType(ch) }))
                }
            }
            func pause(_ s: Double, _ f: @escaping @MainActor () -> Void = {}) { steps.append((s, f)) }
            pause(1.4)
            type("Dear Sam,\n\nThe rain kept up all morning, so I finally sat down to write the letter I owe you.")
            pause(0.9) { d.keyStruck(.backspace); d.paper = .kraft }
            pause(0.9)
            type(" More soon,\nA.")
            pause(1.2) { d.newSheet() }
            pause(1.4) { d.keyStruck(.backspace); d.paper = .night }
            pause(0.6)
            type("Night shift.")
            pause(1.2) { d.close() }
            pause(1.0) {
                d.demoMark("end")
                try? lines.joined(separator: "\n").write(toFile: dir + "/events.jsonl", atomically: true, encoding: .utf8)
                d.saveWork_cancel()
                print("TYPEWRITER DEMO done")
                if !filmed { NSApp.terminate(nil) }          // when filmed, the recorder ends the take and quits
            }
            @MainActor func run(_ i: Int) {
                guard i < steps.count else { return }
                TypewriterMotion.later(steps[i].0) { steps[i].1(); run(i + 1) }
            }
            run(0)
        }
    }

    /// Dev: type a sentence into an offscreen desk with synthesised key events sent straight to the page (no window
    /// takes focus, sounds muted), photograph a strike mid-flight and the finished page, then quit. Nothing is saved.
    private static func typeTest(to dir: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            let d = TypewriterDesk.shared
            d.sounds = false; d.text = ""
            let host = NSHostingView(rootView: TypewriterView(desk: d))
            host.frame = NSRect(x: 0, y: 0, width: 760, height: 560)
            let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.contentView = host; w.alphaValue = 0.01; w.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            func find(_ v: NSView) -> TypewriterNSTextView? { (v as? TypewriterNSTextView) ?? v.subviews.lazy.compactMap(find).first }
            guard let tv = find(host) else { print("TYPEWRITER TYPE no text view"); NSApp.terminate(nil); return }
            func snap(_ name: String) {
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
                }
            }
            let sentence = "The quick brown fox jumps over the lazy dog, and then it naps by the warm stove until supper.\rNew line here."
            for (i, ch) in sentence.enumerated() {
                let code: UInt16 = ch == " " ? 49 : ch == "\r" ? 36 : 0
                _ = code
                if ch == "\r" { tv.insertNewline(nil) } else { tv.insertText(String(ch), replacementRange: tv.selectedRange()) }
                if ch != "\r" { tv.strikeAndBell(ch == " " ? .space : .key) }
                d.motion.strike(ch == "\r" ? .carriage : ch == " " ? .space : .key)
                if i == 60 { print("TYPEWRITER motion carriage \(d.motion.carriage) knock \(d.motion.knock)") }
                RunLoop.main.run(until: Date().addingTimeInterval(i == 40 ? 0.035 : 0.02))
                if i == 40 { snap("typing-strike") }
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            snap("typing-done")
            print("TYPEWRITER TYPE done: \(d.words) words, text ok: \(d.text.hasPrefix("The quick brown fox"))")
            d.saveWork_cancel()
            NSApp.terminate(nil)
        }
    }

    /// Dev: draw the desk with a sample sheet on each paper to PNGs (nothing is shown or saved), then quit.
    private static func snapshot(to dir: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            let d = TypewriterDesk.shared
            let keep = (d.text, d.paper, d.lamp)
            d.text = "Dear Sam,\n\nThe rain kept up all morning, so I finally sat down to write the letter I owe you. The garden is a mess and the cat has claimed the armchair by the window.\n\nMore soon,\nA."
            if ProcessInfo.processInfo.environment["NOTCH_TYPEWRITER_LONG"] != nil {
                d.text = (1...14).map { "Paragraph \($0). The rain kept up all morning and the kettle sang twice before noon." }.joined(separator: "\n\n")
            }
            for p in TypewriterPaper.allCases {
                d.paper = p
                let host = NSHostingView(rootView: TypewriterView(desk: d))
                host.frame = NSRect(x: 0, y: 0, width: 760, height: 560)
                let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                w.contentView = host; w.alphaValue = 0.01; w.orderFrontRegardless()
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.6))
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/typewriter-\(p.rawValue).png"))
                }
                w.orderOut(nil)
            }
            d.saveWork_cancel()
            (d.text, d.paper, d.lamp) = keep
            print("TYPEWRITER SNAP done")
            NSApp.terminate(nil)
        }
    }

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "typewriter.open", help: "Open the Typewriter: a distraction-free writing sheet with typewriter sounds, under the notch. args: optional 'new' for a fresh sheet, or text to start the sheet with.") { a in
                let t = a.trimmingCharacters(in: .whitespacesAndNewlines)
                let d = TypewriterDesk.shared
                if t.lowercased() == "new" { d.newSheet() } else if !t.isEmpty { d.newSheet(text: t) }
                d.open()
                return "Typewriter open. Esc closes it; it saves as you type."
            },
            ModuleCommand(name: "typewriter.close", help: "Close the Typewriter (the sheet is saved).") { _ in
                TypewriterDesk.shared.close(); return "Closed. Your sheet is saved."
            },
            ModuleCommand(name: "typewriter.paper", help: "Change the Typewriter paper. args: ivory | kraft | night") { a in
                guard let p = TypewriterPaper.allCases.first(where: { a.lowercased().contains($0.rawValue) }) else { return "Papers: ivory, kraft, night." }
                TypewriterDesk.shared.paper = p; return "\(p.label) paper."
            },
            ModuleCommand(name: "typewriter.read", help: "Read back the current Typewriter sheet (its text).") { _ in
                let t = TypewriterDesk.shared.text
                return t.isEmpty ? "The sheet is empty." : String(t.prefix(4000))
            },
        ]
    }
}

// MARK: - papers

enum TypewriterPaper: String, CaseIterable, Identifiable {
    case ivory, kraft, night
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var sheet: Color {
        switch self {
        case .ivory: return Color(red: 0.953, green: 0.925, blue: 0.862)
        case .kraft: return Color(red: 0.788, green: 0.659, blue: 0.494)
        case .night: return Color(red: 0.118, green: 0.110, blue: 0.102)
        }
    }
    var ink: NSColor {
        switch self {
        case .ivory: return NSColor(red: 0.17, green: 0.15, blue: 0.13, alpha: 1)
        case .kraft: return NSColor(red: 0.16, green: 0.11, blue: 0.07, alpha: 1)
        case .night: return NSColor(red: 0.91, green: 0.88, blue: 0.82, alpha: 1)
        }
    }
    /// How strong the paper grain is.
    var grain: Double { self == .night ? 0.05 : 0.07 }
    var dark: Bool { self == .night }
}

// MARK: - the desk (state, window, saving)

@MainActor
final class TypewriterDesk: ObservableObject {
    static let shared = TypewriterDesk()

    struct Sheet: Identifiable, Equatable { let id: String; var firstLine: String; var modified: Date }

    @Published var text = "" { didSet { if text != oldValue { scheduleSave() } } }
    @Published var sheets: [Sheet] = []
    @Published var currentID = ""
    @Published var paper: TypewriterPaper = TypewriterPaper(rawValue: UserDefaults.standard.string(forKey: "typewriterPaper") ?? "") ?? .ivory {
        didSet { UserDefaults.standard.set(paper.rawValue, forKey: "typewriterPaper") }
    }
    @Published var lamp = UserDefaults.standard.object(forKey: "typewriterLamp") as? Bool ?? true {
        didSet { UserDefaults.standard.set(lamp, forKey: "typewriterLamp") }
    }
    @Published var sounds = UserDefaults.standard.object(forKey: "typewriterSounds") as? Bool ?? true {
        didSet { UserDefaults.standard.set(sounds, forKey: "typewriterSounds") }
    }
    @Published var fontSize: CGFloat = CGFloat(UserDefaults.standard.object(forKey: "typewriterFont") as? Double ?? 18) {
        didSet { UserDefaults.standard.set(Double(fontSize), forKey: "typewriterFont") }
    }
    @Published private(set) var isOpen = false

    let clicks = TypewriterClicks()
    let motion = TypewriterMotion()
    private(set) var window: TypewriterWindow?
    private var saveWork: DispatchWorkItem?

    let folder: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Notch/typewriter", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    var words: Int { text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count }

    // sheets on disk

    func loadSheets() {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        sheets = files.filter { $0.pathExtension == "txt" }.compactMap { u in
            let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let first = (try? String(contentsOf: u, encoding: .utf8))?.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            return Sheet(id: u.deletingPathExtension().lastPathComponent, firstLine: first, modified: m)
        }.sorted { $0.modified > $1.modified }
        if currentID.isEmpty {
            if let s = sheets.first { openSheet(s.id) } else { currentID = Self.newID() }
        }
    }

    static func newID() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd-HHmmss"; return f.string(from: Date())
    }

    private func url(_ id: String) -> URL { folder.appendingPathComponent(id + ".txt") }

    func openSheet(_ id: String) {
        saveNow()
        currentID = id
        text = (try? String(contentsOf: url(id), encoding: .utf8)) ?? ""
        saveWork?.cancel()
    }

    func newSheet(text start: String = "") {
        let swap = { [self] in
            saveNow()
            currentID = Self.newID()
            text = start
            if !start.isEmpty { saveNow() }
        }
        guard isOpen, let h = window?.frame.height, window?.isVisible == true else { swap(); return }
        keyStruck(.pull)                                 // out with the old sheet, in with a fresh one
        motion.pullOut(h) { [weak self] in
            swap()
            self?.keyStruck(.feed)
            self?.motion.feedIn(h)
        }
    }

    func deleteCurrent() {
        try? FileManager.default.removeItem(at: url(currentID))
        currentID = ""
        text = ""
        loadSheets()
        if currentID.isEmpty { currentID = Self.newID() }
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.saveNow() } }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: w)
    }

    /// Dev snapshot: don't write the sample sheet.
    func saveWork_cancel() { saveWork?.cancel(); saveWork = nil }

    func saveNow() {
        saveWork?.cancel(); saveWork = nil
        if ProcessInfo.processInfo.environment.keys.contains(where: { $0.hasPrefix("NOTCH_TYPEWRITER") }) { return }   // dev tests never write
        guard !currentID.isEmpty else { return }
        let u = url(currentID)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if FileManager.default.fileExists(atPath: u.path) { try? FileManager.default.removeItem(at: u) }
        } else {
            try? text.write(to: u, atomically: true, encoding: .utf8)
        }
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        sheets.removeAll { $0.id == currentID }
        if !first.isEmpty || !text.isEmpty { sheets.insert(Sheet(id: currentID, firstLine: first, modified: Date()), at: 0) }
    }

    func copyAll() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // window

    func open() {
        if window == nil { window = TypewriterWindow(desk: self) }
        guard let window, let screen = NSScreen.main else { return }
        let size = CGSize(width: min(760, screen.frame.width - 80), height: min(620, screen.frame.height - 120))
        let top = screen.frame.maxY - (screen.safeAreaInsets.top > 0 ? screen.safeAreaInsets.top : 24) - 8
        window.setFrame(NSRect(x: screen.frame.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height), display: true)
        if AppDelegate.devRun && ProcessInfo.processInfo.environment["NOTCH_TYPEWRITER_DEMO"] == nil { window.alphaValue = 0.01 }
        NSApp.activate(ignoringOtherApps: true)
        let wasOpen = isOpen && window.isVisible
        window.makeKeyAndOrderFront(nil)
        isOpen = true
        if sounds { clicks.warmUp() }
        demoMark("shown")
        if !wasOpen {                                   // a fresh sheet feeds in from the platen
            keyStruck(.feed)
            motion.feedIn(size.height)
        }
    }

    func close() {
        saveNow()
        guard let window, window.isVisible else { isOpen = false; return }
        keyStruck(.pull)                                 // the sheet is pulled out, then the desk goes
        motion.pullOut(window.frame.height) { [weak self] in
            window.orderOut(nil)
            self?.isOpen = false
            self?.clicks.sleep()
        }
    }

    /// Dev demo: when set, sounds are logged with their time instead of played (they are laid onto the recording later).
    var demoLog: ((String) -> Void)?
    func demoMark(_ what: String) { demoLog?(what) }

    /// Called by the text view on every key it accepts.
    /// The Typewriter's sounds follow only its own speaker button (on by default), not Notch's quieter sound mode:
    /// the key sounds are the point of it.
    func keyStruck(_ kind: TypewriterClicks.Kind) {
        if let demoLog { demoLog("\(kind)"); return }
        guard sounds else { return }
        clicks.play(kind)
    }

    /// A soft click for the desk's own buttons (paper, lamp, type size).
    func uiClick() { keyStruck(.backspace) }
}

// MARK: - the punch: the paper takes each key's knock and moves with the carriage

/// What makes it feel like a machine and not a text box. Each key knocks the sheet down a couple of points and it
/// springs back (the typebar hitting the platen). Each letter moves the carriage a little to the left; return slides it
/// back home with the ratchet. Kept small, so reading is never disturbed. Off with Reduce Motion.
@MainActor
final class TypewriterMotion: ObservableObject {
    @Published var knock: CGFloat = 0
    @Published var carriage: CGFloat = 0
    @Published var feed: CGFloat = 0                     // the sheet's travel: + below the platen, - pulled out the top

    /// A fresh sheet rolls up from behind the platen, quick at first, settling as the knob is turned home.
    func feedIn(_ height: CGFloat) {
        carriage = 0
        guard !still else { feed = 0; return }
        feed = height
        Self.later(0.02) { withAnimation(.timingCurve(0.2, 0.7, 0.25, 1, duration: 0.55)) { self.feed = 0 } }
    }

    /// The sheet is pulled out over the top, then `done` (the desk closes or the next sheet comes in).
    func pullOut(_ height: CGFloat, done: @escaping () -> Void) {
        guard !still else { done(); return }
        withAnimation(.easeIn(duration: 0.3)) { feed = -height - 40 }
        Self.later(0.32) { done() }
    }
    static let carriageMax: CGFloat = 38

    /// A short timer in the common run-loop modes, so the motion also finishes while a menu or a drag is tracking.
    nonisolated static func later(_ s: Double, _ f: @escaping @MainActor () -> Void) {
        let t = Timer(timeInterval: s, repeats: false) { _ in MainActor.assumeIsolated { f() } }
        RunLoop.main.add(t, forMode: .common)
    }

    private var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    func strike(_ kind: TypewriterClicks.Kind) {
        guard !still else { return }
        switch kind {
        case .key, .space:
            knock = kind == .key ? 2.6 : 1.6                  // down on impact, no animation: it is a hit
            Self.later(0.016) { withAnimation(.interpolatingSpring(stiffness: 1100, damping: 16)) { self.knock = 0 } }
        case .backspace:
            break
        case .carriage:
            knock = 1.2
            withAnimation(.easeOut(duration: 0.2)) { carriage = 0; knock = 0 }   // home, in time with the ratchet
        case .bell, .feed, .pull, .none: break
        }
    }

    /// The carriage follows where the letter landed on the line (0 = left margin, 1 = right margin), so a line that
    /// wraps by itself also brings it home.
    func follow(_ fraction: CGFloat) {
        guard !still else { return }
        let target = -Self.carriageMax * min(1, max(0, fraction))
        let home = target > carriage + 8                       // a big move right: the line wrapped
        withAnimation(.easeOut(duration: home ? 0.2 : 0.05)) { carriage = target }
    }
}

struct TypewriterSheet<Content: View>: View {
    @ObservedObject var motion: TypewriterMotion
    @ViewBuilder var content: Content
    var body: some View {
        content.offset(x: motion.carriage, y: motion.knock + motion.feed)
    }
}

// MARK: - window

final class TypewriterWindow: NSPanel {
    @MainActor init(desk: TypewriterDesk) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: true)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        minSize = NSSize(width: 480, height: 360)
        contentView = NSHostingView(rootView: TypewriterView(desk: desk))
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func cancelOperation(_ sender: Any?) { MainActor.assumeIsolated { TypewriterDesk.shared.close() } }
}

// MARK: - the view

struct TypewriterView: View {
    @ObservedObject var desk: TypewriterDesk
    @State private var hoverBar = false

    var body: some View {
        ZStack(alignment: .top) {
            // the desk under the sheet
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(red: 0.075, green: 0.068, blue: 0.062))

            // the sheet: it takes each key's knock and rides the carriage
            TypewriterSheet(motion: desk.motion) {
            ZStack {
                desk.paper.sheet
                TypewriterGrain(strength: desk.paper.grain, dark: desk.paper.dark)
                TypewriterTextView(desk: desk)
                    .padding(.horizontal, 56)
                if desk.lamp { TypewriterLamp(dark: desk.paper.dark).allowsHitTesting(false) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
            }
            .padding(.horizontal, 22)
            .padding(.top, 44)
            .padding(.bottom, 22)

            bar
        }
        .ignoresSafeArea()
    }

    private var bar: some View {
        HStack(spacing: 14) {
            ForEach(TypewriterPaper.allCases) { p in
                Button { desk.paper = p; desk.uiClick() } label: {
                    Circle().fill(p.sheet)
                        .overlay(Circle().strokeBorder(Color.white.opacity(desk.paper == p ? 0.9 : 0.2), lineWidth: desk.paper == p ? 2 : 1))
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(.plain).help("\(p.label) paper")
            }
            Divider().frame(height: 14).overlay(Color.white.opacity(0.15))
            barButton(desk.lamp ? "lamp.desk.fill" : "lamp.desk", desk.lamp ? "Lamp off" : "Lamp on") { desk.lamp.toggle() }
            barButton(desk.sounds ? "speaker.wave.2" : "speaker.slash", desk.sounds ? "Key sounds off" : "Key sounds on") {
                desk.sounds.toggle(); if desk.sounds { desk.clicks.warmUp() }
            }
            barButton("textformat.size.smaller", "Smaller type") { desk.fontSize = max(13, desk.fontSize - 1) }
            barButton("textformat.size.larger", "Larger type") { desk.fontSize = min(30, desk.fontSize + 1) }
            Spacer()
            Text("\(desk.words) words")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.45))
            Menu {
                Button("New sheet") { desk.newSheet() }.keyboardShortcut("n")
                Button("Copy all") { desk.copyAll() }
                Button("Show sheets in Finder") { NSWorkspace.shared.open(desk.folder) }
                if !desk.sheets.isEmpty {
                    Divider()
                    ForEach(desk.sheets.prefix(12)) { s in
                        Button((s.id == desk.currentID ? "• " : "") + (s.firstLine.isEmpty ? "Untitled" : String(s.firstLine.prefix(40)))) { desk.openSheet(s.id) }
                    }
                }
                Divider()
                Button("Delete this sheet", role: .destructive) { desk.deleteCurrent() }
            } label: {
                Image(systemName: "doc.on.doc").font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.7))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Sheets")
            barButton("xmark", "Close (Esc)") { desk.close() }
        }
        .padding(.horizontal, 26)
        .frame(height: 44)
    }

    private func barButton(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: { desk.uiClick(); action() }) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                .frame(width: 20, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
    }
}

/// Fine paper grain: a fixed scatter of tiny specks (same every time, so it doesn't shimmer).
struct TypewriterGrain: View {
    let strength: Double
    let dark: Bool
    var body: some View {
        Canvas { ctx, size in
            var seed: UInt64 = 0x9E3779B97F4A7C15
            func next() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 11) / Double(1 << 53) }
            let n = Int(size.width * size.height / 90)
            for _ in 0..<n {
                let r = CGRect(x: next() * size.width, y: next() * size.height, width: 1.1, height: 1.1)
                let light = next() > 0.5
                ctx.fill(Path(r), with: .color((light ? Color.white : Color.black).opacity(strength * (dark ? 0.8 : 1) * next())))
            }
        }
        .allowsHitTesting(false)
    }
}

/// The desk lamp: warm light from the upper left, falling off across the sheet.
struct TypewriterLamp: View {
    let dark: Bool
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack {
                RadialGradient(colors: [Color(red: 1, green: 0.82, blue: 0.55).opacity(dark ? 0.16 : 0.22), .clear],
                               center: UnitPoint(x: 0.22, y: -0.05), startRadius: 0, endRadius: max(w, h) * 0.85)
                    .blendMode(dark ? .screen : .softLight)
                // the far corner sits in shadow
                RadialGradient(colors: [.clear, .black.opacity(dark ? 0.35 : 0.18)],
                               center: UnitPoint(x: 0.25, y: 0.1), startRadius: max(w, h) * 0.45, endRadius: max(w, h) * 1.1)
            }
        }
    }
}

// MARK: - text view with typewriter scrolling

struct TypewriterTextView: NSViewRepresentable {
    @ObservedObject var desk: TypewriterDesk

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.automaticallyAdjustsContentInsets = false
        let tv = TypewriterNSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        tv.textContainer?.containerSize = NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude)
        tv.desk = desk
        tv.isRichText = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.textContainerInset = NSSize(width: 0, height: 8)
        tv.delegate = context.coordinator
        tv.string = desk.text
        scroll.documentView = tv
        context.coordinator.textView = tv
        tv.textStorage?.delegate = context.coordinator
        apply(tv, context.coordinator)
        DispatchQueue.main.async { tv.window?.makeFirstResponder(tv); tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0)); tv.centreCaret() }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = context.coordinator.textView else { return }
        if tv.string != desk.text {
            tv.string = desk.text
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
            context.coordinator.look = ""
        }
        apply(tv, context.coordinator)
        // half a page of paper above the first line and below the last, so the line being typed can always sit mid-page
        let pad = max(8, (scroll.bounds.height * 0.45).rounded())
        if abs(tv.textContainerInset.height - pad) > 1 { tv.textContainerInset = NSSize(width: 0, height: pad) }
        tv.centreCaret()
        DispatchQueue.main.async { tv.centreCaret() }
    }

    static func font(_ size: CGFloat) -> NSFont {
        NSFont(name: "American Typewriter", size: size) ?? NSFont(name: "Courier New", size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    static func baseAttributes(_ desk: TypewriterDesk) -> [NSAttributedString.Key: Any] {
        let para = NSMutableParagraphStyle()
        para.lineHeightMultiple = 1.35
        return [.font: font(desk.fontSize), .foregroundColor: desk.paper.ink, .paragraphStyle: para]
    }

    /// Typewriter ink: every letter is struck a little harder or softer and sits a hair above or below the line, like a
    /// real ribbon and typebar. Worked out from the letter's position, so it never changes once on the paper.
    @MainActor static func ink(_ storage: NSTextStorage, _ range: NSRange, _ desk: TypewriterDesk) {
        let r = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
        guard r.length > 0 else { return }
        let base = baseAttributes(desk)
        storage.setAttributes(base, range: r)
        let ink = desk.paper.ink
        for i in r.location..<(r.location + r.length) {
            let h = UInt32(truncatingIfNeeded: (i &+ 1) &* 2654435761)
            let strength = 0.74 + 0.26 * Double(h & 0xFF) / 255           // ribbon pressure
            let lift = (Double((h >> 8) & 0xFF) / 255 - 0.5) * 0.9         // typebar not quite on the line
            storage.addAttributes([.foregroundColor: ink.withAlphaComponent(strength), .baselineOffset: lift],
                                  range: NSRange(location: i, length: 1))
        }
    }

    private func apply(_ tv: NSTextView, _ c: Coordinator) {
        tv.typingAttributes = Self.baseAttributes(desk)
        tv.insertionPointColor = desk.paper.ink.withAlphaComponent(0.85)
        let look = "\(desk.paper.rawValue)-\(desk.fontSize)"
        guard look != c.look, let storage = tv.textStorage else { return }   // restyle the whole sheet only when the look changes
        c.look = look
        storage.beginEditing()
        Self.ink(storage, NSRange(location: 0, length: storage.length), desk)
        storage.endEditing()
    }

    func makeCoordinator() -> Coordinator { Coordinator(desk: desk) }

    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        let desk: TypewriterDesk
        weak var textView: TypewriterNSTextView?
        var look = ""
        init(desk: TypewriterDesk) { self.desk = desk }
        /// New letters get their ink as they land.
        func textStorage(_ storage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength: Int) {
            guard mask.contains(.editedCharacters), range.length > 0 else { return }
            MainActor.assumeIsolated { TypewriterTextView.ink(storage, range, desk) }
        }
        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? NSTextView else { return }
            MainActor.assumeIsolated { desk.text = tv.string }
            (tv as? TypewriterNSTextView)?.centreCaret()
        }
    }
}

final class TypewriterNSTextView: NSTextView {
    weak var desk: TypewriterDesk?

    private var bellRung = false
    private var lineFeed = false

    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .control]).isEmpty
        var kind: TypewriterClicks.Kind = .none
        if plain {
            switch event.keyCode {
            case 36, 76: kind = .carriage          // return, enter
            case 49: kind = .space
            case 51, 117: kind = .backspace
            case 123, 124, 125, 126: kind = .none  // arrows are silent
            default: kind = (event.characters?.isEmpty ?? true) ? .none : .key
            }
            if kind != .none, let desk { MainActor.assumeIsolated { desk.keyStruck(kind); desk.motion.strike(kind) } }
        }
        if kind == .carriage { lineFeed = true; bellRung = false }
        super.keyDown(with: event)
        lineFeed = false
        if kind == .key || kind == .space { MainActor.assumeIsolated { strikeAndBell(kind) } }
    }

    /// The letter just typed hits the paper: a darker, slightly larger copy stamps down onto it and fades.
    /// Near the right margin the bell rings once per line, as on a real machine.
    @MainActor func strikeAndBell(_ kind: TypewriterClicks.Kind) {
        guard let lm = layoutManager, let tc = textContainer, let desk else { return }
        let loc = selectedRange().location
        guard loc > 0, loc <= (string as NSString).length else { return }
        let charRange = NSRange(location: loc - 1, length: 1)
        let glyphs = lm.glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
        var rect = lm.boundingRect(forGlyphRange: glyphs, in: tc)
        rect.origin.x += textContainerOrigin.x; rect.origin.y += textContainerOrigin.y

        // bell: about six letters before the end of the line
        let em = (("m" as NSString).size(withAttributes: [.font: TypewriterTextView.font(desk.fontSize)]).width).nonZero ?? desk.fontSize * 0.6
        if rect.maxX > tc.size.width - em * 6, !bellRung {
            bellRung = true; desk.keyStruck(.bell)
            if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("TYPEWRITER bell at column x \(Int(rect.maxX)) of \(Int(tc.size.width))") }
        }
        if rect.maxX < tc.size.width * 0.5 { bellRung = false }
        desk.motion.follow(rect.maxX / max(1, tc.size.width))

        guard kind == .key, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, rect.width > 0 else { return }
        wantsLayer = true
        guard let host = layer else { return }
        let ch = (string as NSString).substring(with: charRange)
        let t = CATextLayer()
        t.string = NSAttributedString(string: ch, attributes: [.font: TypewriterTextView.font(desk.fontSize), .foregroundColor: desk.paper.ink])
        t.contentsScale = window?.backingScaleFactor ?? 2
        t.frame = rect.insetBy(dx: -2, dy: -2)
        t.alignmentMode = .center
        host.addSublayer(t)
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 1.55; scale.toValue = 1.0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1.0; fade.toValue = 0.0
        let g = CAAnimationGroup()
        g.animations = [scale, fade]; g.duration = 0.11
        g.timingFunction = CAMediaTimingFunction(name: .easeOut)
        t.opacity = 0
        CATransaction.begin()
        CATransaction.setCompletionBlock { t.removeFromSuperlayer() }
        t.add(g, forKey: "strike")
        CATransaction.commit()
    }

    /// Dev: type one character the way a key press would (sound, knock, carriage, strike, line feed).
    @MainActor func devType(_ ch: Character) {
        let kind: TypewriterClicks.Kind = ch == "\n" ? .carriage : ch == " " ? .space : .key
        desk?.keyStruck(kind); desk?.motion.strike(kind)
        if kind == .carriage {
            lineFeed = true; bellRung = false
            insertNewline(nil)
            lineFeed = false
        } else {
            insertText(String(ch), replacementRange: selectedRange())
            strikeAndBell(kind)
        }
    }

    /// A typebar-like caret: a short, solid bar sitting on the line.
    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        var r = rect
        r.size.width = 2
        super.drawInsertionPoint(in: r, color: color, turnedOn: flag)
    }

    /// Keep the caret's line in the middle of the visible page: the paper moves, the line you type stays put.
    func centreCaret() {
        guard let lm = layoutManager, let tc = textContainer, let clip = enclosingScrollView?.contentView else { return }
        lm.ensureLayout(for: tc)
        sizeToFit()
        let loc = min(selectedRange().location, (string as NSString).length)
        let glyph = lm.glyphIndexForCharacter(at: max(0, loc - (loc > 0 && loc == (string as NSString).length ? 1 : 0)))
        var rect = lm.lineFragmentRect(forGlyphAt: min(glyph, max(0, lm.numberOfGlyphs - 1)), effectiveRange: nil)
        if lm.numberOfGlyphs == 0 { rect = lm.extraLineFragmentRect }
        if loc == (string as NSString).length, lm.extraLineFragmentTextContainer === tc { rect = lm.extraLineFragmentRect }
        let caretY = rect.midY + textContainerInset.height
        let target = max(0, caretY - clip.bounds.height * 0.5)
        if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("TYPEWRITER inset \(Int(textContainerInset.height)) originY \(Int(clip.bounds.origin.y)) caretY \(Int(caretY)) clipH \(Int(clip.bounds.height)) docH \(Int(frame.height)) target \(Int(target))") }
        guard abs(clip.bounds.origin.y - target) > 0.5 else { return }
        if lineFeed, window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            // return: the platen turns and the paper rolls up one line
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                clip.animator().setBoundsOrigin(NSPoint(x: 0, y: target))
            } completionHandler: { [weak self] in
                if let sv = self?.enclosingScrollView { sv.reflectScrolledClipView(sv.contentView) }
            }
        } else {
            clip.scroll(to: NSPoint(x: 0, y: target))
            enclosingScrollView?.reflectScrolledClipView(clip)
        }
    }
}

// MARK: - Home card

struct TypewriterCard: View {
    @ObservedObject var desk: TypewriterDesk
    var body: some View {
        Button { desk.open() } label: {
            HStack(spacing: 10) {
                Image(systemName: "keyboard").font(.system(size: 14, weight: .medium)).foregroundStyle(.white.opacity(0.8))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Typewriter").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
                    Text(desk.sheets.first?.firstLine.isEmpty == false ? String(desk.sheets.first!.firstLine.prefix(48)) : "A blank sheet and a desk lamp")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - key sounds, made in code

/// Short mechanical sounds synthesised once into buffers: three key strikes (picked at random, with a small pitch
/// change each time so a run of keys never sounds like a loop), a heavier space bar, a soft backspace and a carriage
/// return with a bell. Played on a few voices so fast typing overlaps naturally. The engine only runs while the
/// Typewriter is open.
@MainActor
final class TypewriterClicks {
    enum Kind { case key, space, backspace, carriage, bell, feed, pull, none }

    private let engine = AVAudioEngine()
    private var voices: [AVAudioPlayerNode] = []
    private var varispeeds: [AVAudioUnitVarispeed] = []
    private var next = 0
    private var keys: [AVAudioPCMBuffer] = []
    private var space: AVAudioPCMBuffer?
    private var back: AVAudioPCMBuffer?
    private var carriage: AVAudioPCMBuffer?
    private var bell: AVAudioPCMBuffer?
    private var feed: AVAudioPCMBuffer?
    private var pull: AVAudioPCMBuffer?
    private let rate = 44100.0
    private lazy var format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!

    func warmUp() {
        if testRun { return }
        if keys.isEmpty { build() }
        if voices.isEmpty {
            for _ in 0..<6 {
                let p = AVAudioPlayerNode(), v = AVAudioUnitVarispeed()
                engine.attach(p); engine.attach(v)
                engine.connect(p, to: v, format: format)
                engine.connect(v, to: engine.mainMixerNode, format: format)
                voices.append(p); varispeeds.append(v)
            }
            engine.mainMixerNode.outputVolume = 0.55
        }
        if !engine.isRunning { try? engine.start() }
    }

    func sleep() {
        voices.forEach { $0.stop() }
        if engine.isRunning { engine.pause() }
    }

    func play(_ kind: Kind) {
        warmUp()
        guard engine.isRunning else { return }
        let buf: AVAudioPCMBuffer?
        var pitch: Float = 1
        switch kind {
        case .key: buf = keys.randomElement(); pitch = Float.random(in: 0.94...1.07)
        case .space: buf = space; pitch = Float.random(in: 0.97...1.03)
        case .backspace: buf = back
        case .carriage: buf = carriage
        case .bell: buf = bell
        case .feed: buf = feed
        case .pull: buf = pull
        case .none: buf = nil
        }
        guard let buf else { return }
        let i = next % voices.count; next += 1
        varispeeds[i].rate = pitch
        let p = voices[i]
        p.stop()
        p.scheduleBuffer(buf, at: nil, options: .interrupts, completionHandler: nil)
        p.play()
    }

    private var testRun: Bool { AppDelegate.hidden && ProcessInfo.processInfo.environment["NOTCH_TYPEWRITER_DEMO"] == nil }

    /// Dev: write each sound to a WAV (for listening checks), plus a short typed sentence with a return at the end.
    func export(to dir: String) {
        if keys.isEmpty { build() }
        func write(_ b: AVAudioPCMBuffer, _ name: String) {
            if let f = try? AVAudioFile(forWriting: URL(fileURLWithPath: dir + "/" + name + ".wav"), settings: format.settings) { try? f.write(from: b) }
        }
        for (i, k) in keys.enumerated() { write(k, "key\(i + 1)") }
        if let space { write(space, "space") }
        if let back { write(back, "backspace") }
        if let carriage { write(carriage, "carriage") }
        if let bell { write(bell, "bell") }
        if let feed { write(feed, "feed") }
        if let pull { write(pull, "pull") }
        // a sentence: "the cat sat" typed at about 6 keys a second, then return
        let pattern: [Kind] = [.key, .key, .key, .space, .key, .key, .key, .space, .key, .key, .key, .carriage]
        let step = Int(rate * 0.16), total = step * pattern.count + Int(rate)
        let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(total))!
        out.frameLength = AVAudioFrameCount(total)
        let o = out.floatChannelData![0]
        for i in 0..<total { o[i] = 0 }
        for (n, k) in pattern.enumerated() {
            let src: AVAudioPCMBuffer? = k == .key ? keys[n % keys.count] : k == .space ? space : carriage
            guard let src else { continue }
            let d = src.floatChannelData![0], start = n * step + Int.random(in: 0...Int(rate * 0.03))
            for j in 0..<Int(src.frameLength) where start + j < total { o[start + j] += d[j] * 0.55 }
        }
        write(out, "sentence")
    }

    // synthesis

    private func buffer(_ seconds: Double, _ fill: (Int, Double) -> Float) -> AVAudioPCMBuffer {
        let n = AVAudioFrameCount(seconds * rate)
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n)!
        b.frameLength = n
        let d = b.floatChannelData![0]
        for i in 0..<Int(n) { d[i] = fill(i, Double(i) / rate) }
        // fade the very end to avoid a click of its own
        let tail = min(Int(n), Int(0.004 * rate))
        for k in 0..<tail { d[Int(n) - 1 - k] *= Float(k) / Float(tail) }
        return b
    }

    /// One key strike: a bright clack (filtered noise), a short body knock, and the typebar's low thump.
    private func strike(seed: UInt64, clack: Double, body: Double, thump: Double, length: Double, gain: Float) -> AVAudioPCMBuffer {
        var s = seed
        var lp = 0.0, hp = 0.0, prev = 0.0
        return buffer(length) { _, t in
            s = s &* 6364136223846793005 &+ 1442695040888963407
            let white = Double(Int64(bitPattern: s) >> 11) / Double(1 << 52)
            // band-limit the noise: one-pole low-pass then high-pass
            lp += (white - lp) * 0.55
            hp = 0.92 * (hp + lp - prev); prev = lp
            let clackEnv = exp(-t / 0.0028)
            let bodyEnv = exp(-t / 0.010) * (t > 0.0015 ? 1 : t / 0.0015)
            let thumpEnv = exp(-t / 0.022)
            let v = hp * clackEnv * clack
                + sin(2 * .pi * body * t) * bodyEnv * 0.35
                + sin(2 * .pi * thump * t) * thumpEnv * 0.45
            return Float(v) * gain
        }
    }

    private func build() {
        keys = [
            strike(seed: 11, clack: 1.0, body: 1850, thump: 140, length: 0.07, gain: 0.30),
            strike(seed: 27, clack: 0.9, body: 2050, thump: 128, length: 0.07, gain: 0.30),
            strike(seed: 43, clack: 1.1, body: 1700, thump: 150, length: 0.07, gain: 0.28),
        ]
        space = strike(seed: 59, clack: 0.7, body: 900, thump: 95, length: 0.11, gain: 0.36)
        back = strike(seed: 71, clack: 0.5, body: 1300, thump: 120, length: 0.05, gain: 0.18)

        // carriage return: a ratchet of small clicks sliding back, ending in the carriage's stop
        let ratchet = 0.18
        var s: UInt64 = 97
        var lp = 0.0
        carriage = buffer(0.26) { _, t in
            var v = 0.0
            if t < ratchet {
                let tooth = 0.011                                  // a click every 11 ms, slowing slightly
                let local = t.truncatingRemainder(dividingBy: tooth * (1 + t * 2))
                s = s &* 6364136223846793005 &+ 1442695040888963407
                let white = Double(Int64(bitPattern: s) >> 11) / Double(1 << 52)
                lp += (white - lp) * 0.5
                v += lp * exp(-local / 0.0016) * 0.8 * (1 - t / ratchet * 0.4)
            } else {
                let k = t - ratchet                                // the stop: a low knock
                v += sin(2 * .pi * 110 * k) * exp(-k / 0.02) * 0.9 + sin(2 * .pi * 900 * k) * exp(-k / 0.006) * 0.3
            }
            return Float(v) * 0.26
        }
        // paper feed: the platen knob's ratchet, fast then slowing, over a soft rustle of paper
        var fs: UInt64 = 211, flp = 0.0, fhp = 0.0, last = 0.0
        feed = buffer(0.6) { _, t in
            fs = fs &* 6364136223846793005 &+ 1442695040888963407
            let white = Double(Int64(bitPattern: fs) >> 11) / Double(1 << 52)
            flp += (white - flp) * 0.25; fhp = white - flp
            var v = fhp * 0.10 * exp(-t / 0.35) * min(1, t / 0.02)          // paper
            let pos = 18 * (1 - exp(-t / 0.18))                              // ratchet teeth passed, slowing
            let tooth = pos - floor(pos)
            if t < 0.55 { v += white * exp(-tooth / 0.03) * 0.55 * (1 - t / 0.6) }
            last = v
            return Float(last) * 0.30
        }
        // pull out: a quick paper swish rising in pitch, and the release lever's click
        var ps: UInt64 = 307, plp = 0.0
        pull = buffer(0.36) { _, t in
            ps = ps &* 6364136223846793005 &+ 1442695040888963407
            let white = Double(Int64(bitPattern: ps) >> 11) / Double(1 << 52)
            let k = 0.08 + 0.5 * (t / 0.36)
            plp += (white - plp) * k
            var v = (white - plp) * sin(.pi * min(1, t / 0.3)) * 0.35
            if t < 0.012 { v += sin(2 * .pi * 1600 * t) * exp(-t / 0.003) * 0.6 }
            return Float(v) * 0.30
        }
        // the margin bell: struck once, rings out
        bell = buffer(0.9) { _, t in
            let env = exp(-t / 0.28) * min(1, t / 0.002)
            return Float((sin(2 * .pi * 2093 * t) * 0.55 + sin(2 * .pi * 4186 * t) * 0.18 + sin(2 * .pi * 6279 * t) * 0.07) * env) * 0.24
        }
    }
}

private extension CGFloat {
    var nonZero: CGFloat? { self > 0.5 ? self : nil }
}
