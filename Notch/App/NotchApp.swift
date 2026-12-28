//
//  NotchApp.swift
//  Entry point. Menu-bar-less accessory app: the notch is the UI.
//  Hold ctrl+option anywhere to talk; release to send.
//

import AppKit
import CoreText
import WebKit
import AVFoundation
import Speech
import ScreenCaptureKit
import Combine
import SwiftUI

@main
struct NotchMain {
    static func main() {
        if CommandLine.arguments.contains("--claude-hook") { ClaudeHookClient.run() }
        if CommandLine.arguments.contains("--mcp") { AgentMCPServer.run() }              // started by another agent (Hermes, Claude Code...): MCP on stdio
        if CommandLine.arguments.contains("--ocr") { ScreenText.runHelper() }          // text recognition in a throwaway process   // started by Claude Code: pass its question to Notch
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var sttTask: SFSpeechRecognitionTask?
    private var overlay: OverlayController!
    private var agent: Agent!
    private var notch: NotchController!
    private var statusItem: NSStatusItem!
    private let dictation = BuddyDictationManager()
    private let hotkey = GlobalPushToTalkShortcutMonitor()
    private lazy var talkHint = TalkKeyHint { [weak self] in self?.notch.expand(); self?.notch.ui.showSettings = true }
    private var bag = Set<AnyCancellable>()
    private let marker = MarkController()
    private var keyMonitors: [Any] = []
    private var pendingListen: DispatchWorkItem?

    /// A developer test copy (any NOTCH_* switch except logging): it must never hear the user's keys or answer them,
    /// or the user gets two Notches talking and drawing at once.
    /// Opened straight from the downloaded disk image: macOS ties the ⌃⌥ shortcut and other permissions to the
    /// installed copy, so they silently fail here. Open the installed copy, or offer to install, and quit this one.
    /// Returns true when this copy is quitting.
    static func leaveDiskImage() -> Bool {
        let here = Bundle.main.bundleURL
        guard here.path.hasPrefix("/Volumes/"), !devRun else { return false }
        let installed = URL(fileURLWithPath: "/Applications/Notch.app")
        let fm = FileManager.default
        let alert = NSAlert()
        alert.messageText = "Move Notch to Applications?"
        alert.informativeText = "Notch is running from the download, so the ⌃⌥ shortcut and permissions won't work. "
            + (fm.fileExists(atPath: installed.path) ? "Replace the copy in Applications with this one and open it?" : "Copy it to Applications and open it from there?")
        alert.addButton(withTitle: "Move to Applications")
        alert.addButton(withTitle: "Not now")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        do {
            if fm.fileExists(atPath: installed.path) {
                // Quit a copy that's already running, then swap in this version.
                for app in NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
                    where app.bundleURL?.path == installed.path { app.terminate() }
                Thread.sleep(forTimeInterval: 1)
                _ = try fm.replaceItemAt(installed, withItemAt: try copyAside(here, fm))
            } else {
                try fm.copyItem(at: here, to: installed)
            }
        } catch {
            let e = NSAlert(); e.messageText = "Couldn't copy Notch"
            e.informativeText = "Drag Notch into the Applications folder yourself, then open it from there. (\(error.localizedDescription))"
            e.runModal(); return false
        }
        let cfg = NSWorkspace.OpenConfiguration(); cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: installed, configuration: cfg) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
        return true
    }
    private static func copyAside(_ src: URL, _ fm: FileManager) throws -> URL {
        let tmp = fm.temporaryDirectory.appendingPathComponent("Notch-\(UUID().uuidString).app")
        try fm.copyItem(at: src, to: tmp)
        return tmp
    }

    static let devRun = ProcessInfo.processInfo.environment.keys.contains { $0.hasPrefix("NOTCH_") && $0 != "NOTCH_LOG" }
    /// Recording a demo (NOTCH_DEMO_MODE=1): a test copy that is visible and speaks, but still never touches the
    /// user's chats, memory or lessons (those stay guarded by devRun).
    static let showcase = ProcessInfo.processInfo.environment["NOTCH_DEMO_MODE"] == "1"
    /// Test copies are invisible and silent, except in showcase.
    static let hidden = devRun && !showcase

    func applicationWillTerminate(_ notification: Notification) { WebGuide.shared.close() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { setvbuf(stdout, nil, _IONBF, 0) }
        if Self.leaveDiskImage() { return }
        Updater.shared.start()      // automatic updates (Sparkle); off for dev/test runs
        // Notch's hand-drawn type for diagrams and notes (Virgil, SIL OFL 1.1, licence in Resources).
        if let u = Bundle.main.url(forResource: "Virgil-Regular", withExtension: "woff2") {
            CTFontManagerRegisterFontsForURL(u as CFURL, .process, nil)
        }
        // Notch's UI type: Plus Jakarta Sans (SIL OFL 1.1, licence in Resources/Fonts), Arun 10 Dec 2026.
        for w in ["Regular", "Medium", "SemiBold", "Bold"] {
            if let u = Bundle.main.url(forResource: "PlusJakartaSans-\(w)", withExtension: "ttf") {
                CTFontManagerRegisterFontsForURL(u as CFURL, .process, nil)
            }
        }
        overlay = OverlayController()
        agent = Agent(overlay: overlay)
        Sounds.isSpeaking = { [weak agent] in agent?.speaking ?? false }
        // Everyday Dynamic Island features.
        let notes = NotesModule()
        let agents = AgentsModule()
        agents.onDone = { [weak self] job in
            guard let self else { return }
            // said once: the finish card is the whole announcement (no chat line, no voice: background work is silent)
            JobCards.shared.islandBottom = { [weak self] in self?.notch.islandBottomY }
            JobCards.shared.show(job, agents: agents)        // the finish card: summary, files, next steps
        }
        if let goal = ProcessInfo.processInfo.environment["NOTCH_AGENT_TEST"] {
            // Dev: run one background agent, log its progress, report the output (nothing is opened).
            setvbuf(stdout, nil, _IONBF, 0)
            agents.onDone = { job in
                print("AGENT \(job.state) in \(Int(Date().timeIntervalSince(job.started)))s, \(job.stepCount) steps, output: \(job.output?.path ?? "none")")
                print("AGENT result: \(job.result.prefix(300))")
                NSApp.terminate(nil)
            }
            print("AGENT " + agents.start(goal))
            var last = ""
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                MainActor.assumeIsolated { if let j = agents.jobs.first, j.step != last { last = j.step; print("AGENT step: \(j.step)") } }
            }
        }
        for m in [agents, NowPlayingModule(), CalendarModule(), TimersModule(), FocusModule(), notes, WeatherModule(), RemindersModule(),
                  SystemModule(), TimeTrackingModule(), DownloadsModule(), ShelfModule(), ClipboardModule(),
                  DictationModule(), VolumeModule(), PlacesModule(), RoutinesModule(agents: agents), CodeSessionsModule(announce: { _ in })   /* silent: sessions show quietly in the notch and Home, never spoken */, UsageModule(), AwaySummaryModule(), TeleprompterModule(), MirrorModule(), LiveActivitiesModule(), NotificationsModule(), ClaudeApprovalsModule(), RecapModule(), ActionLogModule(), TrustModule(looking: { [weak self] in self?.agent.lookingAt }), GrowthModule(), ShortcutsModule(), ReviewModule(), LessonsModule(replay: { [weak self] l, els in
                    guard let self, let scr = NSScreen.main else { return }
                    self.agent.announce("Replaying: \(l.title)")
                    _ = self.overlay.show(spec: ["elements": els], mapping: ScreenMapping(displayFrame: scr.notchFrame, shotWidth: l.shotWidth, shotHeight: l.shotHeight))
                  })] as [any NotchModule] {
            ModuleCenter.shared.register(m)
        }
        // Doing things WITH the user on the real web and on Google Maps (its own clean Chrome window).
        ModuleCenter.shared.register(WebGuideModule())
        ModuleCenter.shared.register(CaptureModule())
        let plan = PlanModule(); plan.overlay = overlay
        ModuleCenter.shared.register(plan)
        let triggers = TriggersModule()
        triggers.onFire = { [weak self] request in
            guard let self else { return }
            // the user's own trigger: its steps run without asking, but never borrow that for a task already running
            if !self.agent.taskRunning { self.agent.preapproved = true }
            self.agent.ask(request)
        }
        ModuleCenter.shared.register(triggers)
        if ProcessInfo.processInfo.environment["NOTCH_PROMPTSIZE"] != nil {
            // Dev: how many characters each part of a round's instructions takes (sizes only, never the text).
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                let parts: [(String, String)] = [("P1", Agent.promptP1), ("P2", Agent.promptP2), ("P3", Agent.promptP3), ("P5", Agent.promptP5),
                    ("P6", Agent.promptP6), ("P7", Agent.promptP7), ("privacy", Privacy.promptRules), ("tail", Agent.subscriptionTail),
                    ("commands", Agent.commandPrompt), ("memory", Memory.context()), ("schema", SubscriptionClient.orderedSchemaText),
                    ("refs(empty q)", Agent.references(for: "what is this"))]
                for (n, t) in parts { print("PROMPTSIZE \(n) \(t.count) chars ~\(t.count / 4) tok") }
                NSApp.terminate(nil)
            }
        }
        if ProcessInfo.processInfo.environment["NOTCH_TALKKEYS_TEST"] != nil {
            let ok = TalkKeys.selfTest(); fflush(stdout); exit(ok ? 0 : 1)
        }
        AgentBridge.shared.start()
        if let f = ProcessInfo.processInfo.environment["NOTCH_INSTANT_CASES"] {
            // Dev: which instant command each line of a file maps to (no action is taken), with timing, then quit.
            let lines = (try? String(contentsOfFile: f, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
            Instant.warm()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                for l in lines where !l.trimmingCharacters(in: .whitespaces).isEmpty {
                    let t0 = DispatchTime.now().uptimeNanoseconds
                    let h = Instant.match(l)
                    let us = (DispatchTime.now().uptimeNanoseconds - t0) / 1000
                    print("INSTANT-TEST\t\(l)\t\(h?.command ?? "claude")\t\(h?.args ?? "")\t\(us)us")
                }
                fflush(stdout); exit(0)
            }
        }
        if let d = ProcessInfo.processInfo.environment["NOTCH_LIVEMARKS_TEST"] {
            Task { @MainActor in await LiveMarks.benchmark(d); fflush(stdout); exit(0) }
            return
        }
        if let r = ProcessInfo.processInfo.environment["NOTCH_LIVEMARKS_E2E"] {
            // Dev: picture now, marks drawn 3 s later at "title,x,y,w,h|…" (display points), then their places twice a second.
            setvbuf(stdout, nil, _IONBF, 0)
            Task { @MainActor in
                if let p = ProcessInfo.processInfo.environment["NOTCH_E2E_PID"].flatMap(Int32.init) { self.agent.setTargetForTests(NSRunningApplication(processIdentifier: p)) }
                let (_, m) = await self.agent.captureForTests()
                guard let m else { print("E2E no picture"); exit(1) }
                print("E2E picture taken ref=\(m.ref != nil) display=\(Int(m.displayFrame.width))x\(Int(m.displayFrame.height)) points per pixel \(m.pointsPerPixelX)")
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                let els: [JSON] = r.split(separator: "|").map { q in
                    let v = q.split(separator: ",").map(String.init), k = Double(1 / m.pointsPerPixelX)
                    return ["type": "highlight", "title": v[0], "x": (Double(v[1])! - Double(m.offset.x)) * k, "y": (Double(v[2])! - Double(m.offset.y)) * k, "width": Double(v[3])! * k, "height": Double(v[4])! * k]
                }
                _ = self.overlay.show(spec: ["elements": els], mapping: m)
                let c0 = clock(), w0 = Date()
                for _ in 0..<150 { try? await Task.sleep(nanoseconds: 80_000_000); print("E2E \(String(format: "%.3f", Date().timeIntervalSince1970)) \(self.overlay.marksNow) panel=\(Int(self.overlay.panel?.frame.width ?? 0))") }
                print("E2E cpu while marks are up: \(String(format: "%.1f", Double(clock() - c0) / Double(CLOCKS_PER_SEC) / Date().timeIntervalSince(w0) * 100))% of one core"); exit(0)
            }
            return
        }
        if let r = ProcessInfo.processInfo.environment["NOTCH_SCROLL_TEST"] {
            // Dev: "pid,down|up": the real scroll step on that app's window, then quit.
            let v = r.split(separator: ",").map(String.init)
            Task { @MainActor in
                MacStep.target = NSRunningApplication(processIdentifier: pid_t(v[0]) ?? 0)
                let t = Date()
                let (msg, _) = await MacStep(["kind": "scroll", "value": v[1]])!.perform(mapping: nil)
                print("SCROLL-TEST \(Int(Date().timeIntervalSince(t) * 1000)) ms: \(msg.prefix(60))"); fflush(stdout); exit(0)
            }
            return
        }
        if let q = ProcessInfo.processInfo.environment["NOTCH_FASTCLICK_FILE"] {
            // Dev: "picture.png|thing|thing…": what the installed helper answers. Nothing is captured or clicked.
            let v = q.split(separator: "|").map(String.init)
            Task { @MainActor in
                print("FASTCLICK-TEST state \(FastClicks.shared.state) canRun \(FastClicks.canRun)")
                if ProcessInfo.processInfo.environment["NOTCH_FASTCLICK_DOWNLOAD"] == "1" {
                    FastClicks.shared.turnOn(); let t = Date()
                    while Date().timeIntervalSince(t) < 500 { if case .failed(let w) = FastClicks.shared.state { print("download failed: \(w)"); break }; if FastClicks.shared.state == .ready { print("downloaded and checked in \(Int(Date().timeIntervalSince(t))) s"); break }; try? await Task.sleep(nanoseconds: 500_000_000) }
                }
                let png = FileManager.default.contents(atPath: v[0]) ?? Data()
                for c in v.dropFirst() { let t = Date(); let p = await FastClicks.shared.find(c, in: png); print("FASTCLICK-TEST '\(c)' -> \(p.map { String(format: "%.3f,%.3f", $0.x, $0.y) } ?? "not there") \(Int(Date().timeIntervalSince(t) * 1000)) ms") }
                if ProcessInfo.processInfo.environment["NOTCH_FASTCLICK_DELETE"] == "1" { FastClicks.shared.turnOff(); print("FASTCLICK-TEST after turning off: \(FastClicks.shared.state)") }
                fflush(stdout); exit(0)
            }
            return
        }
        if let k = ProcessInfo.processInfo.environment["NOTCH_COMBOS_TEST"] {
            print("COMBOS \(AgentBridge.combos(k).map { $0.sorted() })"); fflush(stdout); exit(0)
        }
        if let d = ProcessInfo.processInfo.environment["NOTCH_TEXTCLICK_TEST"] {
            Task { @MainActor in await TextClick.benchmark(d); fflush(stdout); exit(0) }
        }
        if let q = ProcessInfo.processInfo.environment["NOTCH_MENU_TEST"] {
            // Dev: list the menu items of a running app (by bundle id) and the one a phrase would press. Presses nothing.
            let parts = q.components(separatedBy: "|")
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: parts[0]).first {
                let t0 = Date()
                let items = QuickClick.menuItems(of: app)
                print("MENU-TEST \(items.count) items in \(Int(Date().timeIntervalSince(t0) * 1000)) ms; with disabled: \(QuickClick.menuItems(of: app, includeDisabled: true).count)")
                for phrase in parts.dropFirst() {
                    let qn = QuickClick.normalize(phrase)
                    print("MENU-TEST (incl. disabled) '\(phrase)' -> \(QuickClick.menuItems(of: app, includeDisabled: true).filter { QuickClick.normalize($0.title) == qn }.map(\.path))")
                }
                for phrase in parts.dropFirst() {
                    let qn = QuickClick.normalize(phrase)
                    let hits = items.filter { QuickClick.normalize($0.title) == qn }
                    print("MENU-TEST '\(phrase)' -> \(hits.map(\.path))")
                }
            } else { print("MENU-TEST app not running") }
            fflush(stdout); exit(0)
        }
        if ProcessInfo.processInfo.environment["NOTCH_AXCHECK"] != nil {
            // Dev: which permissions this copy has, then quit.
            print("AXCHECK accessibility=\(AXIsProcessTrusted()) input=\(MacStep.canControlInput) listen=\(CGPreflightListenEventAccess()) screen=\(CGPreflightScreenCaptureAccess()) path=\(Bundle.main.bundlePath)")
            fflush(stdout); NSApp.terminate(nil)
        }
        if let f = ProcessInfo.processInfo.environment["NOTCH_SNAP_FILE"] {
            // Dev: what Apple's sound classifier hears in a file, then quit.
            for l in SoundListener.classify(file: URL(fileURLWithPath: f)) { print("SOUND \(l)") }
            fflush(stdout); NSApp.terminate(nil)
        }
        WebGuide.shared.overlay = overlay
        WebGuide.shared.places = ModuleCenter.shared.modules.first { $0.id == "places" } as? PlacesModule
        Instant.warm()
        ScreenText.warmUp()                // the first "what's on my screen" doesn't wait for the text model
        notch = NotchController(agent: agent)
        if Self.hidden { notch.window.alphaValue = 0 }         // test copies stay invisible (snapshots still render)
        if ProcessInfo.processInfo.environment["NOTCH_HOVER_TEST"] == "1" { notch.runHoverTest() }
        // swipe on the closed notch: sideways = next/previous track, up/down = volume
        if !Self.devRun, let w = notch.window { NotchGestures.install(window: w, closed: { [weak self] in !(self?.notch.ui.expanded ?? true) }) }
        overlay.avoidRect = { [weak self] in
            guard let self, self.notch.ui.expanded, let p = self.overlay.panel else { return nil }
            let w = self.notch.window.frame
            return CGRect(x: w.minX - p.frame.minX, y: p.frame.maxY - w.maxY, width: w.width, height: w.height)
        }
        // Stickies are kept on Home (Notes), and can be put back on the screen from there.
        overlay.onSticky = { el in notes.save(title: el.title, body: el.body, items: el.items) }
        notes.onShow = { [weak self] n in
            guard let self else { return }
            self.notch.collapse(force: true)
            self.overlay.showSticky(title: n.title, body: n.body, items: n.items.map { ($0.done ? "✓ " : "") + $0.text })
        }
        agent.onBeforeSteps = { [weak self] in self?.notch.collapse(force: true) }
        notch.onMark = { [weak self] in self?.startMarking() }
        notch.onMicToggle = { [weak self] in self?.toggleMic() }
        notch.onLiveToggle = { [weak self] in self?.toggleLive() }
        // Whatever happens inside the recorder, "Listening" always ends with it.
        dictation.onSessionEnded = { [weak self] in
            guard let self, self.agent.phase == .listening else { return }
            self.agent.phase = .idle
            self.agent.liveTranscript = ""
            self.idleSince = Date()
        }
        // Esc stops listening or live chat from anywhere.
        let esc: (NSEvent) -> Bool = { [weak self] e in
            guard e.keyCode == 53, let self else { return false }
            // Our own synthetic Esc (a step the agent is running) must never stop the agent.
            if let src = e.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID), src == Int64(getpid()) { return false }
            if self.notch.ui.showOnboarding { self.notch.finishOnboarding(); return true }   // esc always leaves setup
            if self.agent.consent != nil { self.agent.resolveConsent(.deny); return true }
            if self.agent.approval != nil { self.agent.resolveApproval(false); return true }
            if self.agent.liveChat { self.endLive(); return true }
            if self.agent.phase == .listening { self.cancelListening(); return true }
            if self.agent.phase == .thinking || self.agent.phase == .acting { self.agent.stop(); return true }
            // first esc: stop talking/drawing (keep what's drawn); second esc: clear it
            if self.agent.speaking || self.overlay.isPlaying || self.agent.narrator.isSpeaking { self.agent.interrupt(); return true }
            if self.overlay.hasDrawings { self.overlay.clear(); return true }      // esc clears explanations
            return false
        }
        if !Self.devRun {
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { e in MainActor.assumeIsolated { _ = esc(e) } }
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in MainActor.assumeIsolated { esc(e) ? nil : e } }
        }
        ModuleCenter.shared.onAskAboutFiles = { [weak self] urls in
            guard let self, !urls.isEmpty else { return }
            self.agent.attachments = urls
            self.notch.ui.tab = .chat
            self.notch.expand()
        }
        // "Quiz me" (and any module that wants Home shown): open the panel on Home.
        NotificationCenter.default.addObserver(forName: ReviewModule.openHome, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { guard let self, !AppDelegate.devRun else { return }; self.notch.ui.tab = .home; self.notch.expand() }
        }
        // Keep the marked area outlined on screen until it has been used.
        agent.$markedRegion
            .receive(on: DispatchQueue.main)
            .sink { [weak self] r in self?.overlay.setMarked(r?.rect, display: r?.display, path: r == nil ? [] : (self?.marker.lastPath ?? [])) }
            .store(in: &bag)
        // ⌃⌥M anywhere: mark an area of the screen.
        let markKey: (NSEvent) -> Bool = { e in
            e.keyCode == 46 && e.modifierFlags.intersection(.deviceIndependentFlagsMask).isSuperset(of: [.control, .option])
        }
        // ⌃⌥R anywhere: read with me (notes beside equations while reading a paper).
        let readKey: (NSEvent) -> Bool = { e in
            e.keyCode == 15 && e.modifierFlags.intersection(.deviceIndependentFlagsMask).isSuperset(of: [.control, .option])
        }
        // ⌃⌥D anywhere: draw on your own screen.
        let drawKey: (NSEvent) -> Bool = { e in
            e.keyCode == 2 && e.modifierFlags.intersection(.deviceIndependentFlagsMask).isSuperset(of: [.control, .option])
        }
        if !Self.devRun, let g = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            MainActor.assumeIsolated {
                self?.pendingListen?.cancel()            // any key = not push-to-talk
                if markKey(e) { self?.startMarking() }
                if drawKey(e) { self?.toggleDrawing() }
                if readKey(e) { self?.agent.toggleReading() }
            }
        }) { keyMonitors.append(g) }
        if !Self.devRun, let l = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.pendingListen?.cancel() }
            if markKey(e) { MainActor.assumeIsolated { self?.startMarking() }; return nil }
            if drawKey(e) { MainActor.assumeIsolated { self?.toggleDrawing() }; return nil }
            if readKey(e) { MainActor.assumeIsolated { self?.agent.toggleReading() }; return nil }
            return e
        }) { keyMonitors.append(l) }
        if !Self.devRun { setUpStatusItem() }
        setUpPushToTalk()
        // The setup's live demo runs on the user's real screen (the notch steps aside while it draws).
        notch.onboarding.runDemo = { [weak self] in
            guard let self else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                self.notch.ui.showOnboarding = true
                self.agent.ask("This is my first time using Notch. Take one look at my screen and show me one genuinely useful or interesting thing about what I have open: one short spoken sentence, mark it with the right pen, and add one small visual beside it if it helps. Be warm and specific, like a friend sitting next to me.")
            }
        }
        NotificationCenter.default.addObserver(forName: .init("NotchStartOnboarding"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.notch.startOnboarding() }
        }
        // First run: setup inside the notch (skipped for dev test runs).
        let devRun = ProcessInfo.processInfo.environment.keys.contains { $0.hasPrefix("NOTCH_") && $0 != "NOTCH_LOG" }
        if !OnboardingModel.done && !devRun {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.notch.startOnboarding() }
        }

        // Dev hook: NOTCH_ASK="..." sends one request at launch (used for tests).
        if let dir = ProcessInfo.processInfo.environment["NOTCH_FILM_DIR"] {
            // Dev: film the zoom morph at the moment it starts.
            OverlayController.onMorph = {
                for (i, t) in [0.12, 0.3, 0.6, 1.3].enumerated() {
                    DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                        Task {
                            guard let c = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true), let d = c.displays.first else { return }
                            let cfg = SCStreamConfiguration(); cfg.width = d.width; cfg.height = d.height
                            if let img = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: d, excludingWindows: []), configuration: cfg) {
                                try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/morph-\(i).png"))
                                print("MORPH shot \(i)")
                            }
                        }
                    }
                }
            }
        }
        DemoStage.showIfAsked()
        if let path = ProcessInfo.processInfo.environment["NOTCH_RECORD"] {
            setvbuf(stdout, nil, _IONBF, 0)
            let secs = Double(ProcessInfo.processInfo.environment["NOTCH_RECORD_SECONDS"] ?? "60") ?? 60
            if #available(macOS 15.0, *) {
                Task { await DemoRecorder.shared.record(to: URL(fileURLWithPath: path), seconds: secs,
                                                        quitAfter: ProcessInfo.processInfo.environment["NOTCH_RECORD_QUIT"] == "1") }
            } else { print("REC needs macOS 15") }
        }
        if let script = ProcessInfo.processInfo.environment["NOTCH_ASK_SCRIPT"] {
            // "t|step;;t|step": run in order. UI steps (<home>, <settings>…) happen at time t; questions and <stage …>
            // also wait until Notch has finished the previous answer and stopped talking, like a person would.
            notch.ignoreOutsideClicks = true
            let steps: [(Double, String)] = script.components(separatedBy: ";;").compactMap { step in
                let parts = step.split(separator: "|", maxSplits: 1).map(String.init)
                guard parts.count == 2, let t = Double(parts[0].trimmingCharacters(in: .whitespaces)) else { return nil }
                return (t, parts[1].trimmingCharacters(in: .whitespaces))
            }
            let started = Date()
            Task { @MainActor [weak self] in
                for (t, q) in steps {
                    guard let self else { return }
                    let wait = t - Date().timeIntervalSince(started)
                    if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
                    if q.hasPrefix("<pause ") {               // <pause 6>: hold what is on screen for 6 s
                        let secs = Double(q.dropFirst(7).dropLast()) ?? 3
                        try? await Task.sleep(nanoseconds: UInt64(secs * 1e9)); continue
                    }
                    let ui = q.hasPrefix("<") && !q.hasPrefix("<stage ") && q != "<wait>" && !q.hasPrefix("<type ") && !q.hasPrefix("<pick ") && !q.hasPrefix("<voice ")
                    if !ui {
                        while self.agent.phase != .idle || self.agent.isSpeaking { try? await Task.sleep(nanoseconds: 400_000_000) }
                        try? await Task.sleep(nanoseconds: 1_400_000_000)
                    }
                    print(String(format: "ASK at %.1fs: %@", Date().timeIntervalSince(started), q))
                    switch q {
                    case "<home>": self.notch.ui.showSettings = false; self.notch.ui.tab = .home; self.notch.expand()
                    case "<close>": self.notch.ui.showSettings = false; self.notch.collapse()
                    case "<onboard>": self.notch.startOnboarding()
                    case "<finish>": self.notch.finishOnboarding()
                    case "<settings>": self.notch.expand(); self.notch.ui.showSettings = true
                    case "<stop>": self.agent.stop()
                    case "<wait>": break                     // only waits until Notch is idle (above)
                    case "<clear>": self.overlay.clearAll()
                    case "<newchat>": self.agent.newConversation()      // a new topic: the ask bar opens short, the question is the focus
                    case "<wait-agent>":                     // until every background agent has finished (max 8 min)
                        let agents = ModuleCenter.shared.modules.compactMap { $0 as? AgentsModule }.first
                        let appear = Date().addingTimeInterval(60)          // the agent starts a few seconds after the choice
                        while let agents, agents.jobs.isEmpty, Date() < appear { try? await Task.sleep(nanoseconds: 500_000_000) }
                        let until = Date().addingTimeInterval(480)
                        while let agents, !agents.running.isEmpty, Date() < until { try? await Task.sleep(nanoseconds: 500_000_000) }
                    case "<open-agent>":                     // the finished agent's page, shown on the stage (other apps aren't recorded)
                        if let job = ModuleCenter.shared.modules.compactMap({ $0 as? AgentsModule }).first?.jobs.first,
                           let out = job.output { JobCards.shared.hide(); self.overlay.clearAll(); DemoStage.open(out) }
                    default:
                        if q.hasPrefix("<heard ") { self.notch.onboarding.heard(String(q.dropFirst(7).dropLast())) }
                        else if q.hasPrefix("<type ") {
                            // the question typed into the ask bar on camera, like a person would, then sent
                            let text = String(q.dropFirst(6).dropLast())
                            self.notch.ui.showSettings = false; self.notch.ui.tab = .chat; self.notch.ui.draft = ""
                            self.notch.expand()
                            try? await Task.sleep(nanoseconds: 700_000_000)
                            for ch in text {
                                self.notch.ui.draft.append(ch)
                                try? await Task.sleep(nanoseconds: UInt64((ch == " " ? 0.07 : 0.045) * 1e9))
                            }
                            try? await Task.sleep(nanoseconds: 700_000_000)
                            self.notch.ui.draft = ""
                            self.notch.collapse()
                            self.agent.ask(text)
                            try? await Task.sleep(nanoseconds: 2_500_000_000)
                        }
                        else if q.hasPrefix("<voice ") {
                            // push to talk on camera: the hotkey is held, a recorded question plays through the real
                            // listening state (orb moving with the voice, words appearing), then it is asked.
                            // "<voice clips/q1.m4a|What the clip says>" (path relative to the stage folder, or absolute)
                            let bits = String(q.dropFirst(7).dropLast()).split(separator: "|", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
                            let text = bits.count > 1 ? bits[1] : ""
                            let base = (ProcessInfo.processInfo.environment["NOTCH_STAGE"].map { URL(fileURLWithPath: $0).deletingLastPathComponent() }) ?? URL(fileURLWithPath: NSHomeDirectory())
                            let url = bits[0].hasPrefix("/") ? URL(fileURLWithPath: bits[0]) : base.appendingPathComponent(bits[0])
                            self.agent.interrupt()
                            self.agent.liveTranscript = ""
                            self.agent.phase = .listening
                            Sounds.play(.listenStart)
                            try? await Task.sleep(nanoseconds: 450_000_000)
                            if let player = try? AVAudioPlayer(contentsOf: url) {
                                self.demoVoice = player
                                player.isMeteringEnabled = true
                                player.play()
                                let words = text.split(separator: " ").map(String.init)
                                let dur = max(0.5, player.duration)
                                while player.isPlaying {
                                    player.updateMeters()
                                    let db = Double(player.averagePower(forChannel: 0))
                                    let lvl = CGFloat(max(0, min(1, (db + 50) / 45)))
                                    self.notch.ui.audioLevel = lvl; self.overlay.model.audioLevel = lvl
                                    let shown = min(words.count, Int((player.currentTime / dur * 1.12 * Double(words.count)).rounded(.up)))
                                    self.agent.liveTranscript = words.prefix(shown).joined(separator: " ")
                                    try? await Task.sleep(nanoseconds: 33_000_000)
                                }
                            }
                            self.agent.liveTranscript = text
                            self.notch.ui.audioLevel = 0; self.overlay.model.audioLevel = 0
                            try? await Task.sleep(nanoseconds: 350_000_000)
                            Sounds.play(.listenStop)
                            self.agent.phase = .idle
                            self.agent.liveTranscript = ""
                            self.agent.ask(text)
                            try? await Task.sleep(nanoseconds: 2_500_000_000)
                        }
                        else if q.hasPrefix("<pick ") {
                            // tap one of the choice chips on the answer card (it shows pressed, then is asked)
                            let text = String(q.dropFirst(6).dropLast())
                            let steps = self.agent.nextSteps
                            let choice = Int(text).flatMap { $0 >= 1 && $0 <= steps.count ? steps[$0 - 1] : nil }   // <pick 2> = the 2nd chip
                                ?? steps.first { $0.localizedCaseInsensitiveContains(text) } ?? text
                            try? await Task.sleep(nanoseconds: 1_200_000_000)
                            self.notch.ui.pressedChip = choice
                            try? await Task.sleep(nanoseconds: 450_000_000)
                            self.notch.ui.pressedChip = nil
                            self.notch.ui.peekText = nil
                            self.agent.askNext(choice)
                            try? await Task.sleep(nanoseconds: 2_500_000_000)
                        }
                        else if q.hasPrefix("<stage ") { self.overlay.clearAll(); DemoStage.load(String(q.dropFirst(7).dropLast())) }
                        else {
                            self.agent.ask(q)
                            try? await Task.sleep(nanoseconds: 2_500_000_000)    // let it start before the next step checks
                        }
                    }
                }
            }
        }
        if ProcessInfo.processInfo.environment["NOTCH_OPEN_HOME"] == "1" {
            // Dev: open Home on the real screen (with NOTCH_GLASS=1 and NOTCH_SHOT_AFTER, photographs real Liquid Glass).
            setvbuf(stdout, nil, _IONBF, 0)
            notch.ignoreOutsideClicks = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.notch.expand() }
        }
        if let after = ProcessInfo.processInfo.environment["NOTCH_SHOT_AFTER"].flatMap(Double.init),
           let dir = ProcessInfo.processInfo.environment["NOTCH_FILM_DIR"] {
            // Dev: photograph the whole screen (everything, incl. Notch's drawings) at these times.
            let times = ProcessInfo.processInfo.environment["NOTCH_SHOT_TIMES"].map { $0.split(separator: ",").compactMap { Double($0) } } ?? [after, after + 8, after + 16]
            for (i, t) in times.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                    Task {
                        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                              let display = content.displays.first else { print("SHOT failed"); return }
                        let cfg = SCStreamConfiguration()
                        cfg.width = display.width; cfg.height = display.height
                        let filter = SCContentFilter(display: display, excludingWindows: [])
                        do {
                            let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
                            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?
                                .write(to: URL(fileURLWithPath: dir + "/shot-\(i).png"))
                            print("SHOT \(i) saved")
                        } catch { print("SHOT \(i) failed: \(error.localizedDescription)") }
                    }
                }
            }
        }
        if let t = ProcessInfo.processInfo.environment["NOTCH_CLICK_DIAGRAM_AFTER"].flatMap(Double.init) {
            // Dev (live): click box #2 of the diagram on screen with a real mouse click, like the user would.
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in
                let want = ProcessInfo.processInfo.environment["NOTCH_CLICK_KIND"].flatMap(OverlayElement.Kind.init(rawValue:))
                guard let self, let d = self.overlay.model.elements.last(where: { (want.map { [$0] } ?? [.diagram, .graphic, .explainer]).contains($0.kind) && (DiagramHit.frames[$0.id]?.count ?? 0) > 1 }),
                      let frames = DiagramHit.frames[d.id], frames.count > 1, let panel = self.overlay.panel else { print("LIVECLICK no diagram on screen"); return }
                let box = frames[1]
                let primaryH = NSScreen.screens.first?.frame.height ?? 0
                let pt = CGPoint(x: panel.frame.minX + box.rect.midX, y: (primaryH - panel.frame.maxY) + box.rect.midY)
                print("LIVECLICK moving to \(box.label) at \(Int(pt.x)),\(Int(pt.y))")
                CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left)?.post(tap: .cghidEventTap)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left)?.post(tap: .cghidEventTap)
                    CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left)?.post(tap: .cghidEventTap)
                    print("LIVECLICK clicked \(box.label)")
                }
            }
        }
        if let urls = ProcessInfo.processInfo.environment["NOTCH_READ_TEST"] {
            // Dev: read pages invisibly and print what came back (touches nothing on screen).
            setvbuf(stdout, nil, _IONBF, 0)
            Task { @MainActor in
                for u in urls.components(separatedBy: "||") {
                    let t0 = Date()
                    let (msg, failed) = await MacStep.readPage(u)
                    print("READ \(u) failed=\(failed) \(String(format: "%.1f", Date().timeIntervalSince(t0)))s chars=\(msg.count) :: \(msg.prefix(260).replacingOccurrences(of: "\n", with: " / "))")
                }
                NSApp.terminate(nil)
            }
            return
        }
        if ProcessInfo.processInfo.environment["NOTCH_AX_TEST"] == "1" {
            // Dev: act on TextEdit while it sits BEHIND the user's app: type into it and press its Bold button through
            // Accessibility; prove the pointer and the front app didn't change.
            setvbuf(stdout, nil, _IONBF, 0)
            Task { @MainActor in
                let doc = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("notch-ax-test.rtf")
                try? "".data(using: .utf8)?.write(to: doc)
                let frontApp = NSWorkspace.shared.frontmostApplication
                guard let te = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else { print("AXTEST no TextEdit"); NSApp.terminate(nil); return }
                let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
                guard let app = try? await NSWorkspace.shared.open([doc], withApplicationAt: te, configuration: cfg) else { print("AXTEST open failed"); NSApp.terminate(nil); return }
                var wins = 0
                for _ in 0..<20 {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    var w: AnyObject?; AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute as CFString, &w)
                    wins = (w as? [AnyObject])?.count ?? 0; if wins > 0 { break }
                }
                frontApp?.activate()
                try? await Task.sleep(nanoseconds: 800_000_000)
                let front0 = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
                let mouse0 = NSEvent.mouseLocation
                MacStep.target = app
                let typed = MacStep.axInsert("Hello from Notch, typed without your keyboard.", onlyWindowTitled: "notch-ax-test")
                try? await Task.sleep(nanoseconds: 300_000_000)
                // read it back
                let axApp = AXUIElementCreateApplication(app.processIdentifier)
                var v: AnyObject?
                func findText(_ e: AXUIElement, _ d: Int) { if v != nil || d > 10 { return }
                    var r: AnyObject?; AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &r)
                    var t: AnyObject?; AXUIElementCopyAttributeValue(e, kAXTitleAttribute as CFString, &t)
                    if (r as? String) == "AXWindow", !((t as? String) ?? "").contains("notch-ax-test") { return }   // only our test window
                    if (r as? String) == "AXTextArea" { AXUIElementCopyAttributeValue(e, kAXValueAttribute as CFString, &v); return }
                    var c: AnyObject?; AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &c)
                    for k in (c as? [AnyObject] ?? []) { findText(k as! AXUIElement, d + 1) } }
                findText(axApp, 0)
                let mouse1 = NSEvent.mouseLocation
                print("AXTEST windows=\(wins) typed=\(typed) text=\"\((v as? String) ?? "")\" mouseMoved=\(hypot(mouse1.x - mouse0.x, mouse1.y - mouse0.y) > 1) front before=\(front0) after=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
                if ProcessInfo.processInfo.environment["NOTCH_AX_READ"] == "1" {
                    let (msg, failed) = await MacStep.readPage("https://example.com")
                    print("READTEST failed=\(failed) front=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?") \(msg.prefix(220).replacingOccurrences(of: "\n", with: " / "))")
                }
                app.terminate()
                try? FileManager.default.removeItem(at: doc)
                NSApp.terminate(nil)
            }
            return
        }
        if let dir = ProcessInfo.processInfo.environment["NOTCH_EXPLORE_TEST"] {
            DevExploreTest.run(dir: dir, question: ProcessInfo.processInfo.environment["NOTCH_EXPLORE_Q"] ?? "How does a jet engine work? Explain it.")
            return
        }
        if let list = ProcessInfo.processInfo.environment["NOTCH_STT2_TEST"], #available(macOS 26, *) {
            // Dev: the recognizer Notch really uses, fed files at real speed. For each: what it had at release, how long
            // the final text took after release, and when the final wording first appeared. No microphone, no action.
            setvbuf(stdout, nil, _IONBF, 0)
            Task { @MainActor in
                for wav in list.split(separator: "|").map(String.init) {
                    guard let st = await ModernSpeechStream.make(), let f = try? AVAudioFile(forReading: URL(fileURLWithPath: wav)) else { print("STT2 unavailable"); continue }
                    let t0 = Date(); var seen: [(Double, String)] = []; let lock = NSLock()
                    st.onUpdate = { t in lock.withLock { seen.append((Date().timeIntervalSince(t0), t)) } }
                    while let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 1024), (try? f.read(into: buf)) != nil, buf.frameLength > 0 {
                        st.append(buf)
                        try? await Task.sleep(nanoseconds: UInt64(Double(buf.frameLength) / f.processingFormat.sampleRate * 1e9))
                    }
                    let rel = Date().timeIntervalSince(t0), had = st.text
                    let fin = await st.finish(), end = Date().timeIntervalSince(t0)
                    func n(_ x: String) -> String { x.lowercased().filter { $0.isLetter || $0.isNumber } }
                    let first = lock.withLock { seen.first { n($0.1) == n(fin) }?.0 }
                    print("STT2\t\((wav as NSString).lastPathComponent)\tfinal_after_release_ms=\(Int((end - rel) * 1000))\tsame_at_release=\(n(had) == n(fin))\tfirst_right_vs_release_ms=\(first.map { String(Int(($0 - rel) * 1000)) } ?? "-")\tupdates=\(seen.count)\thad=\(had)\tfinal=\(fin)")
                }
                exit(0)
            }
            return
        }
        if let wav = ProcessInfo.processInfo.environment["NOTCH_STT_TEST"] {
            // Dev: how long after "keys released" (endAudio) does the final transcript arrive?
            setvbuf(stdout, nil, _IONBF, 0)
            let rec = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))!
            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true; req.taskHint = .dictation; req.addsPunctuation = true
            if rec.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
            var ended = Date.distantFuture
            var lastPartial = ""
            sttTask = rec.recognitionTask(with: req) { r, e in
                if let r {
                    if !r.isFinal { lastPartial = r.bestTranscription.formattedString }
                    if r.isFinal {
                        print("STT final after release: \(String(format: "%.2f", Date().timeIntervalSince(ended)))s\nSTT final:   \(r.bestTranscription.formattedString)\nSTT partial: \(lastPartial)")
                        NSApp.terminate(nil)
                    }
                }
                if let e { print("STT error \(e)"); NSApp.terminate(nil) }
            }
            Task { @MainActor in
                guard let f = try? AVAudioFile(forReading: URL(fileURLWithPath: wav)),
                      let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 2400) else { NSApp.terminate(nil); return }
                while (try? f.read(into: buf)) != nil, buf.frameLength > 0 {      // feed in real time, like a live mic
                    req.append(buf)
                    try? await Task.sleep(nanoseconds: UInt64(Double(buf.frameLength) / f.processingFormat.sampleRate * 1e9))
                }
                ended = Date(); req.endAudio()
                print("STT released; partial so far: \(lastPartial)")
            }
            return
        }
        if let dir = ProcessInfo.processInfo.environment["NOTCH_VOICE_SAMPLES"] {
            // Dev: one sample line in every voice, saved to files (nothing plays).
            setvbuf(stdout, nil, _IONBF, 0)
            Task { @MainActor in
                let line = "Hi, I'm Notch. See this line in the paper? It just means each word looks at every other word, and decides which ones matter most."
                for (id, name) in LocalVoice.voices {
                    LocalVoice.shared.voice = id
                    if let c = await LocalVoice.shared.clip(line) {
                        try? c.audio.write(to: URL(fileURLWithPath: dir + "/Built-in - \(name.split(separator: " ").first ?? "").wav"))
                        print("SAMPLE \(name) ok")
                    } else { print("SAMPLE \(name) failed") }
                }
                LocalVoice.shared.voice = "af_heart"
                if let c = await CloudVoice.shared.clip(line) {
                    try? c.audio.write(to: URL(fileURLWithPath: dir + "/Premium - Sarah (ElevenLabs).mp3")); print("SAMPLE premium ok")
                }
                NSApp.terminate(nil)
            }
            return
        }
        if let out = ProcessInfo.processInfo.environment["NOTCH_VOICE_TEST"] {
            // Dev: fetch one line from the cloud voice and save it (nothing is played).
            setvbuf(stdout, nil, _IONBF, 0)
            Task { @MainActor in
                let text = "Think of a library search: your question is the query, each book's label is a key, and the book itself is the value."
                let t0 = Date()
                print("VOICE engine=\(Narrator.engine)")
                func rss() -> Int { var i = mach_task_basic_info(); var n = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / 4)
                    _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &n) } }
                    return Int(i.resident_size) / 1_000_000 }
                print("VOICE rss before \(rss()) MB")
                _ = await Narrator.render("Warming up.")
                print("VOICE loaded in \(String(format: "%.2f", Date().timeIntervalSince(t0)))s, rss \(rss()) MB")
                let t1 = Date()
                if let c = await Narrator.render(text) {
                    print("VOICE warm line in \(String(format: "%.2f", Date().timeIntervalSince(t1)))s, rss \(rss()) MB")
                    try? c.audio.write(to: URL(fileURLWithPath: out))
                    print("VOICE ok in \(String(format: "%.2f", Date().timeIntervalSince(t0)))s, \(c.audio.count) bytes, words \(c.words.count): " +
                          c.words.prefix(6).map { "\((text as NSString).substring(with: $0.range))@\(String(format: "%.2f", $0.start))" }.joined(separator: " "))
                } else { print("VOICE failed") }
                NSApp.terminate(nil)
            }
            return
        }
        if let img = ProcessInfo.processInfo.environment["NOTCH_DRY_IMAGE"], let qs = ProcessInfo.processInfo.environment["NOTCH_DRY_QS"] {
            // Dev: ask about a screenshot and print the plan (mode, marks, lines) WITHOUT drawing on the screen.
            setvbuf(stdout, nil, _IONBF, 0)
            Task { @MainActor in
                guard let data = FileManager.default.contents(atPath: img) else { NSApp.terminate(nil); return }
                let ocr = await ScreenText.lines(in: data) ?? ""
                // bench: a fresh (uncached) prompt, optionally pre-warmed while the "user speaks" for 4 s
                let system = (ProcessInfo.processInfo.environment["NOTCH_DRY_QUICK"] == "1" ? Agent.subscriptionQuickPrompt + Agent.commandPrompt : Agent.subscriptionPromptFor(qs)) + (ProcessInfo.processInfo.environment["NOTCH_DRY_NONCE"] == "1" ? "\n(bench \(UUID().uuidString))" : "")
                if ProcessInfo.processInfo.environment["NOTCH_DRY_PREWARM"] == "1" {
                    SubscriptionClient.prewarm(model: "sonnet", system: system)
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    print("TIMING (user finished speaking; asking now)")
                }
                for q in qs.components(separatedBy: "||") {
                    let content: [JSON] = [["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": data.base64EncodedString()]],
                                           ["type": "text", "text": "Screenshot of the user's screen, 1440x900 pixels. App the user is working in: Preview (a PDF)."],
                                           ["type": "text", "text": ocr], ["type": "text", "text": q]]
                    let t0 = Date()
                    let tier = ModelRouter.tier(for: q, round: 0, hasFiles: false)
                    var (model, effort) = ModelRouter.pick(tier, best: "opus", bestEffort: "medium")
                    if let e = ProcessInfo.processInfo.environment["NOTCH_DRY_EFFORT"] { effort = e }
                    if let m = ProcessInfo.processInfo.environment["NOTCH_DRY_MODEL"] { model = m }
                    if let a = try? await SubscriptionClient.ask(model: model, system: system, content: content, effort: effort) {
                        let els = a.ui["elements"] as? [JSON] ?? []
                        print("\nQ: \(q)  [\(model)/\(effort), \(Int(Date().timeIntervalSince(t0)))s]")
                        print("REPLY: \(a.reply)")
                        print("USAGE: \(UsageLog.shared.current.line)"); UsageLog.shared.begin("")
                        print("ANSWER:\n\(a.answer)")
                        for e in els { print(" - \(e["type"] as? String ?? "?") \((e["look"] as? String).map { "[\($0)] " } ?? "")\(((e["say"] as? String) ?? (e["title"] as? String) ?? "").prefix(110))") }
                        if !a.steps.isEmpty { print(" steps: \(a.steps.map { "\($0["kind"] ?? "") \($0["value"] ?? "") @\($0["x"] ?? "-"),\($0["y"] ?? "-")→\($0["x2"] ?? "-"),\($0["y2"] ?? "-")" })") }
                        if let pl = a.ui["places"] as? [String], !pl.isEmpty { print(" places: \(pl.joined(separator: " | "))") }
                        else if Agent.wantsMap(request: qs, reply: a.reply + " " + a.answer),
                                let b = try? await SubscriptionClient.ask(model: "haiku", system: "From the travel answer below, list only the places to pin, in visiting order, as 'Place, Town' in the places field. Reply with one short sentence.",
                                                                           content: [["type": "text", "text": String((a.answer.isEmpty ? a.reply : a.answer).prefix(4000))]], effort: "low"),
                                let pl = b.ui["places"] as? [String], !pl.isEmpty { print(" places: \(pl.joined(separator: " | "))  [fallback]") }
                        if let v = a.visual { print(" visual: \(v["kind"] ?? "?") \(v["title"] ?? "")") }
                    } else { print("\nQ: \(q)  FAILED") }
                }
                NSApp.terminate(nil)
            }
            return
        }
        if let t = ProcessInfo.processInfo.environment["NOTCH_INTERRUPT_AFTER"].flatMap(Double.init) {
            // Dev: interrupt mid-explanation (as esc would) and report what's left running.
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in
                guard let self else { return }
                print("INTERRUPT before speaking=\(self.agent.speaking) playing=\(self.overlay.isPlaying) voice=\(self.agent.narrator.isSpeaking)")
                self.agent.interrupt()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    print("INTERRUPT after speaking=\(self.agent.speaking) playing=\(self.overlay.isPlaying) voice=\(self.agent.narrator.isSpeaking) caption=\(self.overlay.model.caption ?? "nil")")
                }
            }
        }
        if let cmd = ProcessInfo.processInfo.environment["NOTCH_CMD"] {
            // Dev: run one app command (e.g. code.ask) and print its result, then quit.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 6_000_000_000)      // let the sessions module scan first
                let out = await ModuleCenter.shared.run(cmd, args: ProcessInfo.processInfo.environment["NOTCH_CMD_ARGS"] ?? "")
                print("CMD-RESULT: \(out)"); fflush(stdout)
                NSApp.terminate(nil)
            }
        }
        if ProcessInfo.processInfo.environment["NOTCH_GLOW_BENCH"] != nil {
            // Dev: show the acting glow for 12 s (visible), then quit; the caller samples WindowServer CPU.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.overlay.setActing("Bench") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 13) { NSApp.terminate(nil) }
        }
        if let q = ProcessInfo.processInfo.environment["NOTCH_ASK"], !q.isEmpty {
            if ProcessInfo.processInfo.environment["NOTCH_ASK_LIVE"] == "1" { agent.liveChat = true }   // test the conversation-mode rules
            if ProcessInfo.processInfo.environment["NOTCH_ASK_PREWARM"] == "1" { agent.prewarm() }   // test: keys pressed, user talking until NOTCH_ASK_DELAY
            if let q2 = ProcessInfo.processInfo.environment["NOTCH_ASK2"], !q2.isEmpty {
                let delay = Double(ProcessInfo.processInfo.environment["NOTCH_ASK2_DELAY"] ?? "60") ?? 60
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.agent.ask(q2) }
            }
            let askDelay = Double(ProcessInfo.processInfo.environment["NOTCH_ASK_DELAY"] ?? "1.5") ?? 1.5
            DispatchQueue.main.asyncAfter(deadline: .now() + askDelay) { [weak self] in
                if ProcessInfo.processInfo.environment["NOTCH_ASK_NOEXPAND"] != "1" { self?.notch.expand() }
                self?.agent.ask(q)
                if let dir = ProcessInfo.processInfo.environment["NOTCH_SNAPSHOT"], let self {
                    DispatchQueue.main.asyncAfter(deadline: .now() + (Double(ProcessInfo.processInfo.environment["NOTCH_SNAPSHOT_DELAY"] ?? "10") ?? 10)) {
                        Snapshot.run(dir: dir, overlay: self.overlay, notch: self.notch)
                    }
                }
            }
        }
        if let dir = ProcessInfo.processInfo.environment["NOTCH_HOME_TEST"] {
            // Dev: start a timer + a tracking session, then snapshot Home and the live notch.
            Task { @MainActor in
                print(await ModuleCenter.shared.run("timer.start", args: "10m tea"))
                print(await ModuleCenter.shared.run("track.start", args: "client proposal"))
                print(await ModuleCenter.shared.run("timer.list", args: ""))
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                Snapshot.save(self.notch.window.contentView, dir + "/live.png")
                self.notch.expand(); self.notch.ui.tab = .home
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                Snapshot.save(self.notch.window.contentView, dir + "/home.png")
                self.notch.ui.editingHome = true
                try? await Task.sleep(nanoseconds: 900_000_000)
                Snapshot.save(self.notch.window.contentView, dir + "/home-edit.png")
                _ = await ModuleCenter.shared.run("timer.cancel", args: "")
                _ = await ModuleCenter.shared.run("track.stop", args: "")
                fflush(stdout)
                NSApp.terminate(nil)
            }
            return
        }
        if let path = ProcessInfo.processInfo.environment["NOTCH_SPEECH_FILE"] {
            // Dev: transcribe one audio file with the old on-device engine and Apple's new one; print both.
            setvbuf(stdout, nil, _IONBF, 0)
            Task { @MainActor in
                let url = URL(fileURLWithPath: path)
                let old: String = await withCheckedContinuation { c in
                    guard let r = SFSpeechRecognizer(locale: Locale.autoupdatingCurrent) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")) else { c.resume(returning: "(no recognizer)"); return }
                    let req = SFSpeechURLRecognitionRequest(url: url)
                    req.requiresOnDeviceRecognition = r.supportsOnDeviceRecognition; req.taskHint = .dictation; req.addsPunctuation = true
                    var done = false
                    _ = r.recognitionTask(with: req) { res, err in
                        guard !done else { return }
                        if let res, res.isFinal { done = true; c.resume(returning: res.bestTranscription.formattedString) }
                        else if let err { done = true; c.resume(returning: "(error \(err.localizedDescription))") }
                    }
                }
                print("SPEECH-OLD: \(old)")
                if #available(macOS 26, *) {
                    var stream = await ModernSpeechStream.make()
                    for _ in 0..<60 where stream == nil { try? await Task.sleep(nanoseconds: 5_000_000_000); stream = await ModernSpeechStream.make() }
                    if let s = stream, let f = try? AVAudioFile(forReading: url) {
                        let t0 = Date()
                        while true {
                            guard let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 4096) else { break }
                            try? f.read(into: b)
                            if b.frameLength == 0 { break }
                            s.append(b)
                        }
                        let text = await s.finish()
                        print("SPEECH-NEW: \(text)  [\(String(format: "%.1f", Date().timeIntervalSince(t0))) s]")
                    } else { print("SPEECH-NEW: (model unavailable)") }
                }
                NSApp.terminate(nil)
            }
            return
        }
        if let mode = ProcessInfo.processInfo.environment["NOTCH_STREAM_TEST"] {
            // Dev: live mic → recognizer. mode "device" or "server". Prints partials for 9 s.
            setvbuf(stdout, nil, _IONBF, 0)
            let r = SFSpeechRecognizer(locale: Locale.autoupdatingCurrent)!
            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            req.requiresOnDeviceRecognition = mode == "device"
            if ProcessInfo.processInfo.environment["NOTCH_STREAM_HINT"] == "1" { req.taskHint = .dictation; req.addsPunctuation = true }
            let engine = AVAudioEngine()
            let fmt = engine.inputNode.outputFormat(forBus: 0)
            let task = r.recognitionTask(with: req) { res, err in
                if let res { print("STREAM partial: \(res.bestTranscription.formattedString) final=\(res.isFinal)") }
                if let err { print("STREAM error: \(err)") }
            }
            engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: fmt) { buf, _ in req.append(buf) }
            try? engine.start()
            print("STREAM started mode=\(mode)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 9) {
                req.endAudio(); engine.stop()
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { _ = task; NSApp.terminate(nil) }
            }
            return
        }
        if let dir = ProcessInfo.processInfo.environment["NOTCH_LIVE_TEST"] {
            // Dev: ask Claude for a graphic and watch it draw LIVE in an offscreen card (frames every 2 s).
            setvbuf(stdout, nil, _IONBF, 0)
            let env = ProcessInfo.processInfo.environment
            let question = env["NOTCH_GRAPHIC_Q"] ?? "Explain how a jet engine works, with a graphic."
            Task { @MainActor in
                let cfg = WKWebViewConfiguration()
                cfg.userContentController.add(LiveGraphic.shared, name: "notchLive")
                LiveGraphic.shared.begin()
                let v = WKWebView(frame: CGRect(x: 0, y: 0, width: 760, height: 440), configuration: cfg)
                v.setValue(false, forKey: "drawsBackground")
                let win = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                win.backgroundColor = NSColor(white: 0.12, alpha: 1); win.contentView = v; win.alphaValue = 0.01; win.orderBack(nil)
                LiveGraphic.shared.attach(v)
                v.loadHTMLString(GraphicTemplate.page(title: "", body: GraphicTemplate.liveBody, bare: false, look: env["NOTCH_LOOK"] ?? "paper"), baseURL: nil)
                let start = Date()
                func shot(_ name: String) async {
                    if let img = try? await v.takeSnapshot(configuration: nil), let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
                    }
                }
                let shooter = Task { @MainActor in
                    var i = 0
                    while !Task.isCancelled { try? await Task.sleep(nanoseconds: 2_000_000_000); i += 2; await shot(String(format: "live-%02ds", i)) }
                }
                do {
                    let a = try await SubscriptionClient.ask(model: env["NOTCH_GT_MODEL"] ?? "sonnet", system: Agent.subscriptionPromptForTests,
                        content: [["type": "text", "text": "(No screenshot this time; the screen is 1440x900 and mostly empty.) " + question]],
                        effort: env["NOTCH_GT_EFFORT"] ?? "low")
                    let els = a.ui["elements"] as? [JSON] ?? []
                    LiveGraphic.shared.fallbackTitle = LiveGraphic.titleFrom(answer: a.ui["answer"] as? String ?? "") ?? LiveGraphic.titleFrom(question: question)
                    print("LIVETEST answer complete at \(String(format: "%.2f", Date().timeIntervalSince(start)))s (old path would start rendering here); types \(els.map { $0["type"] as? String ?? "?" })")
                    if let g = els.first(where: { ($0["type"] as? String) == "graphic" }), let h = g["html"] as? String {
                        try? h.write(toFile: dir + "/graphic.html", atomically: true, encoding: .utf8)
                        LiveGraphic.shared.update(GraphicTemplate.guardReservedIDs(h), done: true, title: g["title"] as? String ?? "")
                    }
                } catch { print("LIVETEST error \(error)") }
                try? await Task.sleep(nanoseconds: 9_000_000_000)
                shooter.cancel(); await shot("final")
                print("LIVETEST failed=\(LiveGraphic.shared.failed) finished=\(LiveGraphic.shared.finished)")
                NSApp.terminate(nil)
            }
            return
        }
        if let dir = ProcessInfo.processInfo.environment["NOTCH_GRAPHIC_TEST"] {
            // Dev: ask Claude for a graphic, render it offscreen, save PNG + HTML; also prove network is blocked.
            setvbuf(stdout, nil, _IONBF, 0)
            let question = ProcessInfo.processInfo.environment["NOTCH_GRAPHIC_Q"] ?? "Explain how a pendulum swings, with a graphic."
            Task { @MainActor in
                if ProcessInfo.processInfo.environment["NOTCH_GRAPHIC_EXAMPLE"] == "1" {
                    // Render the built-in reference graphic at several moments of its story.
                    let useMath = ProcessInfo.processInfo.environment["NOTCH_GRAPHIC_MATH"] == "1"
                    let use3D = ProcessInfo.processInfo.environment["NOTCH_GRAPHIC_3D"] == "1"
                    let look = ProcessInfo.processInfo.environment["NOTCH_LOOK"] ?? "paper"
                    let story = ProcessInfo.processInfo.environment["NOTCH_GRAPHIC_STORY"] == "1"
                    let glass = ProcessInfo.processInfo.environment["NOTCH_GRAPHIC_GLASS"] == "1"
                    let flat = ProcessInfo.processInfo.environment["NOTCH_GRAPHIC_FLAT"] == "1"
                    let cut = flat || glass || story || ProcessInfo.processInfo.environment["NOTCH_GRAPHIC_CUTAWAY"] == "1"
                    let bodyFile = ProcessInfo.processInfo.environment["NOTCH_GRAPHIC_BODY"]
                    let page = story
                        ? GraphicTemplate.page(title: "Renew your passport in five stops", body: GraphicExampleStoryboard.passport, bare: false, look: "paper")
                        : glass
                        ? GraphicTemplate.page(title: "Most pages come from a copy near you", body: GraphicExampleGlass.webpage, bare: false, look: "glass")
                        : bodyFile != nil
                        ? GraphicTemplate.page(title: "Replay", body: (try? String(contentsOfFile: bodyFile!, encoding: .utf8)) ?? "", bare: false,
                                               look: ProcessInfo.processInfo.environment["NOTCH_LOOK"] ?? "paper")
                        : flat
                        ? GraphicTemplate.page(title: "Leaves turn light into food", body: GraphicExampleFlat.leaf, bare: false, look: "flat")
                        : cut
                        ? GraphicTemplate.page(title: "Throw gas back, the rocket goes forward", body: GraphicExampleCutaway.rocket, bare: false, look: "cutaway")
                        : useMath
                        ? GraphicTemplate.page(title: "Attention: who should each word listen to?", body: GraphicExampleMath.attention, bare: false)
                        : use3D
                        ? GraphicTemplate.page(title: "Squeeze, burn, blast", body: GraphicExample3D.jet, bare: look == "ink", board: look == "board")
                        : GraphicTemplate.page(title: "How solar panels power your home", body: GraphicExample.solar, bare: false)
                    let v = WKWebView(frame: CGRect(x: 0, y: 0, width: 760, height: 440))
                    v.setValue(false, forKey: "drawsBackground")
                    let win = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                    win.backgroundColor = NSColor(white: 0.12, alpha: 1); win.contentView = v; win.alphaValue = 0.01; win.orderBack(nil)
                    v.loadHTMLString(page, baseURL: nil)
                    var last = 0.0
                    for (i, t) in (useMath ? [2.0, 5.5, 9.0, 12.5] : cut ? [1.0, 2.6, 4.2, 5.8, 8.0] : [1.5, 4.0, 7.0, 10.0]).enumerated() {
                        try? await Task.sleep(nanoseconds: UInt64((t - last) * 1e9)); last = t
                        if let img = try? await v.takeSnapshot(configuration: nil), let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/ex-\(i).png"))
                        }
                    }
                    NSApp.terminate(nil); return
                }
                // 1. Network must be blocked inside graphics.
                let probe = GraphicTemplate.page(title: "probe", body: "<script>fetch('https://example.com').then(()=>document.title='NET-ALLOWED').catch(()=>document.title='NET-BLOCKED')</script>", bare: false)
                let pv = WKWebView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
                pv.loadHTMLString(probe, baseURL: nil)
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                print("GRAPHIC network probe: \(pv.title ?? "?")")
                // 2. Ask Claude.
                let start = Date()
                do {
                    let env = ProcessInfo.processInfo.environment
                    let a = try await SubscriptionClient.ask(model: env["NOTCH_GT_MODEL"] ?? AppSettings.shared.cliModel,
                        system: Agent.subscriptionPromptForTests,
                        content: [["type": "text", "text": "(No screenshot this time; the screen is 1440x900 and mostly empty.) " + question]],
                        effort: env["NOTCH_GT_EFFORT"] ?? AppSettings.shared.effort)
                    print("GRAPHIC reply (\(Int(Date().timeIntervalSince(start)))s): \(a.reply)")
                    let els = a.ui["elements"] as? [JSON] ?? []
                    let g = els.first { ($0["type"] as? String) == "graphic" }
                    print("GRAPHIC types: \(els.map { $0["type"] as? String ?? "?" })")
                    guard let g, let html = g["html"] as? String else { print("GRAPHIC none"); NSApp.terminate(nil); return }
                    let w = (g["width"] as? NSNumber)?.doubleValue ?? 560, h = (g["height"] as? NSNumber)?.doubleValue ?? 360
                    let page = GraphicTemplate.page(title: g["title"] as? String ?? "", body: html, bare: g["bare"] as? Bool ?? false,
                                                    board: (g["look"] as? String) == "board", look: g["look"] as? String ?? "")
                    print("GRAPHIC look: \(g["look"] as? String ?? "-")")
                    try? page.write(toFile: dir + "/graphic.html", atomically: true, encoding: .utf8)
                    let v = WKWebView(frame: CGRect(x: 0, y: 0, width: max(200, w), height: max(150, h)))
                    v.setValue(false, forKey: "drawsBackground")
                    let win = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                    win.backgroundColor = NSColor(white: 0.12, alpha: 1); win.contentView = v; win.alphaValue = 0.01; win.orderBack(nil)
                    v.loadHTMLString(page, baseURL: nil)
                    var lastT = 0.0
                    for (i, t) in [1.5, 4.0, 7.0, 10.0].enumerated() {
                        try? await Task.sleep(nanoseconds: UInt64((t - lastT) * 1e9)); lastT = t
                        if let img = try? await v.takeSnapshot(configuration: nil),
                           let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/graphic-\(i).png"))
                        }
                    }
                    print("GRAPHIC html bytes: \(html.utf8.count), size \(Int(w))x\(Int(h))")
                } catch { print("GRAPHIC error: \(error)") }
                NSApp.terminate(nil)
            }
            return
        }
        if let dir = ProcessInfo.processInfo.environment["NOTCH_UI_TEST"] {
            // Dev: slim bar → short chat → history, saved as PNGs; the test chat is deleted after.
            notch.ignoreOutsideClicks = true
            let wasBypass = AppSettings.shared.bypassApprovals
            AppSettings.shared.bypassApprovals = true
            let save = { [weak self] (name: String) in
                guard let self else { return }
                print("UI \(name) mode=\(self.notch.mode) size=\(self.notch.size(for: self.notch.mode, hovering: false)) win=\(self.notch.window.frame) view=\(self.notch.window.contentView?.frame ?? .zero) chatH=\(self.notch.ui.chatContentHeight) homeH=\(self.notch.ui.homeContentHeight)")
                Snapshot.save(self.notch.window.contentView, dir + "/" + name)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.agent.newConversation(); self?.notch.ui.tab = .chat; self?.notch.expand()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { save("ui-slim.png") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { [weak self] in
                self?.agent.lines.append(ChatLine(role: .user, text: "What does this chart show?"))
                self?.agent.lines.append(ChatLine(role: .assistant, text: "It shows monthly sign-ups. They doubled in March after the launch, then levelled off around 4,000 a month."))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { save("ui-chat.png") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.2) { [weak self] in self?.notch.ui.showHistory = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.4) { save("ui-history.png") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.6) { [weak self] in
                self?.notch.ui.showHistory = false; self?.notch.ui.tab = .home
                ModuleCenter.shared.moveToTop("notes")
                (ModuleCenter.shared.modules.first { $0.id == "notes" } as? NotesModule)?
                    .save(title: "DS-160 checklist (test)", body: "", items: ["Valid passport", "Digital photo, 600x600 px", "Travel plans and US address"])
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 7.0) { save("ui-home.png")
                if let nm = ModuleCenter.shared.modules.first(where: { $0.id == "notes" }) as? NotesModule,
                   let t = nm.notes.first(where: { $0.title == "DS-160 checklist (test)" }) { nm.delete(t.id) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 7.2) { [weak self] in self?.notch.ui.showSettings = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 8.4) { save("ui-settings.png") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 8.5) { [weak self] in
                guard let self else { return }
                self.notch.ui.showSettings = false; self.notch.ui.tab = .chat
                self.notch.ui.draft = "Can you go through my inbox in Chrome, find the three newest emails from the bank about my card, and write a short summary of what each one says and whether I need to do anything about them this week?"
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 9.6) { save("ui-longtype.png") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 9.7) { [weak self] in
                guard let self else { return }
                self.notch.ui.draft = ""
                Task { @MainActor in
                    _ = await withCheckedContinuation { (c: CheckedContinuation<ScreenConsent, Never>) in
                        self.agent.consent = PendingConsent(appName: "Chrome", continuation: c)
                    }
                    _ = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                        self.agent.approval = PendingApproval(title: "Fill the sign-up form in Chrome",
                            detail: "1. Click Email field\n2. Type arun@example.com\n3. Click Continue", continuation: c)
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 10.9) { save("ui-ask-consent.png") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 11.0) { [weak self] in self?.agent.resolveConsent(.deny) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 12.2) { save("ui-ask-approval.png") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 12.3) { [weak self] in self?.agent.resolveApproval(false) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 12.6) { [weak self] in
                guard let self else { return }
                self.notch.collapse(force: true)
                self.agent.phase = .thinking; self.agent.lookingAt = "Chrome"
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 13.6) { save("ui-looking.png") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 13.7) { [weak self] in
                self?.agent.lookingAt = nil; self?.agent.phase = .acting; self?.agent.islandNote = "Click Send in 2…"
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 14.6) { save("ui-countdown.png") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 14.62) { [weak self] in
                guard let self else { return }
                self.agent.islandNote = nil
                Task { @MainActor in _ = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in self.agent.accessAsk = c } }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 14.69) { [weak self] in save("ui-access.png"); self?.agent.declineAccessibility() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 14.7) { [weak self] in
                guard let self else { return }
                self.agent.phase = .idle; self.agent.islandNote = nil
                AppSettings.shared.largeText = true
                var l = ChatLine(role: .status, text: "Done: Click Email field, Type arun@example.com")
                l.undoTyping = 1
                self.agent.lines.append(l)
                self.notch.ui.tab = .chat; self.notch.expand()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 16.0) { save("ui-large.png") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 16.1) { AppSettings.shared.largeText = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 16.4) { [weak self] in
                if let id = self?.agent.chatID { ChatStore.shared.delete(id) }
                AppSettings.shared.bypassApprovals = wasBypass
                NSApp.terminate(nil)
            }
            return
        }
        if let out = ProcessInfo.processInfo.environment["NOTCH_DRAW_TEST"] {
            // Dev: render sample drawings (diagram + annotations + pen mark) over a fake screen to a PNG.
            let m = OverlayModel()
            m.canvas = CGSize(width: 1440, height: 900)
            var arrow = OverlayElement(kind: .arrow, rect: CGRect(x: 150, y: 640, width: 0, height: 0), title: "Click here to share", body: "", items: [])
            arrow.end = CGPoint(x: 330, y: 520)
            var dia = OverlayElement(kind: .diagram, rect: CGRect(x: 700, y: 120, width: 640, height: 380), title: "How a web request works", body: "Each hop adds a little delay; the cache skips the slow part.", items: [])
            dia.nodes = [.init(id: "b", label: "Browser", detail: "you type a URL"), .init(id: "d", label: "DNS", detail: "name → IP"),
                         .init(id: "c", label: "CDN cache", detail: ""), .init(id: "s", label: "Server", detail: "builds the page"), .init(id: "db", label: "Database", detail: "")]
            dia.edges = [.init(from: "b", to: "d", label: "lookup"), .init(from: "d", to: "c", label: ""), .init(from: "c", to: "s", label: "miss"), .init(from: "s", to: "db", label: "query")]
            m.elements = [
                OverlayElement(kind: .circle, rect: CGRect(x: 300, y: 480, width: 120, height: 40), title: "Share", body: "", items: []),
                arrow,
                OverlayElement(kind: .underline, rect: CGRect(x: 120, y: 200, width: 300, height: 30), title: "", body: "", items: []),
                OverlayElement(kind: .label, rect: CGRect(x: 120, y: 250, width: 0, height: 0), title: "This is the title", body: "", items: []),
                dia,
                {
                    var st = OverlayElement(kind: .sticky, rect: CGRect(x: 1120, y: 470, width: 260, height: 290), title: "DS-160 checklist", body: "", items: ["Valid passport", "Digital photo, 600x600 px", "Travel plans and US address", "Past US trips and visas", "5 years of social media", "Work and education history"])
                    st.pinned = true
                    return st
                }(),
            ]
            m.elements.append(OverlayElement(kind: .highlighter, rect: CGRect(x: 120, y: 172, width: 360, height: 18), title: "", body: "", items: []))
            if ProcessInfo.processInfo.environment["NOTCH_MARGIN"] == "1" {
                // reading-companion sample: a paper with the attention equation and its margin note
                m.elements = [OverlayElement(kind: .margin, rect: CGRect(x: 114, y: 256, width: 512, height: 42), title: "Eq. 1: Attention",
                                             body: "Each word looks at every other word and takes a weighted mix of what they say.",
                                             items: ["Q = what a word is looking for", "K = what each word offers", "√dₖ keeps the scores from blowing up"])]
            }
            m.laser = (0..<24).map { i in let t = Double(i) / 23; return CGPoint(x: 560 + 180 * t, y: 360 + 60 * sin(t * 3.2)) }
            m.buddyPos = CGPoint(x: 740, y: 360 + 60 * sin(3.2)); m.buddyVisible = true
            m.marked = CGRect(x: 900, y: 600, width: 260, height: 160)
            m.markedPath = (0...60).map { i in let t = Double(i) / 60 * 2 * .pi + 0.3; return CGPoint(x: 1030 + 130 * cos(t) * (1 + 0.04 * sin(t * 3)), y: 680 + 80 * sin(t)) }
            if ProcessInfo.processInfo.environment["NOTCH_MARGIN"] == "1" { m.laser = []; m.buddyVisible = false; m.marked = nil; m.markedPath = [] }
            if ProcessInfo.processInfo.environment["NOTCH_STEPS"] == "1" {
                // the visa example as a journey card
                var ex = OverlayElement(kind: .explainer, rect: CGRect(x: 380, y: 160, width: 680, height: 470), title: "Chinese visa from Hyderabad", body: "", items: [])
                ex.look = "paper"
                ex.spec = ["kind": "steps", "title": "Chinese visa from Hyderabad", "takeaway": "Online form first, then documents and fingerprints in person.",
                           "stages": [
                            ["label": "Pick visa type", "detail": "Tourist L, business M", "display": "L or M"],
                            ["label": "Fill COVA form", "detail": "Upload photo, print, sign", "display": "online"],
                            ["label": "Book appointment", "detail": "Visa centre for Telangana", "display": "pick a slot"],
                            ["label": "Visit centre", "detail": "Documents, fingerprints, fee", "display": "≈ ₹2,800"],
                            ["label": "Collect passport", "detail": "About 4 working days", "display": "4 days"]]]
                m.elements = [ex]; m.laser = []; m.buddyVisible = false; m.marked = nil; m.markedPath = []
            }
            if ProcessInfo.processInfo.environment["NOTCH_SHOWME"] == "1" {
                // show-me: the thread from the notch, the white outline and the glass label (canvas board "Pointing")
                var h = OverlayElement(kind: .highlight, rect: CGRect(x: 1062, y: 162, width: 292, height: 46), title: "Drag Exposure to +0.6", body: "The street is a stop too dark", items: [])
                h.say = ""
                m.elements = [h]; m.laser = []; m.buddyVisible = false; m.marked = nil; m.markedPath = []
            }
            let root = ZStack {
                (ProcessInfo.processInfo.environment["NOTCH_DARK"] == "1"
                    ? LinearGradient(colors: [Color(white: 0.13), Color(white: 0.11)], startPoint: .top, endPoint: .bottom)
                    : LinearGradient(colors: [Color(white: 0.93), Color(white: 0.82)], startPoint: .top, endPoint: .bottom))
                VStack(alignment: .leading, spacing: 18) {
                    Text("Quarterly planning doc").font(.notch(28, .bold)).foregroundStyle(.black)
                    Text("Some ordinary app content sits underneath the drawings.").foregroundStyle(ProcessInfo.processInfo.environment["NOTCH_DARK"] == "1" ? .white.opacity(0.85) : .black.opacity(0.6))
                }.padding(120).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                Text("Share").font(.notch(15, .semibold)).padding(.horizontal, 20).padding(.vertical, 8)
                    .background(Capsule().fill(Color.blue)).foregroundStyle(.white).position(x: 360, y: 500)
                if ProcessInfo.processInfo.environment["NOTCH_MARGIN"] == "1" {
                    ZStack {
                        Color.white
                        VStack(alignment: .leading, spacing: 14) {
                            Text("3.2.1  Scaled Dot-Product Attention").font(.custom("Times New Roman", size: 22).bold())
                            Text("We call our particular attention \"Scaled Dot-Product Attention\". The input consists of queries and keys of dimension dₖ, and values of dimension dᵥ. We compute the dot products of the query with all keys, divide each by √dₖ, and apply a softmax function to obtain the weights on the values.")
                                .font(.custom("Times New Roman", size: 18)).lineSpacing(5)
                            Text("Attention(Q, K, V) = softmax( QKᵀ / √dₖ ) V        (1)").font(.custom("Times New Roman", size: 24).italic())
                                .frame(width: 560, height: 56, alignment: .leading)
                            Text("The two most commonly used attention functions are additive attention, and dot-product (multiplicative) attention.")
                                .font(.custom("Times New Roman", size: 18)).lineSpacing(5)
                        }.foregroundStyle(.black).padding(.horizontal, 120).padding(.top, 150)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
                OverlayView(model: m)
            }.frame(width: 1440, height: 900)
            let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
            let host = NSHostingView(rootView: root)
            w.contentView = host
            w.orderBack(nil); w.alphaValue = 0.01
            DispatchQueue.main.asyncAfter(deadline: .now() + 7) {
                w.alphaValue = 1
                Snapshot.save(host, out)
                NSApp.terminate(nil)
            }
            return
        }
        if ProcessInfo.processInfo.environment["NOTCH_MIC_TEST"] == "1" {
            // Dev: report mic permission, input format and the loudest sample over 4 s.
            setvbuf(stdout, nil, _IONBF, 0)
            print("MIC auth=\(AVCaptureDevice.authorizationStatus(for: .audio).rawValue) (3=allowed, 2=denied, 0=not asked)")
            let engine = AVAudioEngine()
            let fmt = engine.inputNode.outputFormat(forBus: 0)
            print("MIC format \(fmt)")
            var peak: Float = 0
            engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: fmt) { buf, _ in
                guard let ch = buf.floatChannelData else { return }
                for i in 0..<Int(buf.frameLength) { peak = max(peak, abs(ch[0][i])) }
            }
            do { try engine.start(); print("MIC engine started") } catch { print("MIC engine error \(error)") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                print("MIC peak over 4 s = \(peak)")
                engine.stop(); NSApp.terminate(nil)
            }
            return
        }
        if let f = ProcessInfo.processInfo.environment["NOTCH_SPEECH_TEST"] {
            // Dev: transcribe an audio file with each recognizer setup and print the results.
            setvbuf(stdout, nil, _IONBF, 0)
            Task {
                for (loc, onDevice) in [(Locale.autoupdatingCurrent.identifier, true), (Locale.autoupdatingCurrent.identifier, false), ("en-US", true), ("en-US", false)] {
                    guard let r = SFSpeechRecognizer(locale: Locale(identifier: loc)) else { print("SPEECH \(loc) no recognizer"); continue }
                    let req = SFSpeechURLRecognitionRequest(url: URL(fileURLWithPath: f))
                    req.requiresOnDeviceRecognition = onDevice
                    let start = Date()
                    let text: String = await withCheckedContinuation { c in
                        var done = false
                        r.recognitionTask(with: req) { res, err in
                            if done { return }
                            if let err { done = true; c.resume(returning: "ERROR \(err.localizedDescription)"); return }
                            if let res, res.isFinal { done = true; c.resume(returning: res.bestTranscription.formattedString) }
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { if !done { done = true; c.resume(returning: "TIMEOUT") } }
                    }
                    print("SPEECH \(loc) onDevice=\(onDevice) supportsOnDevice=\(r.supportsOnDeviceRecognition) auth=\(SFSpeechRecognizer.authorizationStatus().rawValue) \(String(format: "%.1f", Date().timeIntervalSince(start)))s -> \(text)")
                }
                NSApp.terminate(nil)
            }
            return
        }
        if ProcessInfo.processInfo.environment["NOTCH_LIVE_TEST"] == "1" {
            // Dev: start live chat and print every phase change with a timestamp.
            setvbuf(stdout, nil, _IONBF, 0)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.startLive() }
            agent.$phase.sink { p in print("LIVE \(String(format: "%.1f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000))) phase=\(p)") }.store(in: &bag)
            agent.$liveTranscript.removeDuplicates().sink { t in if !t.isEmpty { print("LIVE heard: \(t)") } }.store(in: &bag)
            agent.$liveChat.sink { l in print("LIVE liveChat=\(l)") }.store(in: &bag)
            dictation.$currentAudioPowerLevel.throttle(for: .seconds(1), scheduler: DispatchQueue.main, latest: true)
                .sink { v in if v > 0 { print("LIVE level \(String(format: "%.3f", Double(v)))") } }.store(in: &bag)
        }
        if ProcessInfo.processInfo.environment["NOTCH_CLOSE_TEST"] == "1" {
            // Dev: open the notch at 1.5 s and close it at 3.5 s, so the close can be filmed.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.notch.expand() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in self?.notch.collapse(force: true) }
            Task { await Self.filmOwnWindows(from: 3.4, frames: 21, every: 0.02) }
            return
        }
        if let dir = ProcessInfo.processInfo.environment["NOTCH_LOOK_FILM"] {
            // Dev: draw a diagram on the real overlay and photograph that screen area while it's being written.
            let scr = NSScreen.screens[0].frame
            let m = ScreenMapping(displayFrame: scr, shotWidth: scr.width, shotHeight: scr.height)
            let region = CGRect(x: 1230, y: 360, width: 640, height: 460)
            let ek = ProcessInfo.processInfo.environment["NOTCH_EXPLAIN_KIND"]
            let look = ProcessInfo.processInfo.environment["NOTCH_LOOK"] ?? "paper"
            if let ek {
                let samples: [String: [String: Any]] = [
                    "loop": ["title": "Your heart is a two-part pump", "kind": "loop", "center": "Your heart", "takeaway": "One loop, about 70 times a minute",
                             "stages": [["label": "Right side", "detail": "gets used blood", "color": "blue"], ["label": "Lungs", "detail": "add oxygen", "color": "green"],
                                        ["label": "Left side", "detail": "gets fresh blood", "color": "salmon"], ["label": "Body", "detail": "uses the oxygen", "color": "purple"]]],
                    "steps": ["title": "Fill the DS-160 in 4 steps", "kind": "steps", "takeaway": "Save your application ID",
                              "stages": [["label": "Pick your consulate", "detail": "where you'll interview"], ["label": "Personal details", "detail": "as on your passport"],
                                         ["label": "Travel plans", "detail": "dates and US address"], ["label": "Upload photo", "detail": "600 x 600 px"]]],
                    "compare": ["title": "Subscription vs one-time", "kind": "compare", "takeaway": "One-time wins for most Mac users",
                                "sides": [["name": "Subscription", "points": ["Always updated", "- Costs every month", "- Easy to forget"]],
                                          ["name": "One-time", "points": ["Pay once, keep it", "Works offline", "- Paid upgrades"]]]],
                    "bars": ["title": "Lok Sabha seats by state (example)", "kind": "bars", "takeaway": "Bigger states get more seats",
                             "stages": [["label": "Uttar Pradesh", "value": 80, "display": "80", "color": "blue"], ["label": "Maharashtra", "value": 48, "display": "48", "color": "purple"],
                                        ["label": "Telangana", "value": 17, "display": "17", "color": "salmon"], ["label": "Kerala", "value": 20, "display": "20", "color": "green"]]],
                    "timeline": ["title": "How a Mac app grew", "kind": "timeline", "takeaway": "Fast, but still subscription-only",
                                 "stages": [["when": "Apr", "label": "Open-source Clicky"], ["when": "Jul", "label": "Usage spike"], ["when": "Oct", "label": "Windows"], ["when": "Nov", "label": "$1M ARR"]]],
                ]
                var e = samples[ek] ?? samples["loop"]!
                e["type"] = "explainer"; e["look"] = look
                e["x"] = region.minX + 20; e["y"] = region.minY + 20; e["width"] = 600; e["height"] = 420
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in _ = self?.overlay.show(spec: ["elements": [e]], mapping: m) }
            } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                _ = self?.overlay.show(spec: ["elements": [[
                    "type": "diagram", "x": region.minX + 10, "y": region.minY + 10, "width": 600, "height": 380,
                    "title": "How this chat flows", "body": "Next: pick the best look",
                    "nodes": [["id": "a", "label": "You ask", "detail": "better visuals"], ["id": "b", "label": "New rule", "detail": "marks + side visual"],
                              ["id": "c", "label": "Live test", "detail": "photo of screen"], ["id": "d", "label": "Write it live"]],
                    "edges": [["from": "a", "to": "b"], ["from": "b", "to": "c", "label": "build"], ["from": "c", "to": "d"]]]]], mapping: m)
            }
            }
            let fullShot = ProcessInfo.processInfo.environment["NOTCH_FULLSHOT"] == "1"
            let times: [Double] = fullShot ? [3.0, 6.0, 9.0, 13.0] : [1.8, 3.0, 4.5, 7.5]
            for (i, t) in times.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                    Task {
                        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                              let display = content.displays.first else { return }
                        let cfg = SCStreamConfiguration()
                        cfg.sourceRect = fullShot ? CGRect(x: 0, y: 0, width: display.width, height: display.height) : region
                        cfg.width = fullShot ? display.width : Int(region.width * 2); cfg.height = fullShot ? display.height : Int(region.height * 2)
                        let filter = SCContentFilter(display: display, excludingWindows: [])
                        if let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) {
                            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/look-\(i).png"))
                        }
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + (fullShot ? 14.5 : 8.5)) { [weak self] in self?.overlay.clear(); NSApp.terminate(nil) }
            return
        }
        if ProcessInfo.processInfo.environment["NOTCH_SHOWCASE"] == "1" {
            // A one-minute tour of Notch's visuals on the real screen (keeps running as normal afterwards).
            let scr = NSScreen.screens[0].notchFrame
            let m = ScreenMapping(displayFrame: scr, shotWidth: scr.width, shotHeight: scr.height)
            let x = scr.width - 800, y: CGFloat = 150
            let scenes: [(Double, JSON)] = [
                (1.0, ["type": "graphic", "title": "Attention: who should each word listen to?", "html": GraphicExampleMath.attention,
                       "x": x, "y": y, "width": 760, "height": 440]),
                (19.0, ["type": "explainer", "kind": "loop", "title": "Your heart is a two-part pump", "center": "Your heart", "look": "paper",
                        "takeaway": "One loop, about 70 times a minute", "x": x + 100, "y": y, "width": 600, "height": 440,
                        "stages": [["label": "Right side", "detail": "gets used blood", "color": "blue", "say": "The right side collects the used blood."],
                                   ["label": "Lungs", "detail": "add oxygen", "color": "green", "say": "It pumps it to the lungs, which add oxygen."],
                                   ["label": "Left side", "detail": "gets fresh blood", "color": "salmon", "say": "The fresh blood comes back to the left side."],
                                   ["label": "Body", "detail": "uses the oxygen", "color": "purple", "say": "And the left side pushes it out to your whole body."]]]),
                (40.0, ["type": "explainer", "kind": "bars", "title": "Lok Sabha seats by state (example)", "look": "board",
                        "takeaway": "Bigger states get more seats", "x": x + 100, "y": y, "width": 600, "height": 400,
                        "stages": [["label": "Uttar Pradesh", "value": 80, "display": "80", "color": "blue", "say": "Uttar Pradesh has the most, eighty seats."],
                                   ["label": "Maharashtra", "value": 48, "display": "48", "color": "purple", "say": "Maharashtra has forty-eight."],
                                   ["label": "Kerala", "value": 20, "display": "20", "color": "green", "say": "Kerala has twenty."],
                                   ["label": "Telangana", "value": 17, "display": "17", "color": "salmon", "say": "And Telangana has seventeen."]]]),
                (58.0, ["type": "graphic", "title": "Squeeze, burn, blast", "html": GraphicExample3D.jet,
                        "x": x, "y": y, "width": 760, "height": 440]),
            ]
            for (t, e) in scenes {
                DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in
                    self?.overlay.clear()
                    _ = self?.overlay.show(spec: ["elements": [e]], mapping: m)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 76) { [weak self] in self?.overlay.clear() }
        }
        if ProcessInfo.processInfo.environment["NOTCH_SETUP_TEST"] == "1" {
            setvbuf(stdout, nil, _IONBF, 0)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.notch.startOnboarding() }
            for t in [2.0, 6.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in
                    guard let self else { return }
                    print("SETUP t=\(t) showOnboarding=\(self.notch.ui.showOnboarding) expanded=\(self.notch.ui.expanded) mode=\(self.notch.mode)")
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 7) { NSApp.terminate(nil) }
        }
        if ProcessInfo.processInfo.environment["NOTCH_HELPER_TEST"] == "1" {
            // Dev: show the drag-in helper for Accessibility (opens System Settings).
            PermissionHelper.shared.show(.accessibility, preview: true)
            return
        }
        if let dir = ProcessInfo.processInfo.environment["NOTCH_ACCESS_TEST"] {
            notch.ignoreOutsideClicks = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self else { return }
                Task { @MainActor in _ = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in self.agent.accessAsk = c } }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in Snapshot.save(self?.notch.window.contentView, dir + "/access-1.png"); self?.agent.accessWaiting = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in Snapshot.save(self?.notch.window.contentView, dir + "/access-2.png"); self?.agent.declineAccessibility(); NSApp.terminate(nil) }
            return
        }
        if let dir = ProcessInfo.processInfo.environment["NOTCH_TYPE_TEST"] {
            notch.ignoreOutsideClicks = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.agent.newConversation(); self?.notch.ui.tab = .chat; self?.notch.expand()
                self?.notch.ui.draft = "can you open my terminal session and show me whats going on"
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in Snapshot.save(self?.notch.window.contentView, dir + "/type-2.png") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in
                self?.notch.ui.draft = "can you open my terminal session and show me whats going on, then explain the error in the last build, which file it is in, and what I should change to fix it, step by step please"
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.6) { [weak self] in Snapshot.save(self?.notch.window.contentView, dir + "/type-5.png"); NSApp.terminate(nil) }
            return
        }
        if let dir = ProcessInfo.processInfo.environment["NOTCH_ONBOARD_TEST"] {
            notch.ignoreOutsideClicks = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.notch.startOnboarding() }
            for i in 0..<5 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0 + Double(i) * 1.4 + (i >= 2 ? 1.4 : 0)) { [weak self] in
                    guard let self else { return }
                    Snapshot.save(self.notch.window.contentView, dir + "/onb-\(i).png")
                    if i == 1 { return }
                    self.notch.onboarding.step = min(4, i + 1)
                }
            }
            // the setup screen again once the mic has heard "hi" (the screen card is then the next thing to do)
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.6) { [weak self] in self?.notch.onboarding.heard("hi notch, nice to meet you") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.6) { [weak self] in
                guard let self else { return }
                Snapshot.save(self.notch.window.contentView, dir + "/onb-1b.png"); self.notch.onboarding.step = 2
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 13) { NSApp.terminate(nil) }
            return
        }
        if ProcessInfo.processInfo.environment["NOTCH_DRAWMODE_TEST"] == "1" {
            drawSelfTest()
            return
        }
        if ProcessInfo.processInfo.environment["NOTCH_MARK_TEST"] == "1" {
            markSelfTest()
            return
        }
        if let dir = ProcessInfo.processInfo.environment["NOTCH_USAGE_SOAK"] {
            UsageSoak.run(dir: dir, agent: agent, overlay: overlay)    // dev: which kind of ask keeps memory
            return
        }
        if let dir = ProcessInfo.processInfo.environment["NOTCH_SOAK"] {
            Soak.run(dir: dir, overlay: overlay)          // dev: heavy use + memory sampling, then quits
            return
        }
        if let dir = ProcessInfo.processInfo.environment["NOTCH_CARDS_SNAP"] {
            // Dev: render every module's Home card on its own (no scrolling, nothing hidden) for a design review.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 4_000_000_000)          // let modules load their data
                for m in ModuleCenter.shared.modules {
                    guard let card = m.card else { continue }
                    let v = NSHostingView(rootView: card.frame(width: 300).padding(16).background(Color.black).fixedSize())
                    v.frame = CGRect(x: 0, y: 0, width: 332, height: max(60, v.fittingSize.height))
                    let w = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                    w.contentView = v; w.alphaValue = 0.01; w.orderBack(nil)
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    Snapshot.save(v, dir + "/card-\(m.id)\(m.quiet ? "-quiet" : "").png")
                    w.orderOut(nil)
                }
                NSApp.terminate(nil)
            }
            return
        }
        if let phrases = ProcessInfo.processInfo.environment["NOTCH_INSTANT_TEST"] {
            // Dev: which phrases Notch answers instantly on the Mac (no Claude call) — match only, nothing is run.
            for p in phrases.split(separator: "|") {
                let t = p.trimmingCharacters(in: .whitespaces)
                // menu.item only presses a menu item with exactly that name, so for the check it counts as going to Claude
                if let h = Instant.match(t), h.command != "menu.item" { print("INSTANT ✓ \(t) → \(h.command) \(h.args)") } else { print("INSTANT → Claude: \(t)") }
            }
            NSApp.terminate(nil); return
        }
        if let spec = ProcessInfo.processInfo.environment["NOTCH_CMD_TEST"] {
            // Dev: run one module command off-screen ("name|args") and print what it returns.
            setvbuf(stdout, nil, _IONBF, 0)
            let parts = spec.split(separator: "|", maxSplits: 1).map(String.init)
            Task { @MainActor in
                let out = await ModuleCenter.shared.run(parts[0], args: parts.count > 1 ? parts[1] : "")
                print("CMD \(parts[0]) ->\n\(out)")
                NSApp.terminate(nil)
            }
            return
        }
        if let dir = ProcessInfo.processInfo.environment["NOTCH_PLACES_TEST"] {
            // Dev: pin places through the real module, print the result, save the Home card.
            setvbuf(stdout, nil, _IONBF, 0)
            Task { @MainActor in
                let out = await ModuleCenter.shared.run("place.pin", args: ProcessInfo.processInfo.environment["NOTCH_PLACES_ARGS"] ?? "")
                print("PLACES result:\n\(out)")
                if #available(macOS 15.4, *), let pm = ModuleCenter.shared.modules.first(where: { $0.id == "places" }) as? PlacesModule,
                   let url = PlacesModule.appleRouteURL(pm.visible.map(\.item)) { print("PLACES apple route: \(url.absoluteString)") }
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if let m = ModuleCenter.shared.modules.first(where: { $0.id == "places" }), let card = m.card {
                    let v = NSHostingView(rootView: card.frame(width: 380).padding(20).background(Color.black))
                    v.frame = CGRect(x: 0, y: 0, width: 420, height: 520)
                    let w = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                    w.contentView = v; w.alphaValue = 0.01; w.orderBack(nil)
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    Snapshot.save(v, dir + "/places-card.png")
                }
                NSApp.terminate(nil)
            }
            return
        }
        if let dir = ProcessInfo.processInfo.environment["NOTCH_DIAGRAM_SNAP"] { Snapshot.diagrams(dir: dir); return }
        if let kind = ProcessInfo.processInfo.environment["NOTCH_SPIKE_TEST"] {
            // Dev: draw ONE mark (circle | highlight | arrow | diagram | graphic) and sample Notch's memory every 0.15 s from
            // the moment it's drawn: catches short spikes that settled measurements miss.
            setvbuf(stdout, nil, _IONBF, 0)
            let ov = overlay!
            Task { @MainActor in
                func own() -> Int {
                    var info = task_vm_info_data_t(); var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
                    let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
                    return kr == KERN_SUCCESS ? Int(info.phys_footprint) / 1_048_576 : -1
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                let scr = NSScreen.main?.frame ?? .zero
                let map = ScreenMapping(displayFrame: scr, shotWidth: scr.width, shotHeight: scr.height)
                var el: [String: Any] = ["type": kind, "x": 400, "y": 300, "width": 220, "height": 80,
                                         "say": ProcessInfo.processInfo.environment["NOTCH_SPIKE_SAY"] ?? ""]
                if kind == "graphic" { el = ["type": "graphic", "html": GraphicExample.solar, "title": "t", "x": 200, "y": 120, "width": 720, "height": 440] }
                if kind == "diagram" { el["nodes"] = [["id": "a", "label": "One"], ["id": "b", "label": "Two"]]; el["edges"] = [["from": "a", "to": "b"]]; el["title"] = "T"; el["width"] = 620; el["height"] = 300 }
                let before = own(); var peak = before
                _ = ov.show(spec: ["elements": [el]], mapping: map)
                for _ in 0..<30 { try? await Task.sleep(nanoseconds: 150_000_000); peak = max(peak, own()) }
                print("SPIKE \(kind): before \(before) MB, peak \(peak) MB, settled \(own()) MB")
                NSApp.terminate(nil)
            }
            return
        }
        if let n = ProcessInfo.processInfo.environment["NOTCH_STRESS_TEST"].flatMap(Int.init) {
            // Dev: heavy use, measured. Draws n cards through the REAL overlay path (each replaces the last, as in
            // normal use; the test copy's panels are invisible), and prints Notch's own memory plus the memory of the
            // web processes that draw the cards, after every card and after things settle.
            setvbuf(stdout, nil, _IONBF, 0)
            let bodies = [GraphicExample3D.jet, GraphicExample3D.pi, GraphicExample3D.suspension, GraphicExample3D.bicycle,
                          GraphicExampleCutaway.rocket, GraphicExampleFlat.leaf, GraphicExampleGlass.webpage, GraphicExample.solar]
            let ov = overlay!
            Task { @MainActor in
                let scr = NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1512, height: 982)
                let map = ScreenMapping(displayFrame: scr, shotWidth: scr.width, shotHeight: scr.height)
                var startPIDs: Set<Int>? = nil
                var ourPIDs: Set<Int> = []
                @MainActor func webRSS() -> (Int, Int) {
                    let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-axo", "pid=,rss=,comm="]
                    let o = Pipe(); p.standardOutput = o; try? p.run()
                    let data = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()      // read first: a full pipe would block ps
                    let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
                    // only web processes that appeared after the test began (Notch's own), not Safari's or other apps'
                    let web = lines.filter { $0.contains("WebKit.WebContent") || $0.contains("WebKit.GPU") }
                        .map { $0.split(separator: " ", omittingEmptySubsequences: true) }
                        .compactMap { f -> (Int, Int)? in f.count >= 2 ? (Int(f[0]) ?? 0, Int(f[1]) ?? 0) : nil }
                    if startPIDs == nil { startPIDs = Set(web.map(\.0)); return (0, 0) }
                    // only the web processes Notch's OWN web views run in (asked from each view), so another app or a
                    // parallel test run is never counted; once seen, a process is followed until it exits
                    for w in WebGraphic.views.values { if let v = w.view, let pid = v.value(forKey: "_webProcessIdentifier") as? Int, pid > 0 { ourPIDs.insert(pid) } }
                    let mine = web.filter { ourPIDs.contains($0.0) }
                    return (mine.reduce(0) { $0 + $1.1 } / 1024, mine.count)
                }
                func own() -> Int {
                    var info = task_vm_info_data_t(); var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
                    let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
                    return kr == KERN_SUCCESS ? Int(info.phys_footprint) / 1_048_576 : -1
                }
                let (w0, c0) = webRSS()
                print("STRESS start: notch \(own()) MB, web \(w0) MB in \(c0) processes")
                for i in 0..<n {
                    _ = ov.show(spec: ["elements": [["type": "graphic", "html": bodies[i % bodies.count], "title": "Card \(i + 1)",
                                                      "x": 200, "y": 120, "width": 720, "height": 440]]], mapping: map)
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    let (w, c) = webRSS()
                    print("STRESS card \(i + 1): notch \(own()) MB, web \(w) MB in \(c) processes")
                }
                ov.clear()
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                let (w, c) = webRSS()
                print("STRESS after clear: notch \(own()) MB, web \(w) MB in \(c) processes")
                NSApp.terminate(nil)
            }
            return
        }
        if let dir = ProcessInfo.processInfo.environment["NOTCH_STATES"] {
            Snapshot.states(dir: dir, agent: agent, notch: notch)
            return
        }
        // Dev hook: NOTCH_DEMO_UI=1 draws a sample overlay (no API call).
        if ProcessInfo.processInfo.environment["NOTCH_DEMO_UI"] == "1", let screen = NSScreen.main {
            let mapping = ScreenMapping(displayFrame: screen.notchFrame, shotWidth: 1280,
                                        shotHeight: 1280 * screen.notchFrame.height / screen.notchFrame.width)
            _ = overlay.show(spec: [
                "elements": [
                    ["type": "highlight", "x": 20, "y": 6, "width": 60, "height": 26, "title": "Apple menu"],
                    ["type": "point", "x": 640, "y": 420, "title": "Click here first"],
                    ["type": "steps", "x": 880, "y": 120, "width": 340, "title": "Export as PDF",
                     "items": ["Open the File menu", "Choose Export as PDF…", "Pick a folder and press Save"]],
                ],
            ], mapping: mapping)
            agent.lines = [ChatLine(role: .user, text: "How do I export this as a PDF?"),
                           ChatLine(role: .assistant, text: "Open the File menu, then choose Export as PDF. I've drawn the steps on your screen."),
                           ChatLine(role: .status, text: "Done: Open Preview")]
            notch.expand()
            if let dir = ProcessInfo.processInfo.environment["NOTCH_SNAPSHOT"] {
                Snapshot.run(dir: dir, overlay: overlay, notch: notch)
            }
            return
        }
        if AppSettings.shared.provider == "apikey" && !AppSettings.shared.hasKey {
            notch.expand()
            notch.ui.showSettings = true
        }
    }

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = Self.menuBarGlyph
        let menu = NSMenu()
        menu.addItem(withTitle: "Open", action: #selector(openPanel), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Mark an area (⌃⌥M)", action: #selector(markArea), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Draw on screen (⌃⌥D)", action: #selector(drawMenu), keyEquivalent: "").target = self
        menu.addItem(withTitle: "New conversation", action: #selector(newConversation), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Clear drawings", action: #selector(clearDrawings), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Grant permissions…", action: #selector(openPermissions), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
        watchMenuBarState()
    }

    /// Menu bar glyph: the D1 mark (capsule = the notch, a drop under it), as a template so it adapts to light and
    /// dark menu bars. 16 pt tall like Apple's own items; proportions follow the 1024 grid (capsule 500×168, drop r72).
    static let menuBarGlyph: NSImage = {
        let img = NSImage(size: NSSize(width: 18, height: 16), flipped: true) { _ in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: NSRect(x: 2.2, y: 3.4, width: 13.6, height: 4.6), xRadius: 2.3, yRadius: 2.3).fill()
            NSBezierPath(ovalIn: NSRect(x: 7.05, y: 9.4, width: 3.9, height: 3.9)).fill()
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "Notch"
        return img
    }()

    /// The menu-bar mark breathes while Notch is listening (like a recording light), and is steady otherwise.
    private var menuPulse: Timer?
    private func watchMenuBarState() {
        agent.$phase.removeDuplicates().sink { [weak self] phase in
            guard let self, let button = self.statusItem?.button else { return }
            self.menuPulse?.invalidate(); self.menuPulse = nil
            button.alphaValue = 1
            guard phase == .listening, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            var t = 0.0
            let timer = Timer(timeInterval: 1 / 20, repeats: true) { _ in
                t += 1 / 20
                MainActor.assumeIsolated { button.alphaValue = 0.675 + 0.325 * cos(t * 2 * .pi / 1.2) }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.menuPulse = timer
        }
        .store(in: &bag)
    }

    @objc private func openPanel() { notch.expand() }
    @objc private func markArea() { startMarking() }

    /// Tap the mic in the notch: talk, tap again (or pause) to send.
    private func toggleMic() {
        print("MIC toggle phase=\(agent.phase) inProgress=\(dictation.isDictationInProgress)")
        if agent.liveChat {
            // In live chat the mic button interrupts a spoken answer, or ends the chat.
            if agent.isSpeaking { agent.stopSpeaking(); return }
            endLive(); return
        }
        if agent.phase == .listening || dictation.isDictationInProgress {
            stopListeningAndSend()
            return
        }
        listenWithMic()
    }

    private var idleSince = Date()
    private var listenStartedAt = Date()
    private var demoVoice: AVAudioPlayer?
    private var lastHeard = ""
    private var lastHeardAt = Date()
    /// The live-mode mic is open (tracked here, because the agent's phase changes while a task runs).
    private var liveMicOn = false
    private var liveTimer: Timer?
    private var listenWatchdog: DispatchWorkItem?

    /// Stop and send what was heard. If the recorder doesn't end by itself, force it.
    private func stopListeningAndSend() {
        dictation.stopPersistentDictationFromMicrophoneButton()
        dictation.stopPushToTalkFromKeyboardShortcut()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, self.agent.phase == .listening || self.liveMicOn else { return }
            self.cancelListening()
        }
    }

    private func cancelListening() {
        liveMicOn = false
        listenWatchdog?.cancel()
        dictation.cancelCurrentDictation(preserveDraftText: false)
        agent.phase = .idle
        agent.liveTranscript = ""
        idleSince = Date()
    }

    private func listenWithMic() {
        agent.liveTranscript = ""
        liveMicOn = true
        if !agent.taskRunning { agent.phase = .listening }
        listenStartedAt = Date()
        lastHeard = ""; lastHeardAt = Date()
        // Never listen forever: 60 s cap.
        listenWatchdog?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.liveMicOn || self.agent.phase == .listening else { return }
            self.agent.liveTranscript.isEmpty ? self.cancelListening() : self.stopListeningAndSend()
        }
        listenWatchdog = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: w)
        Task {
            await dictation.startPersistentDictationFromMicrophoneButton(
                currentDraftText: "",
                autoSubmitOnStop: true,
                updateDraftText: { [weak self] text in Task { @MainActor in self?.agent.liveTranscript = text } },
                submitDraftText: { [weak self] text in
                    Task { @MainActor in self?.heard(text) }
                })
            if !dictation.isRecordingFromMicrophoneButton && !dictation.isDictationInProgress {
                agent.phase = .idle
                if let err = dictation.lastErrorMessage { agent.lines.append(ChatLine(role: .error, text: err)) }
                if agent.liveChat { endLive() }
            }
        }
    }

    /// The user finished saying something.
    private func heard(_ text: String) {
        liveMicOn = false
        print("LIVE heard final: \(text)")
        listenWatchdog?.cancel()
        agent.liveTranscript = ""
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { agent.phase = .idle; return }
        if agent.liveChat && !agent.taskRunning {      // mid-task, "stop" stops the task (ask handles it), not the chat
            let w = t.lowercased().trimmingCharacters(in: .punctuationCharacters)
            if ["stop", "bye", "goodbye", "bye bye", "that's all", "thats all", "end chat", "stop live", "thank you bye"].contains(w) {
                endLive(); return
            }
        }
        if !agent.taskRunning { agent.phase = .thinking }
        agent.ask(t)
    }

    // MARK: Live chat: talk, hear the answer, talk again. No buttons needed.

    private func toggleLive() { print("LIVE toggle (was \(agent.liveChat))"); agent.liveChat ? endLive() : startLive() }

    private func startLive() {
        guard !agent.liveChat else { return }
        agent.liveChat = true
        notch.ui.tab = .chat
        notch.expand()
        if agent.phase == .idle { listenWithMic() }
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.liveTick() }
        }
        RunLoop.main.add(t, forMode: .common)
        liveTimer = t
    }

    private func endLive() {
        guard agent.liveChat else { return }
        agent.liveChat = false
        liveTimer?.invalidate(); liveTimer = nil
        agent.stopSpeaking()
        if agent.phase == .listening { cancelListening() }
    }

    private func liveTick() {
        guard agent.liveChat else { return }
        if liveMicOn {
            // Notch started talking while the mic was open and nobody had spoken yet: close the mic so it
            // doesn't hear its own voice; it reopens when the voice stops.
            if agent.isSpeaking && agent.liveTranscript.trimmingCharacters(in: .whitespaces).isEmpty {
                liveMicOn = false
                dictation.cancelCurrentDictation(preserveDraftText: false)
                if agent.phase == .listening { agent.phase = .idle }
                idleSince = Date(); return
            }
            let heardNow = agent.liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            if heardNow != lastHeard { lastHeard = heardNow; lastHeardAt = Date() }
            // A 1.2 s pause after speaking = end of the turn.
            if !heardNow.isEmpty && Date().timeIntervalSince(lastHeardAt) > 1.2 { stopListeningAndSend() }
            // Nobody talking for 40 s: end live chat quietly.
            else if heardNow.isEmpty && !agent.taskRunning && Date().timeIntervalSince(listenStartedAt) > 40 { endLive() }
            return
        }
        // While a task runs (acting, or thinking about the next step) keep listening, so the user can steer or stop it.
        if agent.phase != .idle && !agent.taskRunning { idleSince = Date(); return }
        // Answer finished (and finished speaking), nothing waiting on the user: listen again.
        if agent.isSpeaking { idleSince = Date(); return }
        guard agent.consent == nil, !dictation.isDictationInProgress,
              Date().timeIntervalSince(idleSince) > 0.5 else { return }
        listenWithMic()
    }

    /// Dev: drives Mark mode with synthetic input and prints the results.
    private func markSelfTest() {
        func post(_ type: CGEventType, _ p: CGPoint) {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        func esc() {
            for d in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: d)?.post(tap: .cghidEventTap) }
        }
        print("AX trusted:", AXIsProcessTrusted())
        let main = NSScreen.screens[0].frame
        let a = CGPoint(x: main.midX - 150, y: main.midY - 80), b = CGPoint(x: main.midX + 150, y: main.midY + 80)
        marker.begin { r, _ in print("TEST1 drag ->", r.map { "\($0)" } ?? "nil") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            post(.leftMouseDown, a)
            for i in 1...10 { let t = CGFloat(i) / 10; post(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) }
            post(.leftMouseUp, b)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            self.marker.begin { r, _ in print("TEST2 esc ->", r == nil ? "cancelled OK" : "NOT cancelled") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { esc() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) {
            self.marker.begin { r, _ in print("TEST3 right-click ->", r == nil ? "cancelled OK" : "NOT cancelled") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                CGEvent(mouseEventSource: nil, mouseType: .rightMouseDown, mouseCursorPosition: a, mouseButton: .right)?.post(tap: .cghidEventTap)
                CGEvent(mouseEventSource: nil, mouseType: .rightMouseUp, mouseCursorPosition: a, mouseButton: .right)?.post(tap: .cghidEventTap)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.2) {
            print("still active after tests:", self.marker.isActive)
            fflush(stdout)
            NSApp.terminate(nil)
        }
    }

    private let drawer = DrawController()

    /// ⌃⌥D: draw on the screen; ⌃⌥D again (or esc / Done) finishes. The drawing stays until esc.
    private func toggleDrawing() {
        if drawer.isActive { drawer.toggleOff(); return }
        notch.collapse(force: true)
        let front = NSWorkspace.shared.frontmostApplication
        drawer.begin(keeping: overlay.model.userStrokes) { [weak self] strokes, area, display, ask in
            guard let self else { return }
            if front?.bundleIdentifier != Bundle.main.bundleIdentifier { front?.activate() }
            self.overlay.showUserStrokes(strokes, display: display)
            if ask, let area {
                self.agent.markedRegion = (area, display)
                self.notch.ui.tab = .chat
                self.notch.expand()
            }
        }
    }
    @objc private func drawMenu() { toggleDrawing() }

    /// Dev: draws a stroke, finishes with esc, starts again and finishes with ⌃⌥D, then clicks Done.
    private func drawSelfTest() {
        func post(_ type: CGEventType, _ p: CGPoint) {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        func key(_ code: CGKeyCode, flags: CGEventFlags = []) {
            for d in [true, false] {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: d); e?.flags = flags; e?.post(tap: .cghidEventTap)
            }
        }
        print("AX trusted:", AXIsProcessTrusted())
        let main = NSScreen.screens[0].frame
        let a = CGPoint(x: main.midX - 120, y: main.midY), b = CGPoint(x: main.midX + 120, y: main.midY + 60)
        CGWarpMouseCursorPosition(a)
        toggleDrawing()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            post(.leftMouseDown, a)
            for i in 1...12 { let t = CGFloat(i) / 12; post(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) }
            post(.leftMouseUp, b)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { key(53) }                      // esc
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            print("TEST1 esc -> active:", self.drawer.isActive, "strokes kept:", self.overlay.model.userStrokes.count)
            self.toggleDrawing()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.7) { key(2, flags: [.maskControl, .maskAlternate]) } // ⌃⌥D
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.4) {
            print("TEST2 ctrl-opt-D -> active:", self.drawer.isActive)
            self.toggleDrawing()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.1) {
            // Done button: same layout as DrawCanvas (bar at y 40, width 500, centred).
            let barX = main.midX - 340, x = barX + 14 + 52 + 4 + 66 + 4 + 60 + 4 + 10 + 5 * 30 + 8 + 58 + 6 + 58 + 6 + 96 + 6 + 35
            post(.leftMouseDown, CGPoint(x: x, y: main.minY + 40 + 22)); post(.leftMouseUp, CGPoint(x: x, y: main.minY + 40 + 22))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.8) {
            print("TEST3 Done -> active:", self.drawer.isActive)
            self.overlay.clear()
            print("cleared strokes:", self.overlay.model.userStrokes.isEmpty)
            fflush(stdout)
            NSApp.terminate(nil)
        }
    }

    private func startMarking() {
        notch.collapse(force: true)
        let front = NSWorkspace.shared.frontmostApplication
        marker.begin { [weak self] region, display in
            guard let self else { return }
            if front?.bundleIdentifier != Bundle.main.bundleIdentifier { front?.activate() }
            guard let region else { return }
            self.agent.markedRegion = (region, display)
            self.notch.expand()
        }
    }
    @objc private func newConversation() { agent.newConversation(); notch.expand() }
    @objc private func clearDrawings() { overlay.clear() }
    @objc private func openPermissions() {
        // Ask for screen recording (adds us to the list) and accessibility.
        CGRequestScreenCaptureAccess()
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(opts)
    }

    // MARK: Push to talk (ctrl + option, from the MIT Clicky code)

    private func setUpPushToTalk() {
        if Self.devRun { return }                         // test copies never listen to the user's push-to-talk
        hotkey.onModifiers = { [weak self] raw in DispatchQueue.main.async { self?.talkHint.modifiersChanged(raw) } }
        hotkey.onKeyDown = { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.talkHint.keyPressed()
                // A single talk key is also half of ordinary shortcuts (right ⌘ + C): typing cancels, nothing is sent.
                if TalkKeys.current.isSingleKey, self.hotkey.isShortcutCurrentlyPressed, self.agent.phase == .listening { self.cancelTalkKey() }
            }
        }
        hotkey.start()
        dictation.$currentAudioPowerLevel
            .receive(on: DispatchQueue.main)
            .sink { [weak self] level in
                self?.notch.ui.audioLevel = level
                self?.overlay.model.audioLevel = level
            }
            .store(in: &bag)
        hotkey.shortcutTransitionPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] transition in
                guard let self else { return }
                switch transition {
                case .pressed:
                    // Small delay so ⌃⌥+key shortcuts (like ⌃⌥M) don't start listening.
                    let w = DispatchWorkItem { [weak self] in self?.startListening() }
                    self.pendingListen = w
                    DispatchQueue.main.asyncAfter(deadline: .now() + TalkKeys.current.startDelay, execute: w)
                case .released:
                    if let w = self.pendingListen, !w.isCancelled { w.cancel() }
                    self.pendingListen = nil
                    // Whatever they circled while talking goes with the question.
                    let ended = self.marker.endPassive()
                    if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("CIRCLE released -> \(ended.map { "region \($0.region.integral), \($0.path.count) points" } ?? "nothing drawn")") }
                    if let m = ended {
                        self.marker.setLastPath(m.path)
                        self.agent.markedRegion = (m.region, m.display)
                    }
                    self.dictation.stopPushToTalkFromKeyboardShortcut()
                case .none: break
                }
            }
            .store(in: &bag)
    }

    /// The talk key turned out to be part of a shortcut: drop what was heard, send nothing.
    private func cancelTalkKey() {
        _ = marker.endPassive()
        cancelListening()
        Sounds.play(.listenCancel)
    }

    private func startListening() {
        guard agent.phase != .listening else { return }
        agent.interrupt()          // barge in: talking to Notch cuts it off, like a person
        agent.prewarm()            // cache + voice get ready while the user is still speaking
        marker.beginPassive()
        agent.liveTranscript = ""
        agent.phase = .listening
        Task {
            await dictation.startPushToTalkFromKeyboardShortcut(
                currentDraftText: "",
                updateDraftText: { [weak self] text in
                    Task { @MainActor in self?.agent.liveTranscript = text }
                },
                submitDraftText: { [weak self] text in
                    Task { @MainActor in
                        guard let self else { return }
                        self.agent.phase = .idle
                        self.agent.liveTranscript = ""
                        let said = !text.trimmingCharacters(in: .whitespaces).isEmpty
                        Sounds.play(said ? .listenStop : .listenCancel)
                        guard said else { return }
                        // During setup, talking is the mic test (not a question yet).
                        if self.notch.ui.showOnboarding && self.notch.onboarding.step == 1 {
                            self.notch.onboarding.heard(text); return
                        }
                        // Voice: the answer is spoken, drawn on screen and peeks out of the notch — no chat panel.
                        self.agent.ask(text)
                    }
                })
            // The mic is really open now: the start cue (never before it, so people don't talk too early).
            if dictation.isRecordingFromKeyboardShortcut { Sounds.play(.listenStart) }
            // If recording never started (permissions), reset the state.
            if !dictation.isRecordingFromKeyboardShortcut && !dictation.isKeyboardShortcutSessionActiveOrFinalizing {
                agent.phase = .idle
                if let err = dictation.lastErrorMessage {
                    agent.lines.append(ChatLine(role: .error, text: err))
                    notch.expand()
                }
            }
        }
    }

    /// Dev: capture only Notch's own windows (top centre) as PNG frames into $NOTCH_FILM_DIR.
    static func filmOwnWindows(from start: Double, frames: Int, every: Double) async {
        let dir = ProcessInfo.processInfo.environment["NOTCH_FILM_DIR"] ?? NSTemporaryDirectory()
        try? await Task.sleep(nanoseconds: UInt64(start * 1e9))
        let content: SCShareableContent
        do { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }
        catch { FileHandle.standardError.write("film: \(error)\n".data(using: .utf8)!); NSApp.terminate(nil); return }
        guard let display = content.displays.first else { NSApp.terminate(nil); return }
        for i in 0..<frames {
            let mine = content.windows.filter { $0.owningApplication?.bundleIdentifier == Bundle.main.bundleIdentifier }
            let filter = SCContentFilter(display: display, including: mine)
            let cfg = SCStreamConfiguration()
            cfg.sourceRect = CGRect(x: CGFloat(display.width) / 2 - 360, y: 0, width: 720, height: 600)
            cfg.width = 1440; cfg.height = 1200
            // (no backgroundColor: an unretained CGColor crashed SCStreamConfiguration copy)
            if let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) {
                let rep = NSBitmapImageRep(cgImage: img)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + String(format: "/f%02d.png", i)))
            }
            try? await Task.sleep(nanoseconds: UInt64(every * 1e9))
        }
        NSApp.terminate(nil)
    }
}
