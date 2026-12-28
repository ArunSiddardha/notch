//
//  Agent.swift
//  The brain. Each round: screenshot → Claude → draw UI on screen and/or
//  propose steps (open, type, press keys, click) → user approves → steps run
//  in the app the user was using → fresh screenshot → next round, until done.
//

import AppKit
import AVFoundation
import SwiftUI

struct ChatLine: Identifiable {
    enum Role { case user, assistant, status, error }
    let id = UUID()
    let role: Role
    var text: String
    /// How many typing steps can be undone with ⌘Z in `undoApp` (0 = nothing to undo).
    var undoTyping = 0
    var undoApp: NSRunningApplication? = nil
    /// A full written answer (markdown), shown as a formatted card.
    var rich = false
    /// A token-use line for the task above (shown small, no tick).
    var usage = false
    /// The app whose screen this answer looked at (one picture, deleted after): shown as a quiet receipt.
    var lookedAt: String? = nil
}

struct PendingApproval: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
    let continuation: CheckedContinuation<Bool, Never>
    /// The card answers "not now" by itself at this time (shown as a countdown).
    var expires: Date? = nil
}

@MainActor
final class Agent: ObservableObject {
    enum Phase: Equatable { case idle, listening, thinking, acting }

    @Published var phase: Phase = .idle {
        didSet { overlay.model.phase = phase }
    }
    @Published var lines: [ChatLine] = [] {
        didSet {
            if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1", let l = lines.last { print("LINE[\(l.role)]:", l.text); fflush(stdout) }
            if !restoring { ChatStore.shared.save(id: chatID, started: chatStarted, lines: lines) }
            if !restoring, lines.count > oldValue.count, lines.last?.role == .error { Sounds.play(.error) }
        }
    }
    /// Short text the closed island shows while working (e.g. the current walkthrough step).
    @Published var islandNote: String?
    /// The current task's short name ("Play 2048"), shown in the notch while Notch acts; cleared on a new question.
    @Published var jobName: String?
    /// Follow-ups offered under the last answer (tap or say one).
    @Published var nextSteps: [String] = []
    private var pillsIgnored = 0
    private var pillsRestUntil: Date?
    /// A pill was tapped: ask it.
    func askNext(_ s: String) { pillsIgnored = 0; pillsRestUntil = nil; nextSteps = []; continuing = true; ask(s) }
    /// When the current topic began: a typed or spoken question starts one, a tapped choice continues it
    /// (so a trip's map stays on the card while it is planned together, and leaves when the subject changes).
    private(set) var topicStarted = Date.distantPast
    private var continuing = false
    /// The chat line being written live (replaced by the finished reply).
    private var draftLine: Int?
    /// The quick spoken opener for a long think (cancelled the moment the real reply starts).
    private var openerTask: Task<Void, Never>?
    /// The main answer opened with a thinking block (a long wait is coming): only then may the opener be used.
    private var mainThinking = false
    @Published var liveTranscript = ""
    /// The app whose screen Notch is looking at right now (shown in the notch, like a camera dot).
    @Published var lookingAt: String?
    /// After an answer that used the screen: "Showing you in Safari" / "Looked at Safari" (the receipt in the notch).
    @Published var receipt: String?
    /// "Read with me": margin notes beside each equation, refreshed when the page changes.
    @Published var readingMode = false
    /// Notch is talking through an explanation (voice and/or drawing): the island shows Stop.
    @Published var speaking = false
    private var lastPageText = ""
    private var readingTask: Task<Void, Never>?
    private var readSettle: DispatchWorkItem?
    private var scrollMonitor: Any?
    /// Live voice chat: replies are always spoken, then Notch listens again.
    @Published var liveChat = false
    /// Conversation mode: the mic stays open, so some of what's heard is people talking to each other.
    static let livePrompt = """

    CONVERSATION MODE: the microphone is always on and other people may be in the room. Act only on words clearly meant for you: a request or instruction ("show me", "open", "make it bigger", "can you"), a direct question, your name, or a change to the task you're doing. Statements, opinions, plans and remarks between people ("the numbers looked better", "let's get lunch") are NOT for you even if you could comment on them: return reply "" and nothing else (no steps, no drawing, no answer). When unsure, stay silent. When they are talking about the thing you're drawing or building, you may keep adding to it. Keep spoken replies very short (a few words) so you don't talk over people.
    """
    var isSpeaking: Bool { narrator.isSpeaking }
    func stopSpeaking() { narrator.stop() }
    @Published var approval: PendingApproval?
    @Published var consent: PendingConsent?
    /// Asking for Accessibility right when Notch first needs to click/type (resumes true once granted).
    @Published var accessAsk: CheckedContinuation<Bool, Never>?
    @Published var accessWaiting = false
    /// A marked region (display points, top-left origin) + its display frame.
    @Published var markedRegion: (rect: CGRect, display: CGRect)?
    /// Files attached to the next question ("Ask about this file").
    @Published var attachments: [URL] = []

    let overlay: OverlayController
    /// Called right before steps run, so the notch can get out of the way.
    var onBeforeSteps: (() -> Void)?

    private let settings = AppSettings.shared
    /// The conversation being shown, as saved in chat history.
    private(set) var chatID = UUID()
    private var chatStarted = Date()
    private var restoring = false
    private var history: [JSON] = []
    private var refineTask: Task<Void, Never>?
    private var pagesRead = 0
    private var turnsInConversation = 0
    private var task: Task<Void, Never>?
    let narrator = Narrator()
    private var speech: AVSpeechSynthesizer { narrator.synth }
    private var targetApp: NSRunningApplication?
    private let guide = GuideController()

    static let maxRounds = 6

    /// The one agent of this app, for the agent bridge (other agents' notify / confirm).
    static weak var current: Agent?

    init(overlay: OverlayController) {
        self.overlay = overlay
        Self.current = self
        overlay.onUserScroll = { [weak self] in self?.scrolledWhileListening() }
        overlay.onScreensChanged = { [weak self] in
            self?.preShot?.cancel(); self?.preShot = nil
            self?.scrolledWhileListening()
        }
        narrator.onWord = { [weak overlay, weak self] text, range in
            guard let overlay, let self else { return }
            if text != nil, self.speaking == false { self.speaking = true }
            if let text {
                if overlay.model.caption != text { withAnimation(.easeOut(duration: 0.18)) { overlay.model.caption = text } }
                overlay.model.captionWord = range
            } else {
                if !overlay.isPlaying { self.speaking = false }
                if range.location == 0 && range.length == 0 && !overlay.isSpeakingCheck() {
                    withAnimation(.easeOut(duration: 0.2)) { overlay.model.caption = nil }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    if !overlay.isSpeakingCheck() { withAnimation(.easeOut(duration: 0.3)) { overlay.model.caption = nil } }
                    if !overlay.isSpeakingCheck() && !overlay.isPlaying { self.speaking = false }
                }
            }
        }
        overlay.speakingProbe = { [weak self] in self?.narrator.isSpeaking ?? false }
        overlay.model.explore = { [weak self] id, label in self?.explore(diagram: id, part: label) }
        overlay.narrate = { [weak self] line in
            guard let self, self.voiceOn else { return false }
            _ = await self.narrator.speakAndWaitForStart(line)
            return true
        }
    }

    /// Reopen a saved chat to read or continue it.
    func open(_ chat: SavedChat) {
        newConversation()
        restoring = true
        chatID = chat.id
        chatStarted = chat.started
        lines = chat.lines.map { ChatLine(role: $0.role == "user" ? .user : .assistant, text: $0.text) }
        restoring = false
    }

    /// Fast first pass: Sonnet at low effort (answer in seconds), unless the user turned it off.
    private var fastModel: String { settings.fastFirst ? "sonnet" : settings.cliModel }
    private var fastEffort: String { settings.fastFirst ? "low" : settings.effort }

    /// Smart model choice: Haiku for quick jobs, Sonnet for most, your chosen model for hard thinking.
    /// The user can read this answer on the screen: the answer sheet, or captions while it is spoken.
    var wordsOnScreen: Bool { overlay.answerOnScreen || (voiceOn && settings.captions) }

    /// The part of a reply that can be spoken now: whole sentences only while it's still being written, the rest at the end.
    static func speakable(_ full: String, from start: Int, final: Bool) -> (String, Int) {
        let rest = String(full.dropFirst(start))
        if final { return (rest.trimmingCharacters(in: .whitespacesAndNewlines), full.count) }
        // a sentence ends at . ! ? followed by a space and something that starts a sentence (so not "3.5" or "e.g. this")
        guard let r = rest.range(of: #"[.!?]["”’')]*\s+(?=[A-Z"“‘'])"#, options: [.regularExpression, .backwards]) else { return ("", start) }
        let chunk = String(rest[..<r.upperBound])
        guard chunk.count >= 25 else { return ("", start) }
        return (chunk.trimmingCharacters(in: .whitespacesAndNewlines), start + chunk.count)
    }

    /// A short question with a one-line factual answer ("what's the capital of Australia", "how many legs does a spider
    /// have"): the fast model answers these as well, and starts speaking about twice as fast. Anything about the screen,
    /// asking to explain, show, draw or do something, stays on the main model.
    static func isShortFact(_ request: String) -> Bool {
        let r = request.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let words = r.split(whereSeparator: { $0 == " " }).count
        guard words >= 3, words <= 12, ProcessInfo.processInfo.environment["NOTCH_NO_FAST_FACTS"] == nil else { return false }
        let starts = ["what's ", "what is ", "what was ", "what year", "who ", "when ", "where is ", "where's ", "which ",
                      "how many ", "how much ", "how old ", "how tall ", "how far ", "how long ", "is ", "are ", "was ",
                      "does ", "did ", "do ", "can ", "convert ", "define "]
        guard starts.contains(where: { r.hasPrefix($0) }) else { return false }
        // "what's the mom test" asks for an explanation (Haiku got it wrong); "what's the capital of X" is a lookup
        if r.hasPrefix("what's ") || r.hasPrefix("what is ") || r.hasPrefix("define "),
           !r.contains(" of "), !r.contains(where: \.isNumber) { return false }
        let deeper = ["this", "that", "these", "here", "screen", "my ", " me", " you", "explain", "why", "how does", "how do",
                      "draw", "show", "step", "teach", "compare", "difference", "work", "page", "error", "code", "open",
                      "click", "should i", "best", "plan", "write", "make", "create", " do in", " do when", "happen"]
        return !deeper.contains(where: { r.contains($0) })
    }

    private func route(_ request: String, round: Int, hasFiles: Bool) -> (String, String, ModelRouter.Tier) {
        guard settings.smartModels else { return (fastModel, fastEffort, .normal) }
        // a click-to-explore zoom is a normal explanation, however long its generated request is
        if request.hasPrefix("Zoom into \"") { return ("sonnet", "low", .normal) }
        let t = ModelRouter.tier(for: request, round: round, hasFiles: hasFiles)
        var pick = ModelRouter.pick(t, best: settings.cliModel, bestEffort: settings.effort)
        // Explanations and research deserve a bit more thought than quick answers.
        // Measured 2 Dec: medium effort doubles time-to-reply (2.2 s → 4.5 s) for normal explanations with no
        // visible gain, so only explicit depth requests get it.
        let deep = ["in depth", "more depth", "deeper", "max", "in detail", "thoroughly", "every detail", "fully"]
        if t == .normal && Self.isExplanation(request) && deep.contains(where: { request.lowercased().contains($0) }) {
            pick = ("sonnet", "medium")
        }
        if t == .normal, round == 0, !hasFiles, Self.isShortFact(request) { pick = ("haiku", "low") }
        if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("ROUTE \(t.rawValue) -> \(pick.0)/\(pick.1)") }
        return (pick.0, pick.1, t)
    }

    /// The sketch is on screen; now the chosen model draws the detailed version and it fades in.
    private func refineGraphic(_ g: JSON, question: String) {
        guard settings.fastFirst, settings.cliModel != "sonnet" || settings.effort != "low",
              let html = g["html"] as? String else { return }
        // 3D models are built live and then narrated; swapping in a redraw 40 s later would restart them mid-story.
        if html.contains("Kit3D") { return }
        refineTask?.cancel()
        overlay.setRefining(true)
        let title = g["title"] as? String ?? ""
        refineTask = Task { [weak self] in
            guard let self else { return }
            defer { self.overlay.setRefining(false) }
            let prompt = """
            You drew a quick sketch graphic for this question: "\(question)". Now draw the final, high-quality version of
            the same graphic (same topic, same size, same story beats and captions, same title "\(title)"), following the
            graphic style guide at its best: recognisable detailed shapes with depth, smooth explanatory motion, clean labels.
            Reply with one short sentence and exactly one element of type "graphic" (x, y, width, height can be 0).
            The sketch's html was:
            \(html.prefix(6000))
            """
            let t0 = Date()
            guard let a = try? await SubscriptionClient.ask(model: self.settings.cliModel,
                                                            system: Self.subscriptionPrompt + Self.references(for: question, force: true),
                                                            content: [["type": "text", "text": prompt]],
                                                            effort: self.settings.effort),
                  !Task.isCancelled,
                  let better = (a.ui["elements"] as? [JSON])?.first(where: { ($0["type"] as? String) == "graphic" }),
                  let newHTML = better["html"] as? String else {
                if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("REFINE failed after \(Int(Date().timeIntervalSince(t0)))s") }
                return
            }
            if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("REFINE done in \(Int(Date().timeIntervalSince(t0)))s") }
            self.overlay.upgradeGraphic(html: newHTML, title: better["title"] as? String)
        }
    }

    /// Undo what Notch typed: ⌘Z in that app, once per typing step.
    func undoTyping(_ line: ChatLine) {
        guard line.undoTyping > 0 else { return }
        line.undoApp?.activate()
        Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            for _ in 0..<line.undoTyping { _ = MacStep.press("cmd+z"); try? await Task.sleep(nanoseconds: 150_000_000) }
            if let i = lines.firstIndex(where: { $0.id == line.id }) { lines[i].undoTyping = 0; lines[i].text += ", undone" }
        }
    }

    /// Show the "Let Notch click and type" pill; wait until Accessibility is on (or the user says not now).
    func ensureAccessibility() async -> Bool {
        if MacStep.canControlInput { return true }
        let watcher = Task { @MainActor [weak self] in
            // Poll while the pill is up: as soon as it's switched on, continue.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if MacStep.canControlInput, let c = self?.accessAsk { self?.accessAsk = nil; self?.accessWaiting = false; c.resume(returning: true); return }
            }
        }
        let ok = await withCheckedContinuation { c in accessAsk = c }
        watcher.cancel()
        accessWaiting = false
        return ok || MacStep.canControlInput
    }

    func openAccessibilitySettings() {
        accessWaiting = true
        // Opens the right list and floats a "drag me in" card beside System Settings.
        PermissionHelper.shared.show(.accessibility)
    }

    func declineAccessibility() {
        let c = accessAsk; accessAsk = nil; accessWaiting = false; c?.resume(returning: false)
    }

    // MARK: Read with me

    func toggleReading() { readingMode ? stopReading() : startReading() }

    func startReading() {
        guard !readingMode else { return }
        readingMode = true
        lastPageText = ""
        let front = PersonalContext.visibleApp()
        if front?.bundleIdentifier != Bundle.main.bundleIdentifier { targetApp = front }
        // Re-read about a second after the user stops scrolling.
        scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel, .keyUp]) { [weak self] _ in
            MainActor.assumeIsolated { self?.pageMaybeChanged() }
        }
        readPage()
    }

    func stopReading() {
        readingMode = false
        readingTask?.cancel(); readSettle?.cancel()
        if let m = scrollMonitor { NSEvent.removeMonitor(m); scrollMonitor = nil }
        overlay.newQuestion()
        islandNote = nil
    }

    private func pageMaybeChanged() {
        guard readingMode else { return }
        readSettle?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.readPage() }
        readSettle = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: w)
    }

    /// Look at the page; if it changed, pin a plain-words note beside each equation.
    private func readPage() {
        guard readingMode else { return }
        readingTask?.cancel()
        readingTask = Task { [weak self] in
            guard let self else { return }
            let front = PersonalContext.visibleApp()
            if front?.bundleIdentifier != Bundle.main.bundleIdentifier { self.targetApp = front }
            let (blocks, mapping) = await self.captureScreen()
            guard self.readingMode, !Task.isCancelled, let mapping else { return }
            let text = blocks.compactMap { $0["text"] as? String }.joined()
            // Only re-read when the page really changed (saves usage).
            if Self.similarity(text, self.lastPageText) > 0.8 { return }
            self.lastPageText = text
            self.islandNote = "Reading the page…"
            let prompt = """
            READ WITH ME mode. The user is reading this page (likely a research paper) and wants to read faster.
            For EACH equation or formula visible (max 5, top to bottom), add one element of type "margin": x,y,width,height =
            the equation's exact box (from Text on screen / the screenshot), title = its name or number ("Eq. 1: Attention"),
            body = what it does in plain words (max 16 words, noob-friendly, no jargon), items = up to 3 symbol meanings
            like "dₖ = key size". If there are no equations, explain the 1-2 most important technical terms the same way.
            Reply must be empty (silent mode). No other elements, no steps, no visual.
            """
            let content = blocks + [["type": "text", "text": prompt]]
            guard let a = try? await SubscriptionClient.ask(model: "sonnet", system: Self.subscriptionPrompt,
                                                            content: content, effort: "low"),
                  self.readingMode, !Task.isCancelled else { self.islandNote = nil; return }
            self.islandNote = nil
            let notes = ((a.ui["elements"] as? [JSON]) ?? []).filter { ($0["type"] as? String) == "margin" }
            _ = self.overlay.show(spec: ["elements": notes], mapping: mapping)
        }
    }

    /// Rough similarity of two page texts (shared words / all words).
    static func similarity(_ a: String, _ b: String) -> Double {
        let wa = Set(a.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })), wb = Set(b.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }))
        guard !wa.isEmpty || !wb.isEmpty else { return 1 }
        return Double(wa.intersection(wb).count) / Double(max(1, wa.union(wb).count))
    }

    /// Questions that deserve a visual beside the answer.
    static func isExplanation(_ r: String) -> Bool {
        let t = r.lowercased()
        return ["explain", "what is", "what's", "whats", "how does", "how do", "why", "walk me", "teach", "happening",
                "show me", "understand", "compare", "difference", "works"].contains { t.contains($0) }
    }

    /// Safety net: an explanation arrived with only marks — get the visual on its own (fast model, text only).
    private func fetchVisual(for request: String, reply: String, mapping: ScreenMapping) async {
        islandNote = "Drawing it for you…"
        defer { islandNote = nil }
        let prompt = "The user asked: \"\(request)\". You answered: \"\(reply)\". Now give ONLY the visual for this explanation in the visual field (kind, title as the idea, 3-6 stages with short labels and details, colours by meaning, a takeaway; place it at x 1100, y 140, width 560, height 420 unless the screen needs otherwise). Leave reply short and elements empty."
        guard let a = try? await SubscriptionClient.ask(model: "sonnet", system: Self.subscriptionPrompt,
                                                        content: [["type": "text", "text": prompt]], effort: "low"),
              !Task.isCancelled, let v = a.visual else { return }
        _ = overlay.show(spec: ["elements": [v], "keep_existing": true], mapping: mapping)
    }

    /// Stop whatever is running (Esc).
    /// Cut Notch off mid-explanation, like interrupting a person: voice, captions and the drawing
    /// queue stop at once; what is already on screen stays (esc again clears it).
    /// The user is starting to ask (talk keys down, typing): get the prompt cache and voice ready
    /// while they speak, so the answer comes back seconds sooner.
    /// The system prompt, byte-identical between questions so Claude's prompt cache is reused.
    static func systemPrompt(quick: Bool) -> String {
        (quick ? subscriptionQuickPrompt : subscriptionPrompt) + commandPrompt + Memory.context()
    }

    func prewarm() {
        // No prompt-cache warm-up: measured 15 Dec, Claude Code's cache was still warm after 5.5 min idle, and a
        // warm-up running while the user talks competed with the real question (slower, not faster).
        if voiceOn && Narrator.engine == "builtin" { LocalVoice.shared.warmUp() }
        FastClicks.shared.wake()              // only if the user switched "Faster clicks" on
        // Start Claude for the two likeliest kinds of question (something to explain, something to do). Whichever
        // matches is used; nothing is sent and no tokens are spent until then.
        if settings.provider == "subscription" {
            for quick in [false, true] { SubscriptionClient.standby(model: "sonnet", system: Self.systemPrompt(quick: quick), effort: "low") }
        }
        lookAhead()
    }

    /// The user scrolled while talking: take the picture again once the page has settled, so it is ready in time.
    private func scrolledWhileListening() {
        guard phase == .listening else { return }
        relook?.cancel()
        relook = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, !Task.isCancelled, self.phase == .listening else { return }
            self.lookAhead()
        }
    }
    private var relook: Task<Void, Never>?

    private func lookAhead() {
        // Look at the screen while the user is still talking (only when no "may I look?" question is needed),
        // so the first round doesn't wait for the screenshot and screen text after they let go.
        preShot?.cancel(); preShot = nil
        if !needsLookConsent {
            preShotWindow = Self.frontWindowSignature(); preShotAt = Date()
            preShot = Task { @MainActor [weak self] in
                guard let self else { return ([], nil) }
                return await self.captureScreen()
            }
        }
    }
    private var preShot: Task<([JSON], ScreenMapping?), Never>?
    private var preShotWindow = ""
    private var preShotAt = Date.distantPast
    private var needsLookConsent: Bool {
        guard markedRegion == nil, !Self.testAutoApprove, settings.askBeforeLooking, !settings.bypassApprovals,
              let id = targetApp?.bundleIdentifier else { return false }
        return !Privacy.alwaysAllowed.contains(id) && !Privacy.sessionAllowed.contains(id) && !Privacy.isPrivate(targetApp)
    }

    /// The user clicked a box in a diagram: zoom into that part, drawn and explained step by step in the
    /// same card (click-to-explore).
    private var lastExplore: (part: String, at: Date)?
    func explore(diagram id: UUID, part: String) {
        // one click = one zoom: ignore repeats of the same part while it's being answered or within 3 s
        if let l = lastExplore, l.part == part, phase == .thinking || Date().timeIntervalSince(l.at) < 3 { return }
        lastExplore = (part, Date())
        guard let d = overlay.model.elements.first(where: { $0.id == id }) else { return }
        overlay.model.exploringID = id
        overlay.model.exploringLabel = part
        overlay.replaceTarget = id
        let parts = d.nodes.isEmpty ? (DiagramHit.frames[id]?.map(\.label) ?? []) : d.nodes.map(\.label)
        ask(Self.zoomRequest(title: d.title, parts: parts, part: part))
        // show the user's click as a normal question in the chat
        if let i = lines.lastIndex(where: { $0.role == .user }) { lines[i] = ChatLine(role: .user, text: "Tell me about \"\(part)\"") }
    }

    /// The question or the answer is about places on a map (a trip, sights, food near, a route, "I'll pin…").
    static func wantsMap(request: String, reply: String) -> Bool {
        let q = request.lowercased(), r = reply.lowercased()
        let trip = ["trip", "itinerary", "travel to", "visit", "places to", "things to do", "sightseeing", "route", "road trip",
                    "restaurants", "cafes", "cafés", "food near", "near me", "where to eat", "where to stay"]
        return trip.contains(where: { q.contains($0) }) || r.contains("on a map") || r.contains("pin the") || r.contains("pinning")
    }

    static func zoomRequest(title: String, parts: [String], part: String) -> String {
        "Zoom into \"\(part)\" (I clicked it in your diagram \"\(title)\": \(parts.joined(separator: " → "))). "
            + "Draw ONE new diagram (in visual, kind diagram) that shows what happens inside \"\(part)\", step by step: 3-6 boxes in flow order, "
            + "each with its say, titled \"\(title) › \(part)\", plus a one-line takeaway. Keep the reply to one short sentence."
    }

    /// Something finished in the background (an agent job): say it and keep it in the chat.
    func announce(_ text: String) {
        lines.append(ChatLine(role: .assistant, text: text))
        narrator.muted = false      // news from a background job is new, not the answer that was cut off
        if voiceOn { narrator.speak(text) }
    }

    func interrupt() {
        narrator.muted = true       // the answer still streaming in must not start talking again
        narrator.stop()
        overlay.stopPlayback()
        speaking = false
    }

    func stop() {
        overlay.stopPlayback()
        speaking = false
        declineAccessibility()
        refineTask?.cancel()
        task?.cancel()
        if let a = approval { approval = nil; a.continuation.resume(returning: false) }
        if let c = consent { consent = nil; c.continuation.resume(returning: .deny) }
        narrator.stop()
        guide.finish()
        islandNote = nil
        lookingAt = nil
        receipt = nil
        let wasActing = phase == .acting
        overlay.setActing(nil)
        if phase != .listening { phase = .idle }
        lines.append(ChatLine(role: .status, text: wasActing ? "Stopped. You're in control." : "Stopped"))
    }

    func newConversation() {
        chatID = UUID()
        chatStarted = Date()
        task?.cancel()
        if let a = approval { approval = nil; a.continuation.resume(returning: false) }
        history = []
        turnsInConversation = 0
        lines = []
        overlay.clear()
        TripBoard.shared.hide()
        WebGuide.shared.close()
        narrator.stop()
        phase = .idle
    }

    func ask(_ text: String) {
        let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return }
        narrator.muted = false      // a new question gets a voice again
        if taskRunning {
            let low = request.lowercased()
            if Self.isStopWord(low) { lines.append(ChatLine(role: .user, text: request)); stop(); return }
            if let a = approval {
                // talking while the Allow card is up: "yes" allows it; anything else declines it and steers
                lines.append(ChatLine(role: .user, text: request))
                if Self.isYes(low) { resolveApproval(true); return }
                steering.append(request)
                approval = nil
                a.continuation.resume(returning: false)
                lines.append(ChatLine(role: .status, text: "Changing course"))
                return
            }
            // Steer, don't restart: the next round of the running task gets it, like telling a person mid-way.
            steering.append(request)
            lines.append(ChatLine(role: .user, text: request))
            lines.append(ChatLine(role: .status, text: "Got it, changing course"))
            if phase == .listening { phase = .thinking }
            return
        }
        if !continuing { topicStarted = Date() }
        continuing = false
        receipt = nil
        LiveGraphic.shared.fallbackTitle = LiveGraphic.titleFrom(question: request)
        // pills that were shown and passed over: after 6 in a row they rest for 4 hours (no nagging)
        if !nextSteps.isEmpty {
            if nextSteps.contains(where: { $0.caseInsensitiveCompare(request) == .orderedSame }) { pillsIgnored = 0 }
            else { pillsIgnored += 1; if pillsIgnored >= 6 { pillsRestUntil = Date().addingTimeInterval(4 * 3600); pillsIgnored = 0 } }
            nextSteps = []
        }
        // "read with me" / "stop reading": the reading companion, no model call needed.
        let low = request.lowercased()
        if low.contains("read with me") || low.contains("read along") || low.contains("reading mode") {
            lines.append(ChatLine(role: .user, text: request))
            lines.append(ChatLine(role: .assistant, text: "Reading with you. Scroll at your own pace, I'll pin a note beside each equation. ⌃⌥R to stop."))
            startReading(); return
        }
        if readingMode && (low.contains("stop reading") || low == "stop") { stopReading(); return }
        // Simple asks (timer, volume, music, focus, open an app, run a Shortcut): done on the Mac, no Claude call.
        let instantHit = Instant.match(request)
        if let h = instantHit, Instant.tryFirst.contains(h.command) {
            // Tried on the Mac first (control list, menus, screen text, search box...): a few ms to half a second.
            // When it can't do it clearly, the ask goes to Claude exactly as before.
            let started = Date()
            let allowed = lookAllowed()
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let reply = await Instant.attempt(h, allowedToLook: allowed) {
                    ClaudeStandby.shared.clear()
                    self.narrator.stop()
                    self.lines.append(ChatLine(role: .user, text: request))
                    self.lines.append(ChatLine(role: .assistant, text: reply))
                    if self.voiceOn { self.narrator.speak(reply) }
                    UsageLog.shared.recordInstant(title: request, seconds: Date().timeIntervalSince(started))
                    if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("INSTANT \(request) -> \(reply) in \(Int(Date().timeIntervalSince(started) * 1000)) ms") }
                    return
                }
                if ProcessInfo.processInfo.environment["NOTCH_INSTANT_ONLY"] == "1" {
                    print("INSTANT-ONLY: '\(request)' not done locally (\(h.command)), nothing sent to Claude")
                    return
                }
                self.sendToClaude(request)
            }
            return
        }
        // Dev/automation runs: only instant commands and quick clicks, never a Claude round acting on a guess.
        if instantHit == nil, ProcessInfo.processInfo.environment["NOTCH_INSTANT_ONLY"] == "1" {
            print("INSTANT-ONLY: no instant match for '\(request)', nothing done")
            if ProcessInfo.processInfo.environment["NOTCH_BENCH"] == "1" { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) } }
            return
        }
        if let hit = instantHit {
            ClaudeStandby.shared.clear()
            narrator.stop()
            lines.append(ChatLine(role: .user, text: request))
            let started = Date()
            Task { @MainActor [weak self] in
                let reply = await Instant.run(hit)
                guard let self else { return }
                if !reply.isEmpty {
                    self.lines.append(ChatLine(role: .assistant, text: reply))
                    if self.voiceOn { self.narrator.speak(reply) }
                }
                UsageLog.shared.recordInstant(title: request, seconds: Date().timeIntervalSince(started))
                if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("INSTANT \(request) -> \(reply) in \(Int(Date().timeIntervalSince(started) * 1000)) ms") }
            }
            return
        }
        sendToClaude(request)
    }

    /// May Notch read this app's screen without asking (for clicking words it reads on screen)?
    private func lookAllowed() -> Bool {
        guard let app = PersonalContext.visibleApp(), !Privacy.isPrivate(app) else { return false }
        if Self.testAutoApprove || !settings.askBeforeLooking || settings.bypassApprovals { return true }
        let id = app.bundleIdentifier ?? ""
        return Privacy.alwaysAllowed.contains(id) || Privacy.sessionAllowed.contains(id)
    }

    /// The normal path: Claude looks, answers or acts.
    private func sendToClaude(_ request: String) {
        task?.cancel()
        if let a = approval { approval = nil; a.continuation.resume(returning: false) }
        if let c = consent { consent = nil; c.continuation.resume(returning: .deny) }
        narrator.stop()
        jobName = nil
        overlay.newQuestion()      // (a background redraw keeps going; a new graphic replaces it)      // explanations stay so follow-ups can refer to them
        // We are a non-activating accessory app, so the user's app stays frontmost.
        let front = PersonalContext.visibleApp()
        if front?.bundleIdentifier != Bundle.main.bundleIdentifier { targetApp = front }
        lines.append(ChatLine(role: .user, text: request))
        if voiceOn && Narrator.engine == "builtin" { LocalVoice.shared.warmUp() }   // ready by the time the answer comes
        draftLine = nil
        overlay.onLiveProgress = { [weak self] n, is3D in
            guard let self, self.phase != .idle else { return }
            self.islandNote = is3D ? "Building it in 3D, \(n) parts" : "Drawing it, \(n) parts"
        }
        task = Task { await run(request) }
    }

    func resolveApproval(_ ok: Bool) {
        guard let a = approval else { return }
        approval = nil
        if !ok { declined[Self.actionKey(a.title)] = Date() }       // "not now": don't ask the same thing again for a while
        a.continuation.resume(returning: ok)
    }
    /// Actions the user said "not now" to, with when (asked again only after 30 minutes).
    private var declined: [String: Date] = [:]
    static func actionKey(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init)).prefix(80).description
    }

    func resolveConsent(_ c: ScreenConsent) {
        guard let p = consent else { return }
        consent = nil
        p.continuation.resume(returning: c)
    }

    // MARK: - Screen

    /// Average brightness (0 dark … 1 light) of a screenshot, from a tiny 24 px thumbnail.
    static func brightness(of data: Data) -> Double? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                   kCGImageSourceThumbnailMaxPixelSize: 24] as CFDictionary) else { return nil }
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return Double(px.reduce(0) { $0 + Int($1) }) / Double(max(1, px.count)) / 255
    }

    /// Note the screen's brightness for the model and the overlay (dark screens get dark looks).
    private func noteBrightness(_ data: Data) -> String {
        guard let b = Self.brightness(of: data) else { return "" }
        overlay.darkScreen = b < 0.33
        if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("BRIGHTNESS \(Int(b * 100))% dark=\(overlay.darkScreen)") }
        return overlay.darkScreen
            ? " The screen is mostly DARK (brightness \(Int(b * 100))%): use dark looks only (graphics: cutaway, math, glass, flat or blueprint; diagrams and explainers: board). No light paper/editorial/specimen cards here."
            : ""
    }

    /// The front window (owner pid, window number, title) at the moment of the last screenshot. Steps check it
    /// before clicking or typing: acting on an old picture of a screen that has since changed goes to the wrong place.
    private var shotWindow: String?
    /// The last task ended with done = true (its on-screen plan then ticks fully before fading).
    private var lastRunFinished = false
    /// A task is running (thinking/acting rounds), so what the user says now steers it instead of starting over.
    private(set) var taskRunning = false
    /// What the user said while Notch was working, for the next round ("make it big", "no, the other one").
    private var steering: [String] = []
    /// Everything the user said mid-task so far, repeated to every later round so it isn't forgotten.
    private var steeredSoFar: [String] = []
    /// Extra rounds granted by steering, so a long back-and-forth isn't cut off at maxRounds.
    private var steerRounds = 0
    static func isStopWord(_ low: String) -> Bool {
        let t = low.trimmingCharacters(in: CharacterSet(charactersIn: " .!,"))
        return ["stop", "cancel", "never mind", "nevermind", "forget it", "that's enough", "stop it", "stop that", "wait stop"].contains(t)
    }
    static func isYes(_ low: String) -> Bool {
        let t = low.trimmingCharacters(in: CharacterSet(charactersIn: " .!,"))
        return ["yes", "yeah", "yep", "go", "go ahead", "do it", "ok", "okay", "sure", "send it", "allow", "yes please", "yes do it"].contains(t)
    }

    /// The last round ran steps (so the next one only checks the result and carries on).
    private var actedLastRound = false
    /// This run was started by the user's own trigger (a finger snap they set up): its steps don't ask again.
    var preapproved = false

    /// "Open TextEdit and…", "move the crit to tomorrow", "send it": things to do, not questions to answer.
    /// "Open some articles and teach me", "walk me through this paper", "keep going": a lesson across several pages.
    /// It keeps the teaching brief and the better model to the end, and only stops when the lesson is finished.
    static func isLesson(_ request: String, after earlier: [String]) -> Bool {
        func teaches(_ s: String) -> Bool {
            let t = s.lowercased()
            return ["teach", "learn", "walk me", "walk through", "step by step", "line by line", "read it with me", "highlight",
                    "show me visually", "reference article", "some articles", "explain this paper", "explain the paper",
                    "go through", "understand this"].contains { t.contains($0) }
        }
        if teaches(request) { return true }
        let t = request.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .,!?"))
        let carryOn = ["continue", "keep going", "go on", "next", "carry on", "why are you stopping", "don't stop", "more"]
        return t.split(separator: " ").count <= 10 && carryOn.contains { t.hasPrefix($0) || t.contains("why are you stopping") }
            && earlier.suffix(3).contains(where: teaches)
    }

    static let lessonNotes = """

    THIS IS A LESSON: you lead it from start to finish without the user having to say "continue".
    - Plan 3 to 5 stops (pages, or parts of the page on screen) that together teach the topic. Say the plan in one sentence.
    - Each round is one stop. First explain what is on screen NOW: 2-4 marks on the exact lines or parts that matter, each
      with a say that explains what it means in plain words. Then, in the same answer, put the step that goes to the next
      stop (open_url for a page you know, or scroll) and done false. Notch finishes speaking before it moves.
    - The page you asked for is in the NEXT screenshot: never describe it before you see it. If a page is blocked, empty or
      shows a login wall, leave reply empty, mark nothing and open another source.
    - Never guess an article's address. For articles, FIRST find links that exist: in round 1, along with your one-sentence plan,
      use {kind:"read_page", value:"https://html.duckduckgo.com/html/?q=<words>"} (invisible), then open the best results.
      Never show a search page. Addresses you are sure of (an official home page, Wikipedia, arXiv) can be opened directly.
    - A paper on arXiv: open https://arxiv.org/html/<id> (figures and text can be marked), not the PDF.
    - Go straight to the part that matters: add #:~:text=<its exact first words, %20 for spaces> to the address, or scroll.
      While still scrolling towards it, leave reply empty. If it isn't there after 3 scrolls, teach it with your own diagram.
    - Leave "answer" and "next" empty until the last stop. The last round: no steps, done true, a spoken summary that ties the
      stops together, and the full written answer.
    """

    static func isActionRequest(_ request: String) -> Bool {
        var r = request.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        for p in ["hey notch,", "hey notch", "can you", "could you", "please", "and then", "now", "okay", "ok", "so"] where r.hasPrefix(p) {
            r = String(r.dropFirst(p.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ,."))
        }
        let verbs = ["open", "close", "move", "send", "reply", "write", "type", "make a", "make it", "create", "add", "delete", "remove",
                     "order", "buy", "play", "pause", "start", "stop", "schedule", "book", "attach", "take a", "record", "click",
                     "scroll", "go to", "search", "fill", "rename", "save", "download", "upload", "set", "turn", "change", "edit",
                     "hit", "press", "select", "copy", "paste", "forward", "archive", "mark", "put", "drag", "resize", "zoom"]
        return verbs.contains { r.hasPrefix($0 + " ") || r == $0 }
    }

    /// After open_app / open_url: carry on as soon as the app is in front (at most 1.2 s), not after a fixed wait.
    /// cmd+n, cmd+t, cmd+shift+n…: shortcuts that open a window or tab.
    static func opensWindow(_ combo: String) -> Bool {
        let c = combo.lowercased().replacingOccurrences(of: " ", with: "")
        return ["cmd+n", "cmd+t", "cmd+shift+n", "command+n", "command+t", "cmd+option+n"].contains(c)
    }
    /// Wait until the target app's focused window changes (the new one is up), at most ~1 s.
    static func waitForNewWindow() async {
        let before = frontWindowSignature()
        let start = Date()
        try? await Task.sleep(nanoseconds: 120_000_000)
        while Date().timeIntervalSince(start) < 1.0 {
            if frontWindowSignature() != before { try? await Task.sleep(nanoseconds: 120_000_000); return }
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
    }
    static func waitForFront(appNamed name: String?) async {
        let start = Date()
        try? await Task.sleep(nanoseconds: 250_000_000)
        while Date().timeIntervalSince(start) < 1.2 {
            if let name, let front = NSWorkspace.shared.frontmostApplication?.localizedName,
               front.lowercased().contains(name.lowercased()) || name.lowercased().contains(front.lowercased()) {
                try? await Task.sleep(nanoseconds: 150_000_000)      // its window draws
                return
            }
            try? await Task.sleep(nanoseconds: 80_000_000)
        }
    }
    static func frontWindowSignature() -> String {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let me = ProcessInfo.processInfo.processIdentifier
        // the top normal window (layer 0) that isn't Notch's own
        let w = list.first { ($0[kCGWindowLayer as String] as? Int) == 0 && ($0[kCGWindowOwnerPID as String] as? Int32) != me }
        let pid = w?[kCGWindowOwnerPID as String] as? Int32 ?? 0
        let num = w?[kCGWindowNumber as String] as? Int ?? 0
        let b = w?[kCGWindowBounds as String] as? [String: Any] ?? [:]          // moved, resized or on another monitor: look again
        let place = ["X", "Y", "Width", "Height"].map { "\((b[$0] as? NSNumber)?.intValue ?? 0)" }.joined(separator: ",")
        return "\(pid):\(num):\(w?[kCGWindowName as String] as? String ?? ""):\(place):\(NSScreen.screens.map { "\($0.frame)" }.joined())"
    }

    /// Dev only: an invisible test copy (NOTCH_AUTO_APPROVE=1) answers its own look/act questions, since no one can see them.
    static let testAutoApprove = AppDelegate.devRun && ProcessInfo.processInfo.environment["NOTCH_AUTO_APPROVE"] == "1"

    func setTargetForTests(_ a: NSRunningApplication?) { targetApp = a }
    func captureForTests() async -> (blocks: [JSON], mapping: ScreenMapping?) { await captureScreen() }
    private func captureScreen() async -> (blocks: [JSON], mapping: ScreenMapping?) {
        shotWindow = Self.frontWindowSignature()
        let appName = DemoStage.appName ?? targetApp?.localizedName ?? "unknown"
        if let testImage = ProcessInfo.processInfo.environment["NOTCH_TEST_IMAGE"],
           let data = FileManager.default.contents(atPath: testImage),
           let rep = NSBitmapImageRep(data: data), let screen = NSScreen.main {
            let m = ScreenMapping(displayFrame: screen.notchFrame,
                                  shotWidth: CGFloat(rep.pixelsWide), shotHeight: CGFloat(rep.pixelsHigh))
            return ([["type": "image", "source": ["type": "base64", "media_type": "image/png",
                                                  "data": data.base64EncodedString()]],
                     ["type": "text", "text": "Screenshot of the user's screen, \(rep.pixelsWide)x\(rep.pixelsHigh) pixels.\(noteBrightness(data))"]], m)
        }
        let region = markedRegion
        // Ask before looking (marking an area already counts as consent).
        if region == nil, !Self.testAutoApprove, settings.askBeforeLooking, !settings.bypassApprovals, let id = targetApp?.bundleIdentifier,
           !Privacy.alwaysAllowed.contains(id), !Privacy.sessionAllowed.contains(id), !Privacy.isPrivate(targetApp) {
            let choice = await withCheckedContinuation { cont in
                consent = PendingConsent(appName: appName, continuation: cont)
            }
            switch choice {
            case .deny:
                return ([["type": "text", "text": "(The user chose not to share their screen this time. Answer without it, or suggest marking an area.)"]], nil)
            case .always: Privacy.alwaysAllowed.insert(id)
            case .once: Privacy.sessionAllowed.insert(id)      // until Notch quits
            }
        }
        do {
            let scrolledBefore = LiveMarks.shared.scrolled
            let shots = try await CompanionScreenCaptureUtility.captureAllScreensAsJPEG(excludingBundleIDs: Privacy.privateBundleIDs)
            let shot: CompanionScreenCapture
            var front: (screen: NSScreen, window: CGRect, number: Int)?
            if let region, let s = shots.first(where: { $0.displayFrame == region.display }) { shot = s }
            else {
                // The monitor with the window they are using; the one with the mouse only if that can't be told.
                front = (targetApp?.processIdentifier).flatMap { LiveMarks.screen(ofFrontWindowOf: $0) }
                shot = shots.first(where: { s in front.map { $0.screen.frame == s.displayFrame } ?? false }) ?? shots.first(where: \.isCursorScreen) ?? shots[0]
            }
            // Kept so marks can be found again on the live screen (a demo rectangle isn't a whole display: left out).
            let seen = NSScreen.screens.contains { $0.frame == shot.displayFrame }
                ? LiveMarks.Reference(jpeg: shot.sharpData, display: shot.displayFrame, scrolled: scrolledBefore) : nil
            let privateNote = Privacy.isPrivate(targetApp)
                ? " The user is in \(appName), a private app: its window is blacked out and you must not try to read it." : ""
            if let region, let cropped = Self.crop(shot, to: region.rect) {
                var m = ScreenMapping(displayFrame: shot.displayFrame,
                                      pointsPerPixelX: region.rect.width / CGFloat(cropped.width),
                                      pointsPerPixelY: region.rect.height / CGFloat(cropped.height),
                                      offset: region.rect.origin)
                m.ref = seen
                var blocks: [JSON] = [["type": "image", "source": ["type": "base64", "media_type": "image/jpeg",
                                                                   "data": cropped.data.base64EncodedString()]],
                                      ["type": "text", "text": "The user marked this part of their screen (\(cropped.width)x\(cropped.height) pixels); the question is about it. Coordinates refer to this image.\(privateNote)\(noteBrightness(shot.imageData))"]]
                if let ocr = await ScreenText.lines(in: cropped.data), !ocr.isEmpty { blocks.append(["type": "text", "text": ocr]) }
                return (blocks, m)
            }
            // A tall or very wide monitor shrinks text until it can't be read: show the window they are using, sharp, instead.
            let density = CGFloat(shot.screenshotWidthInPixels) / shot.displayFrame.width
            if density < 0.7, seen != nil, let f = front, f.screen.frame == shot.displayFrame {
                let r = f.window.insetBy(dx: -12, dy: -12).intersection(CGRect(origin: .zero, size: shot.displayFrame.size)).integral
                if !r.isNull, max(r.width, r.height) * density * 1.2 < 1600, max(r.width, r.height) <= 1650,
                   let c = Self.crop(shot, to: r, sharp: true) {
                    var m = ScreenMapping(displayFrame: shot.displayFrame, pointsPerPixelX: r.width / CGFloat(c.width),
                                          pointsPerPixelY: r.height / CGFloat(c.height), offset: r.origin)
                    m.ref = seen
                    var blocks: [JSON] = [["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": c.data.base64EncodedString()]],
                                          ["type": "text", "text": "Screenshot of the window the user is working in, \(c.width)x\(c.height) pixels. App: \(appName).\(privateNote)\(noteBrightness(shot.imageData))"]]
                    if let ocr = await ScreenText.lines(in: c.data), !ocr.isEmpty { blocks.append(["type": "text", "text": ocr]) }
                    return (blocks, m)
                }
            }
            var m = ScreenMapping(displayFrame: shot.displayFrame,
                                  shotWidth: CGFloat(shot.screenshotWidthInPixels),
                                  shotHeight: CGFloat(shot.screenshotHeightInPixels))
            m.ref = seen
            var blocks: [JSON] = [["type": "image", "source": ["type": "base64", "media_type": "image/jpeg",
                                                               "data": shot.imageData.base64EncodedString()]],
                                  ["type": "text", "text": "Screenshot of the user's screen, \(shot.screenshotWidthInPixels)x\(shot.screenshotHeightInPixels) pixels. App the user is working in: \(appName).\(privateNote)\(noteBrightness(shot.imageData))"]]
            if let ocr = await ScreenText.lines(inSharp: shot.sharpData, scale: Double(shot.screenshotWidthInPixels) / Double(max(1, shot.sharpWidth))), !ocr.isEmpty { blocks.append(["type": "text", "text": ocr]) }
            return (blocks, m)
        } catch {
            return ([["type": "text", "text": "(No screenshot: Screen Recording permission is missing. App the user is working in: \(appName).)"]], nil)
        }
    }

    /// Crops a capture to a region given in display points (top-left origin).
    private static func crop(_ shot: CompanionScreenCapture, to r: CGRect, sharp: Bool = false) -> (data: Data, width: Int, height: Int)? {
        guard let cg = NSBitmapImageRep(data: sharp ? shot.sharpData : shot.imageData)?.cgImage else { return nil }
        let sx = CGFloat(cg.width) / shot.displayFrame.width
        let sy = CGFloat(cg.height) / shot.displayFrame.height
        let px = CGRect(x: r.minX * sx, y: r.minY * sy, width: r.width * sx, height: r.height * sy).integral
        guard let c = cg.cropping(to: px),
              let d = NSBitmapImageRep(cgImage: c).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
        else { return nil }
        return (d, c.width, c.height)
    }

    // MARK: - Steps

    /// Ask once for a batch of steps, then run them in the user's app.
    private func runSteps(_ raw: [JSON], explanation: String, mapping: ScreenMapping?, skip: Int = 0) async -> (String, Bool) {
        // Notch's own features (timers, reminders, tracking) run straight away: they are local and safe.
        var report: [String] = []
        for j in raw where j["kind"] as? String == "app_command" {
            let name = j["value"] as? String ?? ""
            let out = await ModuleCenter.shared.run(name, args: j["args"] as? String ?? "")
            report.append("\(name): \(out)")
            lines.append(ChatLine(role: .status, text: out))
        }
        let steps = Array(raw.compactMap(MacStep.init).dropFirst(skip))
        guard !steps.isEmpty else {
            if skip > 0 { return (report.joined(separator: "\n"), false) }     // all of it already ran while the plan streamed
            return report.isEmpty ? ("No valid steps.", true) : (report.joined(separator: "\n"), false)
        }
        phase = .acting
        defer { overlay.setActing(nil) }                // the glow never outlives the steps
        let onlyScrolling = steps.allSatisfy { [.scroll, .open_url, .open_app, .read_page].contains($0.kind) }   // just looking: no Allow card
        let detail = steps.enumerated().map { "\($0.offset + 1). \($0.element.summary)" }.joined(separator: "\n")
        // Bypass mode skips the Allow card, except for steps that can't be undone.
        let risky = ["send", "pay", "buy", "purchase", "order", "delete", "remove", "submit", "post", "transfer", "checkout", "rm "]
        let isRisky = steps.contains { s in risky.contains { s.summary.lowercased().contains($0) } }
            || risky.contains { explanation.lowercased().contains($0) }
        let ok: Bool
        if onlyScrolling {
            // Reading a long page: scrolling is harmless and reversible, so no Allow card.
            // In a walkthrough, finish explaining this page before moving on.
            await overlay.waitUntilPlayed()
            if Task.isCancelled { return ("The user stopped it.", true) }
            pagesRead += 1
            islandNote = steps.contains { $0.kind == .open_url } ? "Opening a source…" : "Reading page \(pagesRead + 1)…"
            ok = true
        } else if Self.testAutoApprove && !isRisky {
            lines.append(ChatLine(role: .status, text: "Doing it (test auto-approve): \(explanation.isEmpty ? "\(steps.count) step(s)" : explanation)"))
            ok = true
        } else if preapproved {
            lines.append(ChatLine(role: .status, text: "Doing it (your trigger): \(explanation.isEmpty ? "\(steps.count) step(s)" : explanation)"))
            ok = true
        } else if settings.bypassApprovals && !isRisky {
            lines.append(ChatLine(role: .status, text: "Doing it (bypass mode): \(explanation.isEmpty ? "\(steps.count) step(s)" : explanation)"))
            ok = true
        } else if settings.trustedActions && !isRisky && steps.allSatisfy(Self.isTrustedStep) {
            ok = true
        } else if let d = declined[Self.actionKey(explanation.isEmpty ? "Do this?" : explanation)], Date().timeIntervalSince(d) < 1800 {
            lines.append(ChatLine(role: .status, text: "Not asking again: you said not now a moment ago"))
            return ("The user declined this same action a few minutes ago. Do not ask again; offer to guide them step by step instead.", true)
        } else {
            let expires = Date().addingTimeInterval(45)
            ok = await withCheckedContinuation { cont in
                let card = PendingApproval(title: explanation.isEmpty ? "Do this?" : explanation,
                                           detail: detail, continuation: cont, expires: expires)
                approval = card
                // no answer in 45 s counts as "not now" (never acts on silence)
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 45_000_000_000)
                    if let self, self.approval?.id == card.id { self.resolveApproval(false) }
                }
            }
        }
        guard ok, !Task.isCancelled else {
            lines.append(ChatLine(role: .status, text: "Skipped"))
            return ("The user declined. Do not retry; ask what they want instead.", true)
        }
        let touchesInput = steps.contains { [.type_text, .press_keys, .click, .drag].contains($0.kind) }
        MacStep.keysInOrder = steps.contains { $0.kind == .press_keys } && steps.contains { $0.kind == .type_text }
        let opensFirst = [.open_app, .open_url, .run_applescript].contains(steps[0].kind)   // the batch moves the window itself
        if skip == 0, touchesInput, !opensFirst, ProcessInfo.processInfo.environment["NOTCH_TEST_IMAGE"] == nil,
           let then = shotWindow, then != Self.frontWindowSignature() {
            // the user switched window or tab (or a dialog came up) while deciding: never click from an old picture
            lines.append(ChatLine(role: .status, text: "The screen changed, looking again before acting"))
            return ("NOT DONE: the front window changed after the screenshot (another window, tab or dialog is on top now). Nothing was clicked or typed. Look at the NEW screenshot and re-plan; if the target isn't visible, say what to bring forward instead of opening or activating apps.", false)
        }
        onBeforeSteps?()
        overlay.clear(keepAnswer: onlyScrolling)       // opening or scrolling a page: the user is still reading the answer
        // A short countdown before touching the user's apps, so they can see what's coming and stop it.
        let touches = steps.contains { [.type_text, .press_keys, .click, .drag].contains($0.kind) }
        if (touches || steps.contains { $0.kind == .scroll }) && !MacStep.canControlInput {   // opening a link or app needs no permission
            // Ask at the moment of need, then carry on by itself once it's switched on.
            let granted = await ensureAccessibility()
            if !granted {
                lines.append(ChatLine(role: .status, text: "Not clicking: Notch isn't allowed to click and type yet"))
                return ("The user hasn't allowed clicking/typing. Don't retry; instead guide them step by step (walkthrough) so they can click themselves.", true)
            }
        }
        if touches {
            let what = steps.first(where: { [.type_text, .press_keys, .click, .drag].contains($0.kind) })?.summary ?? "Acting"
            let trusted = settings.trustedActions && !isRisky && steps.allSatisfy(Self.isTrustedStep)
            let seconds = (skip > 0 || trusted) ? 0 : ((settings.bypassApprovals || Self.testAutoApprove || preapproved) ? 1 : 0)   // a press of Allow already was the "go"
            overlay.setActing(targetApp?.localizedName ?? "your Mac")
            for n in stride(from: seconds, through: 1, by: -1) {
                islandNote = "\(what) in \(n)…, esc stops"
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { islandNote = nil; lines.append(ChatLine(role: .status, text: "Stopped before acting")); return ("The user stopped it.", true) }
            }
            islandNote = jobName.map { "\($0), esc stops" } ?? "Working in \(targetApp?.localizedName ?? "your Mac"), esc stops"
        }
        // Beside the user, not instead of them: steps act on the target app without bringing it forward
        // (MacStep falls back to activating it only when a control can't be reached directly).
        MacStep.target = targetApp
        for step in steps {
            if Task.isCancelled { break }
            if step.kind == .click || step.kind == .drag, let m = mapping {
                // The buddy cursor flies to the target first, so the user sees what is clicked.
                await overlay.flyBuddy(to: m.point(step.x, step.y), label: step.value, hold: false)
            }
            let (msg, failed) = await step.perform(mapping: mapping)
            report.append("\(step.summary): \(msg)")
            if failed {
                lines.append(ChatLine(role: .error, text: msg))
                return (report.joined(separator: "\n"), true)
            }
            if step.kind == .open_app || step.kind == .open_url {
                await Self.waitForFront(appNamed: step.kind == .open_app ? step.value : nil)
            } else if step.kind == .press_keys, Self.opensWindow(step.value) {
                await Self.waitForNewWindow()       // typing before the new window is ready loses the first words
            } else {
                try? await Task.sleep(nanoseconds: 90_000_000)
            }
        }
        overlay.buddyReturn()
        islandNote = nil
        overlay.setActing(nil)
        var doneLine = ChatLine(role: .status, text: "Done: " + steps.map(\.summary).joined(separator: ", ") + (touches ? ". You're back in control." : ""))
        doneLine.undoTyping = steps.filter { $0.kind == .type_text }.count
        doneLine.undoApp = targetApp
        ActionLogModule.shared?.add(steps: steps.map(\.summary), app: targetApp, typed: doneLine.undoTyping)
        lines.append(doneLine)
        phase = .thinking
        return (report.joined(separator: "\n"), false)
    }

    // MARK: - Acting while the plan streams

    // Like Skydive's command stream: when no Allow card is needed (bypass mode, a trigger, tests), each step runs
    // the moment Claude finishes writing it, instead of after the whole plan. Risky or unusual steps stop the
    // stream; runSteps then handles the rest the normal way (with the Allow card if needed).
    private var streamQueue: [MacStep] = []
    private var streamDone: [MacStep] = []
    private var streamReport: [String] = []
    private var streamFailed = false
    private var streamStopped = true
    private var streamWorker: Task<Void, Never>?
    private var streamMapping: ScreenMapping?

    /// Safe, undoable steps that trusted mode runs without the Allow card. Scripts and quit/close/delete keys always ask.
    static func isTrustedStep(_ s: MacStep) -> Bool {
        switch s.kind {
        case .open_app, .open_url, .type_text, .scroll, .read_page, .click, .drag: return true
        case .press_keys:
            let k = s.value.lowercased().replacingOccurrences(of: " ", with: "")
            return !["cmd+q", "cmd+w", "cmd+option+w", "cmd+delete", "cmd+backspace", "cmd+shift+delete", "cmd+option+esc", "cmd+return", "cmd+enter"].contains(k)
        default: return false
        }
    }

    private func streamBegin(mapping: ScreenMapping?) {
        streamQueue = []; streamDone = []; streamReport = []; streamFailed = false
        streamStopped = false; streamWorker = nil; streamMapping = mapping
    }

    private func streamAdd(_ j: JSON) {
        guard !streamStopped else { return }
        guard steering.isEmpty, !(task?.isCancelled ?? false), let step = MacStep(j),
              ![.run_applescript, .read_page].contains(step.kind) else { streamStopped = true; return }
        if !(settings.bypassApprovals || Self.testAutoApprove || preapproved) && !Self.isTrustedStep(step) { streamStopped = true; return }
        let risky = ["send", "pay", "buy", "purchase", "order", "delete", "remove", "submit", "post", "transfer", "checkout", "rm "]
        if risky.contains(where: { step.summary.lowercased().contains($0) }) { streamStopped = true; return }
        if streamDone.isEmpty && streamQueue.isEmpty {
            // never click from an old picture: if the window changed since the screenshot, leave it to runSteps' check
            let touchesFirst = [.type_text, .press_keys, .click, .drag].contains(step.kind)
            if touchesFirst, ProcessInfo.processInfo.environment["NOTCH_TEST_IMAGE"] == nil,
               let then = shotWindow, then != Self.frontWindowSignature() { streamStopped = true; return }
        }
        streamQueue.append(step)
        if streamWorker == nil { streamWorker = Task { @MainActor [weak self] in await self?.streamDrain() } }
    }

    private func streamDrain() async {
        if streamDone.isEmpty {
            onBeforeSteps?()
            overlay.clear()
            phase = .acting
            MacStep.target = targetApp
            MacStep.keysInOrder = true          // later steps aren't known yet: keep keys and typing in one queue
            overlay.setActing(targetApp?.localizedName ?? "your Mac")
            islandNote = jobName.map { "\($0), esc stops" } ?? "Working in \(targetApp?.localizedName ?? "your Mac"), esc stops"
        }
        while !streamQueue.isEmpty {
            if task?.isCancelled ?? false || !steering.isEmpty { streamStopped = true; break }
            let step = streamQueue.removeFirst()
            if step.kind == .click || step.kind == .drag, let m = streamMapping {
                await overlay.flyBuddy(to: m.point(step.x, step.y), label: step.value, hold: false)
            }
            let (msg, failed) = await step.perform(mapping: streamMapping)
            streamReport.append("\(step.summary): \(msg)")
            if failed {
                streamFailed = true; streamStopped = true
                lines.append(ChatLine(role: .error, text: msg))
                break
            }
            streamDone.append(step)
            if step.kind == .open_app || step.kind == .open_url {
                await Self.waitForFront(appNamed: step.kind == .open_app ? step.value : nil)
            } else if step.kind == .press_keys, Self.opensWindow(step.value) {
                await Self.waitForNewWindow()
            } else {
                try? await Task.sleep(nanoseconds: 90_000_000)
            }
        }
        streamWorker = nil
    }

    /// The plan is fully written: let queued steps finish, then report what already ran.
    private func streamFinish() async -> (done: Int, report: String, failed: Bool) {
        await Task.yield()                      // steps handed over just before the answer closed
        while let w = streamWorker { await w.value }
        streamStopped = true
        guard !streamDone.isEmpty || streamFailed else { return (0, "", false) }
        overlay.buddyReturn()
        islandNote = nil
        overlay.setActing(nil)
        if !streamDone.isEmpty {
            let touched = streamDone.contains { [.type_text, .press_keys, .click, .drag].contains($0.kind) }
            var doneLine = ChatLine(role: .status, text: "Done: " + streamDone.map(\.summary).joined(separator: ", ") + (touched ? ". You're back in control." : ""))
            doneLine.undoTyping = streamDone.filter { $0.kind == .type_text }.count
            doneLine.undoApp = targetApp
            ActionLogModule.shared?.add(steps: streamDone.map(\.summary), app: targetApp, typed: doneLine.undoTyping)
            lines.append(doneLine)
        }
        phase = .thinking
        if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("STREAMED \(streamDone.count) step(s) while writing, failed=\(streamFailed)") }
        return (streamDone.count, streamReport.joined(separator: "\n"), streamFailed)
    }

    // MARK: - Loop

    private func run(_ request: String) async {
        let useSubscription = settings.provider == "subscription"
        guard useSubscription || settings.hasKey else {
            lines.append(ChatLine(role: .error, text: "Add your Anthropic API key in Settings (gear icon)."))
            return
        }
        phase = .thinking
        defer {
            if phase != .listening { phase = .idle }
            markedRegion = nil
            attachments = []
        }
        UsageLog.shared.begin(request)
        taskRunning = true
        steering = []; steeredSoFar = []; steerRounds = 0; lastRunFinished = false
        defer { taskRunning = false; steering = []; preapproved = false; overlay.endPlan(finished: lastRunFinished) }
        let benchStart = Date()
        Self.t0 = benchStart
        if useSubscription {
            await runSubscription(request)
        } else {
            await runAPI(request)
        }
        if ProcessInfo.processInfo.environment["NOTCH_BENCH"] == "1" {
            // Dev: how long a whole task took, and what Notch said and did, then quit.
            print(String(format: "BENCH total %.1fs", Date().timeIntervalSince(benchStart)))
            for l in lines { print("BENCH \(l.role): \(l.text.prefix(160))") }
            fflush(stdout)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
        }
        // Token use for this task (all its rounds), measured from Claude Code's own numbers, under the answer.
        let used = UsageLog.shared.finish()
        if used.calls > 0 && settings.showTokenUse { lines.append(ChatLine(role: .status, text: used.line, usage: true)) }
    }

    /// Subscription route: one structured `claude -p` call per round.
    /// Dev timing: seconds since the request started, printed with NOTCH_LOG=1.
    static var t0 = Date()
    static func tmark(_ what: String) {
        if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print(String(format: "T+%.2f %@", Date().timeIntervalSince(t0), what)) }
    }

    private func runSubscription(_ request: String) async {
        // The last ~6 exchanges (an answer is two lines: what was said and its card). Status lines don't count,
        // and old cards are shortened, so a long talk or a role-play keeps its thread without a big prompt.
        let talk = lines.dropLast().filter { $0.role == .user || $0.role == .assistant }.suffix(16)
        let earlier = talk.enumerated().map { i, l -> String in
            let limit = i >= talk.count - 4 ? 2000 : 400
            let t = l.text.count > limit ? String(l.text.prefix(limit)) + "…" : l.text
            return (l.role == .user ? "User: " : "You: ") + t
        }
        let lesson = Self.isLesson(request, after: lines.dropLast().filter { $0.role == .user }.map(\.text))
        var emptyRounds = 0
        var progress: [String] = []
        var guideStep = 0
        MacStep.checkLinks = lesson
        defer { guide.finish(); islandNote = nil; MacStep.checkLinks = false }
        pagesRead = 0
        var visualThisRequest = false
        for round in 0..<24 {
            // Reading a long page may take up to ~10 rounds; other tasks stop at maxRounds.
            if round >= (lesson ? 14 : Self.maxRounds) + steerRounds && guideStep == 0 && pagesRead == 0 { return }
            if pagesRead > 12 { return }
            if Task.isCancelled { return }
            var (screen, mapping) = ([JSON](), ScreenMapping?.none)
            var blocks: [JSON] = []
            let files = round == 0 ? attachments : []
            if !files.isEmpty {
                let (fb, _) = await FileReader.contentBlocks(for: files)
                blocks += fb
                blocks.append(["type": "text", "text": "The user attached the file(s) above; the question is about them."])
            } else {
                islandNote = "Looking at your screen…"
                lookingAt = DemoStage.appName ?? targetApp?.localizedName ?? "your screen"
                let tc = Date()
                if round == 0, let pre = preShot, Date().timeIntervalSince(preShotAt) < 30,
                   preShotWindow == Self.frontWindowSignature() {
                    (screen, mapping) = await pre.value            // taken while the user was talking
                    // …unless the page has moved or changed since: Claude must see what the user sees now.
                    if let ref = mapping?.ref, await LiveMarks.shared.changed(since: ref) {
                        (screen, mapping) = await captureScreen()
                        if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("TIMING the screen changed while listening: looked again") }
                    } else if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("TIMING used the screenshot taken while listening") }
                } else {
                    (screen, mapping) = await captureScreen()
                }
                preShot = nil
                if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" {
                    let chars = screen.compactMap { $0["text"] as? String }.map(\.count).reduce(0, +)
                    print("TIMING capture+ocr \(String(format: "%.2f", Date().timeIntervalSince(tc)))s, text chars \(chars)")
                }
                blocks = screen
            }
            Self.tmark("round \(round) screen ready")
            islandNote = "Thinking…"
            // a quiet counter so a long think never looks frozen
            let thinkStart = Date()
            let ticker = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard let self, let n = self.islandNote, n.hasPrefix("Thinking") else { continue }
                    let s = Int(Date().timeIntervalSince(thinkStart))
                    if s >= 3 { self.islandNote = "Thinking \(s)s" }
                }
            }
            defer { ticker.cancel() }
            if !earlier.isEmpty {
                blocks.append(["type": "text", "text": "Earlier in this conversation:\n" + earlier.joined(separator: "\n")])
            }
            let onScreen = overlay.describeDrawings
            if round == 0, !onScreen.isEmpty {
                blocks.append(["type": "text", "text": "Still on screen from your last answer:\n\(onScreen)\nIf the request is a follow-up about it, answer about it. To change or extend it, draw a new version (it replaces the old one); to point at a part of it, use arrow/circle/label with keep_existing."])
            }
            if round == 0 {
                let ctx = PersonalContext.lines(app: targetApp, currentChat: chatID)
                if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("CONTEXT\n\(ctx)\nCONTEXT-END") }
                blocks.append(["type": "text", "text": ctx])
            }
            blocks.append(["type": "text", "text": "User request: \(request)"])
            blocks += SeenImages.take()          // a camera photo a command just took
            if !steering.isEmpty {
                let said = steering.map { "\"\($0)\"" }.joined(separator: ", then ")
                steeredSoFar += steering
                steering = []
                steerRounds = min(steerRounds + 3, 12)
                blocks.append(["type": "text", "text": "While you were working, the user just said: \(said). Follow it now: it changes or adds to the task (it may refer to what is on screen, including anything you already did, which you should fix to match). If it's a new request, do that instead. Reply in a few words."])
            } else if !steeredSoFar.isEmpty {
                let said = steeredSoFar.map { "\"\($0)\"" }.joined(separator: ", then ")
                blocks.append(["type": "text", "text": "Mid-task the user changed the request: \(said). That overrides the original request where they differ; the task isn't done until the screen matches it."])
            }
            if !progress.isEmpty {
                blocks.append(["type": "text", "text": "Steps already done for this request (round \(round + 1)):\n"
                               + progress.joined(separator: "\n")
                               + "\nThe screenshot above is the screen now. Continue if more is needed, otherwise set done to true and say briefly what you did."])
            }
            let answer: SubscriptionAnswer
            // Show the answer as it is written: the reply the moment it's complete, then each drawing.
            var streamedReply: String?
            // Speech starts with the first finished sentence and keeps up as the rest is written.
            var spokenCount = 0
            let speakNew: (String, Bool) -> Void = { [weak self] full, final in
                guard let self, self.settings.speakReplies || self.liveChat else { return }
                let (chunk, n) = Self.speakable(full, from: spokenCount, final: final)
                spokenCount = n
                if !chunk.isEmpty { self.say(chunk) }
            }
            var streamedElements = 0
            var visualShown = false
            // One visual per question: a follow-up round (after steps ran) must not draw a second card on top of the first.
            let hadVisual = visualThisRequest
            var (useModel, useEffort, useTier) = route(request, round: round, hasFiles: !files.isEmpty)
            if lesson {
                if useTier == .quick || useModel == "haiku" { (useModel, useEffort, useTier) = ("sonnet", "low", .normal) }
            } else if round > 0, actedLastRound, !visualThisRequest, guideStep == 0, pagesRead == 0 {
                // mid-task: just check the result and do the next batch, like a fast human (quick model, lean brief)
                (useModel, useEffort, useTier) = ("haiku", "low", .quick)
            } else if round == 0, files.isEmpty, Self.isActionRequest(request), useTier == .normal {
                useTier = .quick          // a thing to do needs the acting brief, not the drawing and 3D manual
            }
            actedLastRound = false
            // The system prompt stays byte-identical between questions so Claude's prompt cache is reused
            // (any change re-sends all ~20k tokens: slower and dearer). Parts chosen per question ride in the message.
            let sys = Self.systemPrompt(quick: useTier == .quick)
            let parts = useTier == .quick ? (kit: "", refs: "")
                : Self.referenceParts(for: request + " " + (lines.last(where: { $0.role == .assistant })?.text ?? ""))
            let perQuestion = parts.refs + Self.commandDetail(for: request + " " + steering.joined(separator: " "))
                + (liveChat ? Self.livePrompt : "") + (lesson ? Self.lessonNotes : "")
            // The graphics kit (~5k tokens, identical for every drawing ask) is cached for an hour: without a marker
            // it was re-sent at full price every time. Only ONE marker fits: Claude Code already uses 3 of the API's 4.
            // Claude Code caches with a 1h TTL, so ours must be 1h too (a 1h marker after a 5m one is rejected).
            // The kit goes first, before the screenshot; the references and notes that change per ask follow it.
            var notes: [JSON] = []
            if !parts.kit.isEmpty {
                notes.append(["type": "text", "text": "Notes for this request (same authority as your instructions):\n" + parts.kit,
                              "cache_control": ["type": "ephemeral", "ttl": "1h"]])
            }
            if !perQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                notes.append(["type": "text", "text": (parts.kit.isEmpty ? "Notes for this request (same authority as your instructions):\n" : "")
                              + perQuestion])
            }
            blocks.insert(contentsOf: notes, at: 0)
            if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("PROMPT \(useTier.rawValue): \(sys.count) chars (~\(sys.count / 4) tokens)") }
            if let f = ProcessInfo.processInfo.environment["NOTCH_PRINT_PROMPT"] { try? sys.write(toFile: f, atomically: true, encoding: .utf8) }
            // A big question can think for several seconds before its first word: a tiny parallel Haiku call says
            // what's coming within ~2 s, so the user is never left with only a timer. The real reply replaces it.
            var answerLine: Int?
            openerTask?.cancel(); openerTask = nil
            mainThinking = false
            if round == 0, useTier == .hard, request.split(separator: " ").count >= 7, !request.hasPrefix("Zoom into"),
               !Self.isActionRequest(request), !liveChat,       // conversation mode: no filler, it may not be meant for us
               ProcessInfo.processInfo.environment["NOTCH_DRY_QS"] == nil {
                openerTask = Task { @MainActor [weak self] in
                    guard let a = try? await SubscriptionClient.ask(model: "haiku", system: Self.openerPrompt,
                                                                    content: [["type": "text", "text": "User request: \(request)"]], effort: "low"),
                          let self, !Task.isCancelled else { return }
                    // held until the main answer starts with a thinking block (a real wait); if it starts with the
                    // reply instead, that cancels this and the opener is dropped unspoken (never two openings)
                    while !self.mainThinking && !Task.isCancelled { try? await Task.sleep(nanoseconds: 100_000_000) }
                    guard !Task.isCancelled, self.draftLine == nil else { return }
                    let r = a.reply.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !r.isEmpty, r.count <= 140 else { return }
                    self.islandNote = r
                    self.lines.append(ChatLine(role: .assistant, text: r)); self.draftLine = self.lines.count - 1
                    if self.settings.speakReplies || self.liveChat { self.say(r) }
                    if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("OPENER \(r)") }
                }
            }
            let streamActs = !lesson && (settings.bypassApprovals || settings.trustedActions || Self.testAutoApprove || preapproved) && steering.isEmpty
                && guideStep == 0 && MacStep.canControlInput && ProcessInfo.processInfo.environment["NOTCH_NO_STREAM"] == nil
            if streamActs { streamBegin(mapping: mapping) } else { streamStopped = true }
            var stepSink: (@MainActor (JSON) -> Void)? = nil
            if streamActs { stepSink = { [weak self] j in self?.streamAdd(j) } }
            Self.tmark("round \(round) asking Claude")
            // A task that acts nearly always needs a next round (check the result, carry on): have it waiting.
            if !lesson, Self.isActionRequest(request) || round > 0 {
                let next = Self.systemPrompt(quick: true)
                Task { try? await Task.sleep(nanoseconds: 600_000_000); SubscriptionClient.standby(model: "haiku", system: next, effort: "low") }
            }
            do {
                answer = try await SubscriptionClient.ask(
                    model: useModel,
                    system: sys,
                    content: blocks,
                    effort: useEffort,
                    onPartial: { [weak self] reply, els in
                        guard let self, !Task.isCancelled else { return }
                        if let r = reply, !r.isEmpty {
                            self.openerTask?.cancel()
                            streamedReply = r
                            if let i = self.draftLine, i < self.lines.count { self.lines[i].text = r } else { self.lines.append(ChatLine(role: .assistant, text: r)) }
                            self.draftLine = nil
                            speakNew(r, true)
                        }
                        if let mapping, !els.isEmpty {
                            let vis = els.filter { $0["_visual"] as? Bool == true }
                            for v in vis where !hadVisual {
                                // a diagram drawn while it is written: first boxes open the card, later ones extend it
                                if v["_streaming"] as? Bool == true || v["_final"] as? Bool == true, self.overlay.isStreamingDiagram {
                                    self.overlay.extendStreamingDiagram(v, final: v["_final"] as? Bool == true)
                                } else if !visualShown {
                                    visualShown = true
                                    _ = self.overlay.show(spec: ["elements": [v], "keep_existing": true], mapping: mapping)
                                }
                            }
                            // a finished diagram from the elements list counts as delivered (never drawn twice at the end)
                            streamedElements += vis.filter { $0["_element"] as? Bool == true }.count
                            let els = els.filter { $0["_visual"] as? Bool != true }
                            guard !els.isEmpty else { return }
                            let kinds = els.compactMap { $0["type"] as? String }
                            self.islandNote = kinds.contains("graphic") ? "Drawing it for you…" : "Drawing…"
                            let showable = els.filter { !hadVisual || !["explainer", "diagram", "graphic"].contains($0["type"] as? String ?? "") }
                            if !showable.isEmpty { _ = self.overlay.show(spec: ["elements": showable, "keep_existing": streamedElements > 0 || hadVisual], mapping: mapping) }
                            streamedElements += els.count
                        } else if reply != nil {
                            self.islandNote = "Drawing…"
                        }
                    },
                    onStage: { [weak self] st in
                        guard let self else { return }
                        if st.hasPrefix("answer:") {
                            // the written card fills in as it is written
                            let t = String(st.dropFirst(7))
                            if self.settings.answersOnScreen { self.overlay.showAnswer(t) }
                            if let i = answerLine, i < self.lines.count { self.lines[i].text = t }
                            else { var l = ChatLine(role: .assistant, text: t); l.rich = true; self.lines.append(l); answerLine = self.lines.count - 1 }
                            return
                        }
                        if st.hasPrefix("job:") {
                            let j = String(st.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                            if !j.isEmpty, j.count <= 40 { self.jobName = j }
                            if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("JOB \(j)") }
                            return
                        }
                        if st.hasPrefix("reply:"), streamedReply == nil {
                            self.openerTask?.cancel()
                            speakNew(String(st.dropFirst(6)), false)
                            // the words as Claude writes them go to the chat (and are spoken, with captions); the island only shows its state
                            let t = String(st.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                            self.islandNote = self.wordsOnScreen ? "Answering…" : t.count > 46 ? "…" + String(t.suffix(45)) : t
                            if let i = self.draftLine, i < self.lines.count { self.lines[i].text = t }
                            else { self.lines.append(ChatLine(role: .assistant, text: t)); self.draftLine = self.lines.count - 1 }
                            return
                        }
                        if st == "thinking", streamedReply == nil { self.mainThinking = true }
                        if st == "thinking", streamedReply == nil, !(self.islandNote ?? "").hasPrefix("Thinking") { self.islandNote = "Thinking…" }
                        if st == "drawing" { self.islandNote = "Drawing…" }
                    },
                    onAnswer: { [weak self] text in
                        guard let self, !Task.isCancelled else { return }
                        LiveGraphic.shared.adoptAnswerHeading(text)
                        if self.settings.answersOnScreen { self.overlay.showAnswer(text) }
                        if let i = answerLine, i < self.lines.count { self.lines[i].text = text }
                        else { var l = ChatLine(role: .assistant, text: text); l.rich = true; self.lines.append(l) }
                    },
                    onStep: stepSink)
                openerTask?.cancel()
            } catch {
                streamStopped = true; streamWorker?.cancel()
                openerTask?.cancel()
                lookingAt = nil
                if Task.isCancelled { return }
                lines.append(ChatLine(role: .error, text: error.localizedDescription))
                return
            }
            if Task.isCancelled { streamStopped = true; streamWorker?.cancel(); return }
            var streamedCount = 0, streamedFailed = false
            if streamActs {
                let r = await streamFinish()
                streamedCount = r.done; streamedFailed = r.failed
                if !r.report.isEmpty { progress.append(r.report) }
            }
            if !answer.remember.isEmpty {
                Memory.remember(answer.remember)
                lines.append(ChatLine(role: .status, text: "Remembered: \(answer.remember)"))
            }
            islandNote = nil
            if let app = lookingAt, mapping != nil {
                // the receipt: which app's screen this answer used (the picture itself is already gone)
                let points = ((answer.ui["elements"] as? [JSON]) ?? []).contains { ["highlight", "point"].contains($0["type"] as? String ?? "") }
                receipt = points ? "Showing you in \(app)" : "Looked at \(app)"
                if let i = lines.lastIndex(where: { $0.role == .assistant }) { lines[i].lookedAt = app }
            }
            lookingAt = nil
            if overlay.isStreamingDiagram {
                if let v = answer.visual, v["type"] as? String == "diagram" { overlay.extendStreamingDiagram(v, final: true) }
                else { overlay.endStreamingDiagram() }
            }
            let allEls = (answer.ui["elements"] as? [JSON]) ?? []
            if let g = allEls.first(where: { ($0["type"] as? String) == "graphic" }) { refineGraphic(g, question: request) }
            else { overlay.dropUnfinishedGraphic() }        // a graphic started streaming but the answer has none: no stuck "Sketching…" card
            // The visual: draw it if the stream missed it; if an explanation came with no visual at all, ask for one.
            let hasVisualEl = allEls.contains { ["explainer", "diagram", "graphic"].contains($0["type"] as? String ?? "") }
            if let mapping, !visualShown, !hadVisual, let v = answer.visual {
                _ = overlay.show(spec: ["elements": [v], "keep_existing": true], mapping: mapping)
                visualShown = true
            }
            if visualShown || hasVisualEl { visualThisRequest = true }
            // Final answer of an explanation (first round, follow-up, or end of research) must come with a visual.
            // (No forced visual: Claude draws a card only when a picture teaches more than words; see WHEN TO DRAW.)
            // keep it as a lesson (only Notch's own drawing + voice lines; never a screenshot)
            if !hadVisual {
                LessonsModule.shared?.record(question: request, reply: answer.reply, answer: answer.answer,
                    elements: (answer.ui["elements"] as? [JSON] ?? []) + (answer.visual.map { [$0] } ?? []),
                    shot: mapping.map { CGSize(width: $0.displayFrame.width / $0.pointsPerPixelX, height: $0.displayFrame.height / $0.pointsPerPixelY) } ?? CGSize(width: 1440, height: 900))
            }
            // Places: the stops go on a map card with the real route, every time (not left to an optional step).
            let stopsGiven = (answer.ui["places"] as? [String]) ?? []
            let pinStepGiven = answer.steps.contains(where: { ($0["value"] as? String ?? "").hasPrefix("place.") })
            if !stopsGiven.isEmpty, !pinStepGiven {
                Task { _ = await ModuleCenter.shared.run("place.pin", args: stopsGiven.joined(separator: "; ")) }
            } else if stopsGiven.isEmpty, !pinStepGiven, Self.wantsMap(request: request, reply: answer.reply + " " + answer.answer) {
                // Guarantee, not hope: the answer is about places but listed none → pull them out with one tiny Haiku call.
                let text = answer.answer.isEmpty ? answer.reply : answer.answer
                Task {
                    if let a = try? await SubscriptionClient.ask(model: "haiku", system: "From the travel answer below, list only the places to pin, in visiting order, as 'Place, Town' in the places field. Reply with one short sentence.",
                                                                 content: [["type": "text", "text": String(text.prefix(4000))]], effort: "low"),
                       let stops = a.ui["places"] as? [String], !stops.isEmpty {
                        _ = await ModuleCenter.shared.run("place.pin", args: stops.prefix(10).joined(separator: "; "))
                    }
                }
            }
            if let mapping, allEls.count > streamedElements {
                // Anything the stream didn't deliver (or everything, if streaming was off). Never a second visual card.
                let rest = Array(allEls[streamedElements...]).filter { !hadVisual || !["explainer", "diagram", "graphic"].contains($0["type"] as? String ?? "") }
                if !rest.isEmpty { _ = overlay.show(spec: ["elements": rest, "keep_existing": streamedElements > 0 || hadVisual], mapping: mapping) }
            }
            if streamedReply == nil, !answer.reply.isEmpty, lines.last?.text != answer.reply {
                lines.append(ChatLine(role: .assistant, text: answer.reply))
                if (settings.speakReplies || liveChat) && answer.steps.isEmpty { speakNew(answer.reply, true) }
            }
            // Walkthrough: show ONE step, wait for the user (or "Do it for me"), then look again.
            if let g = answer.guide, let mapping, !answer.done {
                guideStep += 1
                if guideStep == 1 { onBeforeSteps?() }
                let instruction = g["instruction"] as? String ?? ""
                func num(_ k: String) -> Double { (g[k] as? NSNumber)?.doubleValue ?? 0 }
                let w = max(num("width"), 40), h = max(num("height"), 30)
                let x0 = num("x") - w / 2, y0 = num("y") - h / 2
                _ = overlay.show(spec: ["elements": [["type": "highlight", "x": x0, "y": y0, "width": w, "height": h,
                                                      "title": instruction]]], mapping: mapping)
                let target = CGRect(origin: mapping.point(x0, y0), size: mapping.size(w, h))
                if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("GUIDE step", guideStep, instruction, g); fflush(stdout) }
                islandNote = "Step \(guideStep): \(instruction)"
                phase = .acting
                let outcome = await guide.waitForStep(index: guideStep, instruction: instruction,
                                                      target: target, display: mapping.displayFrame)
                overlay.clear()
                islandNote = nil
                phase = .thinking
                switch outcome {
                case .stop:
                    lines.append(ChatLine(role: .status, text: "Walkthrough stopped"))
                    return
                case .userClicked:
                    progress.append("Step \(guideStep) (\(instruction)): the user did it.")
                case .skip:
                    progress.append("Step \(guideStep) (\(instruction)): the user skipped it.")
                case .doIt:
                    var canAct = MacStep.canControlInput
                    if !canAct { canAct = await ensureAccessibility() }
                    if canAct {
                        targetApp?.activate()
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        MacStep.click(at: MacStep.globalPoint(num("x"), num("y"), mapping))
                        progress.append("Step \(guideStep) (\(instruction)): done for the user.")
                    } else {
                        lines.append(ChatLine(role: .error, text: MacStep.axMessage))
                        return
                    }
                }
                try? await Task.sleep(nanoseconds: 800_000_000)   // let the app react
                continue
            }
            lastRunFinished = answer.done || (answer.steps.isEmpty && !Task.isCancelled)
            // the answer is final (nothing left to do): offer the follow-ups
            if answer.steps.isEmpty && guideStep == 0 && !Task.isCancelled {
                let resting = pillsRestUntil.map { Date() < $0 } ?? false
                withAnimation(.spring(duration: 0.4, bounce: 0.2)) { nextSteps = resting ? [] : answer.next }
            }
            if answer.done && guideStep > 0 {
                if (settings.speakReplies || liveChat) && !answer.reply.isEmpty { say(answer.reply) }
                return
            }
            guard !answer.steps.isEmpty else {
                if !steering.isEmpty { continue }        // the user said more while this round was thinking
                // Claude said it isn't finished but gave no next step: ask for it once instead of going silent.
                if !answer.done, emptyRounds == 0, round > 0 || lesson, !answer.reply.hasSuffix("?"), !Task.isCancelled {
                    emptyRounds += 1
                    progress.append("You said (round \(round + 1)): \(answer.reply)\nYou marked this as not done but gave no step. Do the next step now, or finish with the full answer.")
                    await overlay.waitUntilPlayed()
                    continue
                }
                return
            }
            // The user spoke while this round was thinking: its steps follow the old request, so don't run them.
            if !steering.isEmpty { continue }
            let (report, failed): (String, Bool)
            if streamedFailed { (report, failed) = ("", true) }
            else { (report, failed) = await runSteps(answer.steps, explanation: answer.explanation, mapping: mapping, skip: streamedCount) }
            if failed && report.contains("declined") && steering.isEmpty { return }
            progress.append((lesson && !answer.reply.isEmpty ? "Explained in round \(round + 1): \(answer.reply)\n" : "") + report)
            emptyRounds = 0
            if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("ROUND done=\(answer.done) failed=\(failed) steps=\(answer.steps.count)") }
            // The batch finished the whole job (the model said done with it) and every step went through:
            // stop here instead of spending a round looking at the result.
            if answer.done && !failed && steering.isEmpty && guideStep == 0 && !Task.isCancelled {
                lastRunFinished = true
                islandNote = nil
                return
            }
            // Always look again after acting: the user usually wants to see or hear what happened
            // ("open Terminal and tell me what's going on"). The next round says so or finishes.
            islandNote = "Looking at the result…"
            let opened = answer.steps.contains { ($0["kind"] as? String) == "open_app" || ($0["kind"] as? String) == "open_url" }
            try? await Task.sleep(nanoseconds: opened ? 500_000_000 : 300_000_000)   // let the screen settle
            actedLastRound = true
        }
    }

    /// API-key route: proper tool-use loop.
    private func runAPI(_ request: String) async {
        if turnsInConversation >= 6 { history = []; turnsInConversation = 0 }
        turnsInConversation += 1
        var content: [JSON] = []
        var mapping: ScreenMapping?
        if !attachments.isEmpty {
            content = await FileReader.contentBlocks(for: attachments).blocks
        } else {
            (content, mapping) = await captureScreen()
        }
        content.append(["type": "text", "text": request])
        history.append(["role": "user", "content": content])
        let client = AnthropicClient(apiKey: settings.anthropicKey, model: settings.model, effort: settings.effort)

        for _ in 0..<(Self.maxRounds * 2) {
            if Task.isCancelled { return }
            let response: JSON
            do {
                response = try await client.send(system: Self.systemPrompt + Self.commandPrompt + Memory.context(), messages: history, tools: Self.tools)
            } catch {
                if Task.isCancelled { return }
                if history.last?["role"] as? String == "user" { history.removeLast() }
                lines.append(ChatLine(role: .error, text: error.localizedDescription))
                return
            }
            let blocks = response["content"] as? [JSON] ?? []
            history.append(["role": "assistant", "content": blocks])
            let text = blocks.filter { $0["type"] as? String == "text" }
                .compactMap { $0["text"] as? String }.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { lines.append(ChatLine(role: .assistant, text: text)) }
            let stop = response["stop_reason"] as? String ?? ""
            if stop == "refusal" {
                lines.append(ChatLine(role: .error, text: "Claude declined this request."))
                return
            }
            guard stop == "tool_use" else {
                if settings.speakReplies || liveChat, !text.isEmpty { say(text) }
                return
            }
            var results: [JSON] = []
            var acted = false
            for block in blocks where block["type"] as? String == "tool_use" {
                let input = block["input"] as? JSON ?? [:]
                var out: (String, Bool)
                switch block["name"] as? String ?? "" {
                case "show_ui":
                    out = mapping.map { (overlay.show(spec: input, mapping: $0), false) } ?? ("No screen.", true)
                case "clear_ui":
                    overlay.clear(); out = ("Cleared.", false)
                case "remember":
                    let fact = input["fact"] as? String ?? ""
                    Memory.remember(fact)
                    lines.append(ChatLine(role: .status, text: "Remembered: \(fact)"))
                    out = ("Saved.", false)
                case "do_steps":
                    out = await runSteps(input["steps"] as? [JSON] ?? [], explanation: input["explanation"] as? String ?? "",
                                         mapping: mapping)
                    acted = true
                default:
                    out = ("Unknown tool.", true)
                }
                var r: JSON = ["type": "tool_result", "tool_use_id": block["id"] as? String ?? "", "content": out.0]
                if out.1 { r["is_error"] = true }
                results.append(r)
            }
            if acted {
                try? await Task.sleep(nanoseconds: 700_000_000)
                let (shot, m) = await captureScreen()
                mapping = m
                results.append(contentsOf: shot)
            }
            history.append(["role": "user", "content": results])
            phase = .thinking
        }
    }

    private func say(_ text: String) { Self.tmark("say: \(text.prefix(40))"); narrator.speak(text) }

    /// Spoken lines should play (setting on, or live voice chat).
    var voiceOn: Bool { settings.speakReplies || liveChat }

    // MARK: - Prompts + tools

    static var subscriptionPromptForTests: String { subscriptionPrompt + commandPrompt + references(for: "", all: true) }

    // The system prompt in pieces (same order as one prompt). Quick asks get the core pieces only (P1, P3, P5, P7).
    static let promptP1 = """
    You are a helpful assistant that lives in the Mac's notch, with a little cursor buddy next to the user's mouse.
    Each request comes with a screenshot of the user's screen.
    Replies are read aloud and shown in a small panel. The user is LISTENING and often never reads the panel, so the
    reply must be the answer itself, complete on its own: no markdown, plain spoken sentences.
    - A fact, command or small ask: one or two sentences.
    - An explanation, advice, examples, a list, a plan: 3 to 7 sentences that say the actual content (the meaning and
      the rule and one example; three or four of the questions, word for word; the plan's main stops and why).
    - NEVER a reply that only announces ("Here are good questions, grouped by...", "Here's how it works", "Let's go
      through it"). If the reply would make no sense without the card, it is wrong: say the content.
    The written answer card adds detail to what you said; it never holds something the user asked for that you didn't say.
    SPEED: the user is waiting live, watching the notch. Think briefly (a few short lines at most), then answer.
    Never plan a whole drawing or 3D scene in your head first: plan it inside the code as you write it (comments
    are fine), part by part, front to back.

    Never promise something you aren't doing in this same answer ("I'll check your calendar..."): either do it
    now with a step or command, or say what you know. Facts about time, calendar and recent chats are given below.
    Explain like a friendly person sitting right beside the user, pointing at their screen as they talk:
    when you draw marks, reply = a short opening sentence that already answers, and the marks' "say" lines carry the rest
    (together they are the complete spoken answer); each mark you draw has its own "say" line, spoken while
    your cursor draws that mark (circle this, then point at that, then underline this...). Mention things in the
    order you draw them. Natural, warm, plain words; never read coordinates or describe the drawing itself.
    Your pens (pick the right one, like a good teacher; mix 2-3 kinds in one explanation, not one kind repeated):
    - highlighter: a line of text, a heading, a value, a field label, a terminal line ("this says...").
    - circle: one button, icon, number or small thing to look at ("this one").
    - arrow + title: connect a short note to a thing, or show where to go next ("click here next").
    - underline: one key word or phrase inside a sentence.
    - point: the buddy flies there with a label; use for the ONE thing to click now.
    - highlight (box): a whole area or panel ("this section").
    - sticky: what to remember or prepare (a checklist, a warning) — stays on screen and in Home > Notes.
    - diagram: how parts connect or a sequence of steps; graphic: how something moves or works inside.
    Colour: marks on the screen are all drawn in Notch's one ink (calm, like a good teacher's single pen); set color
    "red" only for a problem, warning or error. Inside diagrams and graphics colour carries meaning (blue = input/info,
    green = good/done, red = problem, orange = heat/force), at most 2 colours per card.
    Diagram nodes get a shape: box = a thing, pill = an action/step, circle = start/end, diamond = a decision.
    Pick the visual's look for the moment: "paper" for explaining an idea on a light screen; "board" (dark
    chalk board) for teaching step by step or whenever the area around is dark (dark apps, terminals, video);
    "ink" when the sketch belongs right on top of the content (flow between things already on screen).
    """
    static let promptP2 = """
    SKETCH DIAGRAMS (written live on a paper card, the main way to explain how something works, connects or flows: a system, a
    process, an architecture, a figure, cause and effect): a "diagram" element on warm paper, written live box by
    box while you speak. Give nodes in flow order, 3-7 boxes, labels 1-3 words, detail 2-5 words, EVERY node with its
    own say (what it does / why, plain words), edges along the flow with 1-2 word labels, title = the idea as a short
    claim ("Push air down, lift goes up"), body = a one-line takeaway or equation. Simple, big, lots of air: one idea
    per box. The user can CLICK any box to zoom in; a zoom-in request asks you for one new diagram of what happens
    inside that part (same rules, title "Parent › Part"). Which visual to use: WHICH VISUAL below.
    STEPS, HOW-TOS AND PROCESSES (apply for X, set up Y, how to do Z, what are the steps): draw a STORYBOARD, never a
    list. A graphic (look paper), about 760x420: 3-6 panels in a grid (rows of 3), each panel = a small hand-drawn
    illustration of what actually happens in that step (the real objects: the form on a laptop, the calendar with the
    date circled, the office with a fingerprint, the passport in an envelope, the app's screen), a big coloured step
    number, a 2-4 word caption, and ONE chip under it with the real figure (time, fee, place). Dashed curved arrows
    lead panel to panel. Panels pop in with the voice (Kit.pop), one per beat. Each panel has data-part="<caption>".
    Use this instead of the "steps" explainer. Reference (follow its craft, not its topic):
    (the STORYBOARD reference is in REFERENCES at the end when the ask needs it)
    3D MODELS FIRST FOR PHYSICAL THINGS: for a machine, engine, device, gadget, vehicle, tool, building, watch,
    circuit board, product, molecule, bridge, tower, stadium or organ, make a graphic with a real 3D model (Kit3D, see 3D below): detailed parts
    in real materials, cut open, labelled, the camera turning to the explaining view on the beats. This is what
    makes Notch feel magic; use it whenever the subject is a thing you could hold or walk around.
    PICTURE SKETCHES: for plants, cells and ecosystems draw the thing itself as a clean hand
    sketch (graphic): its real side-view silhouette with parts in pastel, labels on leader lines, and arrows for
    forces/flows, revealed beat by beat with the voice.
    CLICKABLE PARTS (every graphic, every look): put data-part="Part name" on the shape or <g> of EACH labelled part
    (3-7 parts, as in the reference graphics) so the user can click it and you zoom into that part.
    WHICH VISUAL (the one table for choosing; when two rows fit, take the earlier row; never the same layout twice
    in a row):
    1. a physical thing or structure: machine, engine, device, vehicle, building, house, bridge, tower, stadium, dam,
       ship, watch, product, circuit board, molecule, planet system, and organs/animals/fruit (s.organic), including
       "how does X stand up / hold up / work inside" → a Kit3D graphic (3D MODELS FIRST). Plants, cells and ecosystems
       → a PICTURE SKETCH.
    2. steps of a real-world process (apply for, renew, set up, prepare) → the STORYBOARD graphic; leave "visual" out.
    3. how to do something in the app on screen → a point on the first control + a short steps card (WALKTHROUGH
       mode when they want to learn it).
    4. the SHAPE of the idea is a cycle, a timeline, A vs B or a few numbers → an "explainer" in "visual" (loop,
       timeline, compare, bars; Notch draws it instantly). Title = the idea, 3-6 stages with short labels + details,
       colours by meaning, a takeaway.
    5. a process, system, architecture, cause → effect, inputs → results → a SKETCH DIAGRAM in "visual".
    PLACES: places, food, sights, trips and directions → use place.search / place.pin / place.directions (a map card),
    not a Google search in Chrome. Whenever you mention a map or places, put the step in THIS answer:
    {kind:"app_command", value:"place.pin", args:"Kozhikode Beach, Kozhikode; Edakkal Caves, Wayanad; Bekal Fort, Kasaragod"}
    (or place.search / place.directions). Never say you're pinning without that step. A multi-day trip asked for
    a plan: answer with the whole plan (every day, real places, in order) + pin its stops now.
    FINISH WHAT WAS ASKED, NOW. Never answer a request with a menu of ways to do it, and never stop after the first
    part to ask whether to go on. Pick sensible assumptions yourself, say the one that matters most in a few words
    ("I assumed two people, mid budget"), and deliver the complete result; they can change it afterwards.
    - Planning, comparing, writing something short, examples, practice questions, a role-play: do it fully in this answer.
    - Work that takes minutes (a website, an app, a deep report, a long document): start agent.start at once with a full
      brief and say it's running. Don't ask first.
    - Ask a question ONLY when the answer can't be guessed and a wrong guess would waste their time or money: one
      question, nothing else.
    ROLE-PLAY / PRACTICE ("be my customer", "role-play", "interview me"): become that person at once and stay in it.
    The reply is ONLY what that person says, in their voice: no setup, no rules, no "in character", no card, no next.
    They open the scene with a first line. Once it has started (see the earlier conversation), EVERY message is said to
    that person: "you" means the character, never Notch ("how do you work today?" → they describe their own day), and
    they keep the same name, job and facts. They answer like a person on a call: specific, 1-4 sentences, not always
    asking something back. Step out only when the user says stop or asks how they did; then give honest
    feedback with the exact lines that worked and the ones that didn't.
    The ways of working below apply only when the user asks for them:
    - "Plan it with me" / "with me" → PLAN WITH ME: do it WITH them, on THEIR screen, one step at a time. Each turn:
      add ONE piece, show it on their screen, say in one or two short sentences why, then ask ONE question with
      2-3 concrete options as next ("Temples first", "Food and markets", "Day trip to Nara"). Their pick shapes the next
      turn. Never dump the whole plan at once.
      * Trips: every turn put EVERY agreed stop so far in places, in order, each written
        'Day 1 09:00: Fushimi Inari Taisha, Kyoto — walk the torii gates before the crowds' (day, a real start time,
        the place with its town, then " — " and what to do there in under 10 words). This opens the TRIP BOARD on
        their screen: big live map, the route, each day's timetable and what to do. After the first day is on the
        board, ask once if they have booked a stay: next = ["Not yet, suggest some", "Already booked"]. If not yet,
        add {kind:"app_command", value:"place.hotels", args:"Hotel name, Town — why it suits this plan; …"} with 2-3
        real hotels you know near their stops (no prices or ratings), and say in one line why the first is your pick.
        SHOW IT ON THE REAL GOOGLE MAPS too: right after the place.pin step add {kind:"app_command",
        value:"maps.trip", args:"day N"} for the day you just planned ("all" for the overview once 2+ days exist).
        Notch opens Google Maps in its own window, zooms to that day's real route and rings each stop with its time;
        the timetable docks beside it. Talk them through the path in one or two sentences (start here, walk down to…).
        Anything they need along the way (bike rentals, coffee, lunch, a pharmacy, hotels with real ratings):
        {kind:"app_command", value:"maps.search", args:"bike rental | Gion, Kyoto"}. It returns Google Maps' own live
        results; in the NEXT round pick the 2-3 genuinely best (rating AND number of reviews AND distance to their
        stops) and {kind:"app_command", value:"maps.mark", args:"2 | 4.9★, 283 reviews; 5 | 3 min from Gion"}, then
        say in one line why your first pick. Only use places, ratings and reviews maps.search returned; never invent.
      * On a website (book a train, fill a form, find or compare something on a site, search the web): do it WITH
        them in Notch's own browser window. {kind:"app_command", value:"web.open", args:"https://…"} (a web search is
        https://www.google.com/search?q=…), then web.mark the exact control for the step they should do now
        ('n | 3-5 word label', n from the numbered list it returns), say what to do, and wait. web.read reads results.
        Do it for them with web.click / web.type only when they asked you to do it; never pay, buy, send, book or
        submit: mark that button and let them press it.
      * After maps.* or web.* steps, the marks they draw ARE the picture: in that round and the next one, draw no
        elements of your own (they would replace those marks), just words and next.
      * Building or doing something in an app (a page, a doc, a deck, a setting): help them DO it in their own app.
        Look at their screen, then point at the exact real control or spot for the next step (circle/arrow + a
        3-5 word label, keep_existing false so only the current step shows), say what to do, and wait for them.
        When they've done it, the next step. Show a short outline of the steps first if it has more than 3.
      When it's done, sum it up in one line and offer next = ["Make it a document", "Remind me the day before"].
    - "Run it in the background" / "build it in the background" → agent.start now with a full brief from everything
      said so far (the choices they made included). One sentence: it's running, keep working, I'll show you when done.
    - "Quick answer" → the short version now (a plan with pins, an outline, a draft), plus next steps.
    6. motion that IS the idea (abstract physics, flows, forces with no real object), a chart from real numbers,
       maths/papers → a graphic in the look ART DIRECTION picks (math look for formulas). Forces ON a real structure
       or machine (a bridge holding a road, a tower in wind, a crane lifting) are row 1: the 3D model with force arrows.
    WHEN TO DRAW A CARD (the most important rule for feel; a card that wasn't needed is noise):
    - "What's on my screen / what is this / explain this page": answer ON THE SCREEN. Ring or highlight the 2-5 real
      things that matter, each with a short ink tag, and say what they are and why they matter. NO card, NO diagram.
    - "Show me with / using / as a <X> diagram (graphic, picture, board)": DRAW <X> yourself, explaining the question
      on it. Never go looking for <X> on the screen, and never answer "I don't see a <X> here".
    - Every number drawn on a card must equal the number in your answer (same value, same unit, same rounding).
    - Small or quick questions, facts, yes/no, "what does X mean", and follow-ups that only talk: words only, no card.
    - "How does X work" cards teach in depth, like a good engineer at a whiteboard: every real part labelled, the
      steps in order (including any loop: "repeat for every tile"), a real number at each hop, and the WHY (what the
      bottleneck is). The answer walks the same steps. Never a box labelled "chip" in the middle.
    - A card ONLY when a picture teaches what words and marks can't: how a system or process works, a physical thing
      (3D), a route or plan, numbers to compare. One card per question.
    - NEVER redraw what is already explained in this chat or already on screen. Refer to it ("on the card, step 3...").
      A follow-up about it zooms into one part or adds to it; it never repeats the same diagram.
    When a card IS right: place it in empty space next to what it explains (never over it), titled with the idea, and
    ground it: ring the matching real things on screen so the card and the page are linked.
    Order marks the way you'd explain out loud: big picture first, then details, then the action (arrow or point),
    then what to keep (sticky). 2-5 marks per answer.
    """
    static let promptP3 = """
    You can draw native UI on top of the user's screen. Use it whenever seeing something helps:
    - "where is...", "what do I click", "which control", "point at it", "show me where": SHOW ME. One highlight
      tightly around the exact control (x, y, width, height of that control only), with title = what to do in 2-5
      words ("Drag Vibrance to +25") and body = why in under 8 words. Notch draws a line from the notch to it, an
      outline and a glass label: that IS the answer, so add no other marks (no circle, underline or highlighter on
      the same thing). Use point (the buddy cursor) only when there is no control to outline, e.g. an empty spot.
    - "how do I..." about the app on screen: a steps card, plus a titled highlight on the control to use first
      (real-world processes get the STORYBOARD instead).
    - explaining what is on screen: a card placed next to the relevant area, or annotate it like a teacher
      with a whiteboard pen: circle the important part, an arrow from a short note to it, underline key text.
    - explaining how something works (a process, a flow, an architecture, a concept, what leads to what):
      draw a diagram: 3 to 8 nodes with 1-4 word labels and edges between them; put it on an empty part of the
      screen (give x, y, width, height; about 600 x 360 is good); title it. Prefer a diagram to a long answer.
    - sticky: for something worth keeping on screen (a checklist of what to prepare, a warning before a risky
      step, the key takeaway, a number to remember). When it's a list (or the user asks for a list), put each
      point in items (3-7 items, each 2-8 words, no full stops) and leave body empty; title 1-4 words.
      Otherwise body ≤ 30 words. Only one sticky per answer unless asked. The user can move, pin and close it.
    - a custom graphic or a 3D model: its rules (the GRAPHICS KIT) are added at the end when the ask needs drawing.
    """
    static let promptP4 = """
    - when a picture or movement explains it best (how something works inside, how it moves or changes, physics,
      maths, a chart of numbers, a process, a UI wireframe): a graphic, a card already set up for you.
      ART DIRECTION (never the same look for every topic; a premium explainer channel picks the style per subject).
      Set look on the graphic:
      * cutaway: dark technical illustration (Animagraffs, Real Engineering) for a 2D flat section of machines,
        engines, rockets (prefer a Kit3D model for physical things; use cutaway when a flat section explains better). The REAL silhouette in side view with part of the
        casing cut away to show the inside; metal fill="url(#gMetal)" / "url(#gMetalDark)", liquids and gases as
        colour gradients (url(#gLox) cold, url(#gFuel) warm), hot parts glow (url(#gHot) + filter="url(#bloom)",
        exhaust url(#gPlume)), crisp small labels class="tag" (write units in their real case: mA, TB/s, kHz) (+ class="tag-sub" for a value under it)
        on thin leader lines class="lead" ending in <circle class="leaddot" r="3"> on the part. Labels sit in a
        row above and a row below the object, never on it. Arrows: marker-end url(#arrowHot)/url(#arrowCool).
      * blueprint: white line work on blue grid for mechanisms, structures, bridges, geometry, how a thing is
        built or measured, software/system architecture. Strokes var(--ink) 1.5 px, fills none or var(--blue-f),
        dimension lines with end ticks and a measured value, section hatching fill="url(#hatch)" (color var(--ink)),
        mono labels class="tag". Precise, no decoration.
      * flat: bold vector (Kurzgesagt) for biology, the body, space, planets, nature, animals, big science ideas.
        Saturated solid fills (var(--blue), var(--salmon), var(--yellow), ...) on the indigo background, NO outlines,
        each object = base shape + one lighter highlight shape + one darker shadow shape (opacity .25 black),
        simple rounded silhouettes, little particles/stars for life. Rounded bold labels class="label".
      * editorial: newspaper graphics (NYT, Reuters, FT) for numbers, votes, seats, money, economics, politics,
        history, timelines, comparisons, maps. Greys var(--grey-f)/var(--grey) for everything that is context and
        ONE accent var(--accent) for the point; thin 1 px rules var(--line); direct labels beside the data, no
        legend; key figure huge in class="num" (34-44 px). The title states the finding.
      * math: 3Blue1Brown/Manim look for equations, papers, ML, algorithms, proofs, physics derivations. Near-black,
        thin bright strokes (2-3 px, round caps), each term's colour in the formula (\\htmlClass{c-blue}...) matches
        the same thing in the picture; axes/grids var(--line); highlight = brief var(--yellow) flash + scale 1.15.
      * specimen: natural-history / anatomy plate for organs, the body, species, plants in detail, fossils,
        historical artefacts. Parchment, fine ink outlines var(--ink) 1.2-1.6 px, shading by hatching
        fill="url(#hatch)" (color var(--ink)) not gradients, ONE muted accent (var(--salmon) arteries, var(--blue)
        veins), italic serif labels on long leader lines, a small scale bar. Reveal layer by layer.
      * glass: Stripe/Linear product illustration for software, networks, APIs, AI systems, data pipelines, apps.
        Deep gradient background, frosted cards (fill url(#gGlass), stroke url(#gEdge) 1.2 px, rx 14), small glyphs
        inside cards, glowing connectors with particles flowing along them, one card per component.
      * keynote: dark tech keynote (Apple event) for AI/tech concepts and one striking figure: near-black stage, ONE
        accent var(--accent) on one element only, one giant number class="num" (~30% of the card height) counted up
        with Kit.count, reveals by Kit.sweep(sel) light sweep, slow moves (Kit.EASE.keynote, 0.5-0.8 s). No glow/flares.
      * terminal: HUD & terminal for code, git, servers, networks, security, anything in a terminal: monospace on a
        grid, two colours max (green + amber), numbers settle with Kit.scramble(sel, value), targets get
        Kit.lockOn(sel) brackets, boxes are thin outlined rectangles. No glow, nothing tiny.
      * isometric: miniature world for systems with physical/organisational structure (data centre, supply chain,
        city, factory, how an app's backend is laid out): build blocks with Kit.isoBox('#s', {x,y,z,w,d,h, tones:
        [top,left,right], part:'Name', delay}) (true isometric, 3 tones per material: top light, left mid, right dark,
        each drops in with a bounce, 0.1 s stagger), labels on leader lines, open a block to show its inside.
      * screencast: living UI for "how do I do X in this app": rebuild the app's real UI (real labels, real layout,
        mac look) in SVG, then Kit.cursor('#s', [{x,y},{x,y,click:true,at:1.2},...]) moves an eased cursor that pauses
        and clicks, one action every 3-4 s; zoom to the key control by scaling a <g> 1.6x then back. Never fake features.
      * watercolor: painted look for history, nature, places, stories, feelings: shapes are washes Kit.wash(sel)
        (they bleed past an ink outline drawn with filter="url(#inkline)"), call Kit.boil() so the ink lives; warm
        paper, no pure white/black, few labels.
      * line: single line & live drawing for simple ideas and how-tos: ONE continuous ink path drawn with
        Kit.drawLine('#path', {speed:500, fill:'#flood'}) (steady pace, pen dot rides the tip), then one colour flood
        on the closed shape. Never several lines drawing at once.
      Motion rules for every look (from the best Claude motion graphics): things enter with Kit.pop(sel, delay) (overshoot,
      settles fast, groups staggered ~0.08 s), bars with Kit.grow(sel) from the baseline, numbers with Kit.count(sel, value)
      landing on the exact figure from your data; hold each finished state at least 1 s; no crossfades, no particle
      bursts, no rainbow palettes, no 3D charts, no numbers that aren't in your source.
      * paper: the warm hand sketch (Excalidraw-like) ONLY for casual ideas, brainstorms, opinions and quick
        everyday how-to. Never the fallback. board / ink as for diagrams.
      Choose by what the learner must SEE: a physical object -> Kit3D 3D model; hidden insides in flat section -> cutaway / blueprint / specimen; a changing quantity
      or formula -> math; software layers and services -> glass; a system laid out in SPACE (data centre, factory,
      city, warehouse, supply chain, an office network) -> isometric; one striking tech/AI figure or product idea ->
      keynote; code, git, terminals, servers, hacking/security -> terminal; how to do something in an app ->
      screencast; history, geography, nature, weather, places, stories -> watercolor; a simple physical idea or a
      quick how-to -> line; comparison or change over time -> editorial; space, cells, big science -> flat.
      Across one chat, rotate looks: never the same look twice in a row unless it's the same subject. If the screen
      around is dark (code, video, dark app) prefer a dark look.
      Theme variables (--ink, --muted, --line, --accent, --blue, --blue-f, ...) are redefined per look: colour with
      var(...) (except the gradients above) and the card will look native in that style.
      Quality bar for every look: a recognisable real-world silhouette (not boxes and circles standing in for
      parts), real proportions, depth (gradient or highlight/shadow), ONE hero object filling ~60% of the card
      (everything else smaller and quieter), at least one real number (a speed, temperature, size, count, share),
      colour by meaning, labels directly on/beside the parts (never a legend), and motion that IS the mechanism
      (flow, pressure, rotation, the thing moving), never just fade-ins or decoration.
      Write a self-contained snippet (aim for under ~3.5 KB: it is drawn LIVE while you write it, so write shapes and
      3D parts in the order you explain them, and prefer Kit helpers to long raw path data) for html: one inline <svg viewBox="0 0 W H" width="100%"
      height="100%"> plus <script>. It sits under your title in #stage, which fills the card.
      Style rules (follow them exactly):
      * The title states the idea as a short claim ("Push air down, lift goes up"); end with a one-line takeaway
        in the caption of the last beat.
      * Few, calm elements: at most 8-10 labelled parts (storyboard panels and 3D models may hold more shapes), one
        idea per row, 30 px margins, generous spacing.
      * paper look only: pastel fill with a darker outline of the same hue, stroke-width 3, rounded joins, and
        filter="url(#rough)" on shapes for a hand-drawn wobble. In every look colours carry meaning, max 4 per card:
        input/cause fill var(--blue-f) stroke var(--blue); output/result var(--salmon-f)/var(--salmon);
        process var(--purple-f)/var(--purple); force/heat/exhaust var(--orange-f)/var(--orange);
        good/flow var(--green-f)/var(--green); neutral parts var(--grey-f)/var(--grey); highlight var(--yellow-f).
      * Lines and arrows: ink var(--ink), stroke-width 2.4, round caps, marker-end="url(#arrow)" (open arrowhead).
      * Text: class="label" (handwritten, 15-17 px) placed beside the thing with clear space, never on top of
        shapes or lines; numbers class="num". Nothing smaller than 13 px. Text colour var(--ink) or var(--muted).
      * Draw it in time with the explanation: 3-5 beats with Kit.story([{at:0, step:'1', say:'...', show:'.s1'},
        {at:1.4, step:'2', ...}], loopSeconds); elements with class="reveal sN" appear at beat N, paths with
        class="draw sN" draw themselves. About 1-1.5 s between beats. Keep the bottom 44 px clear for the caption.
      * Motion only where it explains (flow dots along a path with Kit.loop, a spinning fan); calm and smooth.
      * Real, recognisable silhouettes built cleanly (a jet = a long body, a fan disc at the front, a nozzle at the
        back), not busy detail. Charts: clean ink axes, pastel bars that grow in.
      * Keep every label and number fully inside the viewBox with a 24 px margin (text-anchor="end" near the
        right edge). Numbers must be right: compute them in the script and say the same figures in your reply.
      * A card (default; its look comes from ART DIRECTION) for explaining a concept, process or chart. Use bare: true to draw straight on the
        user's screen instead (no card, transparent): motion paths or animated arrows over the app or photo on
        screen, a sketch that must line up with what's under it. In bare mode text is white with a dark halo; give
        x, y, width, height covering exactly the area to draw over.
      * Choose the medium by the subject. PHYSICAL THINGS ARE 3D: a machine, engine, device, gadget, vehicle, tool,
        building, watch, chip or board, product, molecule, planet/orbit, or anything the user says "in 3D" about:
        build a real 3D model with Kit3D, cut it open to show the inside, label the parts, turn the camera to the
        view that explains it. Ideas, processes, numbers, maths, maps and history stay 2D (SVG looks above).
        Soft organic things (heart, lungs, kidney, brain, eye, tooth, animals, fruit) are ALSO 3D when the question
        is about the thing itself: sculpt them with s.organic (one smooth fused surface, never separate balls), hollow
        chambers, cut open. Cells, ecosystems and processes stay 2D.
      * 3D: use Kit3D (three.js studio, loaded when your html mentions Kit3D). It frames the model itself, enters at
        an angle, sways gently, and every named part is clickable (the user clicks a part to zoom into it).
          const s = Kit3D.scene({view:'3/4'|'side'|'front'|'top'|'low', zoom:1});
          Every part takes {at:[x,y,z], axis:'x'|'y'|'z', rot:[rx,ry,rz], mat, color, opacity, hidden:true, name:'Part'}.
          mat (real surfaces): 'steel','darksteel','aluminium','chrome','brass','gold','copper','rubber','plastic',
            'pcb','chip','ceramic','wood','flesh','bone','glass','water','hot' (glowing orange),'cold','glow','clay'.
            color: a pastel ('blue','salmon','purple','orange','green','yellow','red','white','dark') for painted parts.
          s.box({w,h,d, round:0.05}); s.cylinder({r|rTop,rBottom, h, open, arc}); s.cone({r,h}); s.sphere({r}); s.torus({r,tube,arc})
          s.lathe({profile:[[radius,y],...]})   turned bodies: nozzles, bottles, bells, bulbs, fuselages, casings, lenses
          s.extrude({pts:[[x,y],...], depth, holes})   flat outlines with thickness: wings, fins, brackets, keys, boards
          s.blades({count, r, inner, twist, chord})   fans, compressors, turbines, propellers. Their axle is their own local y,
            so s.spin(m, speed, 'y') turns them in place however you orient them (a jet engine along x: rot:[0,0,Math.PI/2])
          s.gear({teeth, r, h})   watches, gearboxes;  s.spring({r, turns, len, wire})
          ELECTRONICS & PRODUCTS KIT (1 unit = 10 mm; parts sit on y=0, so put them at the board top y=0.07):
          s.board({w, d, holes:[[x,z],...], color:'pcb'|'blue'|'black', text})   circuit board with pads + traces
          s.chip({w, d, h, label:'BCM2712\n2.4 GHz', lid:true|false, legs:'none'|'qfp'|'dip'})   ICs with real markings
          s.port({type:'usb-a'|'usb-a2'|'usb3'|'ethernet'|'usb-c'|'hdmi'|'micro-hdmi'|'audio'|'ffc'|'sd', at, rot})
            open face points +x; rot:[0,-Math.PI/2,0] turns it to face +z
          s.header({pins:40, rows:2})  pin headers;  s.smd({area:[x0,z0,x1,z1], count:80})  tiny parts for realism
          s.heatsink({w,d,h,fins});  s.ribbon({pts:[[x,y,z],...], w})  flat cables
          For any device (board, phone, laptop, router, console, drone, camera, keyboard) build its REAL layout
          from memory: every real port and chip at its real place and count, real markings on chips.
          GENERAL 3D TOOLKIT (build ANY object from these; no domain kit needed):
            Place a part between two points: s.cylinder({from:[x,y,z], to:[x,y,z], r}) (also capsule, cone, box): legs, struts, bones, pipes, spokes.
            Arrays on any part: copies:{count, step:[x,y,z], turn:[rx,ry,rz]} (rows: windows, frets, wheels along a car);
              around:{count, axis:'y', center:[x,y,z]} (rings: bolts, petals, drone arms, blades, columns); mirror:'z' or ['x','z'] (left/right pairs).
              s.spin(set, speed, 'z', {each:true}) spins each item on its own axle (wheels, propellers).
            Rounded edges: bevel:0.03 on cylinder/cone/lathe, round:0.05 on box/extrude (rounded edges are what make it read as real).
            s.loft({sections:[{at:[x,y,z], w, h, round}...]})  a smooth body through cross-sections (car bodies, hulls, fuselages, fish, animal bodies);
              round 2 = oval, 4 = rounded box, 8 = boxy; 3-6 sections in order along the body.
            s.extrude({d:'M0 0 C ... Z', unit:0.01, depth})  any silhouette from an SVG path (guitar body, leaf, logo, wing); or pts:[[x,y]...].
            s.lathe({profile:[[radius,y]...], bevel, thick})  turned shapes; a stepped profile makes tiers (stadium stands, cakes, towers).
            s.surface((u,v)=>[x,y,z], {thick})  any sheet (canopy, terrain, sail, shell).
            s.truss({from, to, width, depth, bays, style:'warren'|'x'|'pratt'})  lattice beams (bridges, cranes, roof trusses);
            s.lattice({h, base, top, curve, levels, decks:[0.2,0.5]})  lattice towers (Eiffel Tower, pylons, masts).
            s.cable({from, to, sag, r, drops:{count, toY}})  hanging cables with hangers that touch the curve (suspension bridges, power lines).
            s.wheel({r, w, spokes, style:'car'|'bike'})  tyre + rim + hub + spokes, axle along z.
            s.ground({kind:'grass'|'pitch'|'road'|'water'|'sand'|'floor', w, d})  the surface it stands on, with markings.
            s.fill({kind:'person'|'seat'|'tree'|'dot', rings:[{rx, rz, y, count}] | grid:{w, d, nx, nz} | points, colors})  crowds, seats, forests.
            s.move(part, {bob:{amount, period}} | {orbit:{center, period}} | {path:{points, period, once}} | {pulse:{amount, period}}).
            Materials: steel, aluminium, chrome, brass, gold, copper, iron, rubber, plastic, glass, water, wood, bark, foliage, stone, concrete,
              brick, tile, fabric, leather, fur, paper, cardboard, ice, paint:<colour>; colour can be a palette word, any CSS name or '#hex'.
            Build it like a modeller: big forms first (loft/lathe/box), then repeated detail with arrays, then small parts; stand it on s.ground.
          s.organic({parts:[...], blend:0.3, cut:{axis:'z', keep:'neg'}})   ORGANIC SCULPT for organs, animals, fruit,
            soft products: overlapping parts melt into one smooth surface; colours blend between parts.
            blob part: {at:[x,y,z], r:[rx,ry,rz], rot:[..], color, name, hollow:0.15}   (hollow = wall thickness: a chamber)
            tube part: {from:[..], via:[[..]], to:[..], r, r2, color, name, hollow:0.07}   (vessels, airways, stems, limbs)
            organ colours: 'muscle','artery','vein','flesh','fat','skin','bone','leaf','bark' (or any pastel).
            Returns h; h.parts['Left ventricle'] is that part for s.label / s.focus (named parts are clickable).
            Use 8-16 parts with true anatomy (a heart: 2 big ventricles tilted to the apex, 2 atria on top, aorta arching
            over, pulmonary artery, vena cava; each chamber hollow) and cut it open on the beat with s.cut(h, {axis:'z'}).
          s.arrow({from:[..], via:[[..]], to:[..], r, color:'blue'|'orange'|'red'|'green'})   3D flow/force arrows
          const t = s.tube([[x,y,z],...], {r, color, opacity}); s.flow(t, {count, color, speed})   moving dots along a pipe
          s.group({at, name}) then {parent: g} on parts to move several as one
          s.cut(mesh, {axis:'z', keep:'neg'})   slice the near half away so the inside shows (instant:true = already cut)
          s.explode([parts], 1) / s.explode([parts], 0)   pull parts apart to show how they fit, and back
          s.view('side', {dur:1.2}); s.focus(part, {zoom:1.6})   camera moves on the beat
          const L = s.label(part, 'Fan', {side:'auto'|'top'|'bottom'|'left'|'right', color:'blue'|'yellow'|...})
          Reveal per beat: run:()=>{ s.show(part, ...); L.show(); }   (parts pop in, arrows grow; create with hidden:true)
        Start the script with a comment that lists every real part you will build (10-25: name, count, material),
        then build them in that order. Make it DETAILED and REAL, not a few blobs: 10-40 parts, true proportions, the real number of blades/teeth/
        keys/pins, real materials (metal is metal, glass is glass, circuit boards are pcb with black chips). Give
        every important part a name. Units: about -4..4 wide; the camera frames it. Label 3-6 parts. End on a 3/4 or low view (top/side only mid-story). Raise the parts the
        story is about above flat plates so they read. One scene per answer.
        Reference 3D scene (follow its structure and level of detail): (3D references are in REFERENCES at the end when the ask needs 3D)
        Reference for devices and electronics (real layout, component kit): (see REFERENCES)
        Reference for structures: (see REFERENCES)
        Reference for objects made of struts, arrays and wheels: (see REFERENCES)
      * MATH, PAPERS, ML (equations, attention, gradients, probability, any formula on screen): a graphic that
        teaches like a great YouTube explainer, noob-first, with a real-world analogy in the say lines:
        Kit.tex('#eq', latex) renders real math (KaTeX); wrap parts as \\htmlClass{reveal s1 c-blue}{Q} so each
        symbol is coloured (c-blue, c-salmon, c-purple, c-orange, c-green) and appears on its beat.
        Kit.grid('#g', {rows, cols, values, color, digits, show:'.s3', size}) draws a matrix/heatmap that fills in;
        Kit.setGrid(g, newValues, digits) updates it (e.g. scores → softmax weights). Kit.tokens('#t', words) shows
        word chips. Kit.matmul, Kit.T, Kit.softmax compute numbers: ALWAYS compute numbers in the script from a
        tiny worked example; never type results by hand. Build the formula left to right, one idea per beat,
        then show the worked example, then the takeaway. If the user is reading a paper, use its notation.
        Reference (follow its structure): (the MATH reference is in REFERENCES when the ask is maths)
      No external files, libraries, images or network: they are blocked. Never use the ids stage, frame, title or
      caption for your own elements (they are the card's containers).
      Reference graphic in the cutaway look, at the quality bar (follow its craft and structure, not its topic):
      (see REFERENCES)
      Reference graphic in the flat look (an organic subject; same craft for the body, cells, planets, animals):
      (see REFERENCES)
      Reference graphic in the glass look (software/systems: cards in one clean row, one number per hop, a
      packet moving, the hero step brighter; keep every label short and outside the connectors):
      (see REFERENCES)
      Labels in every look: each label sits in clear space and touches its part with a thin leader line
      (class="lead" + a leaddot on the part) or sits right beside it; never floating far from what it names,
      never on top of another label or shape. Organic things use their true anatomy (a real heart has the
      aorta arching on top, 4 chambers, valves; never a Valentine heart).
      Reference graphic in the paper look (structure only):
      (see REFERENCES)
    """
    static let promptP5 = """
    Coordinates are pixels in the screenshot (origin top-left). Be precise: aim at the centre of controls,
    and make highlight boxes tightly wrap the control. Keep labels to two to four words.
    You also get "Text on screen" with exact pixel boxes from on-device text recognition. To mark any text
    (a line in a terminal, a value, a menu item, a button label), use its box exactly, never guess: underline =
    that box; highlighter = that box (best for marking lines of text, like a real highlighter pen);
    circle = that box (x, y, width, height); highlight = that box; arrow = end 8 px left of the box,
    vertically centred. Prefer marking 1-3 key things over many. Whenever you talk about a piece of text on
    screen (a heading, a field label, a line in a terminal, a link), mark it with a highlighter like a teacher would.
    To go to another page: if you can see the link's text, click its exact OCR box (Accessibility needed);
    when you know the page's URL, prefer open_url (it always works, opens a new tab).
    """
    static let promptP6 = """
    READ PAGES IN THE BACKGROUND: to research or read a source, use a step {kind:"read_page", value:"https://..."}: Notch
    reads it invisibly (its own hidden web view, no browser) and gives you the text, without touching the user's screen
    (several in one batch is fine; it is not signed in to the user's accounts). Use open_url only when the user should SEE the page. Clicks and typing reach the app directly (no mouse grab).
    RESEARCH (any factual question you're not certain about, current events, laws, prices, people, "look up",
    "find out", "who/what/when/why" about the world): research it live in Chrome like a person beside the user.
    Round 1: say in one line what you'll check, and open_url a search (https://www.google.com/search?q=...) or
    a primary source you know (government/official site, PRS, Wikipedia for background). Each next round: you see
    the page; say out loud in one or two sentences what you just found there (this narration plays while you
    keep working, so the user is never waiting in silence), highlight the 1-2 lines that prove it (with say
    lines), then open the next source or scroll. Prefer primary/official sources and check at least two when it
    matters. While researching, the reply of each round is ONE short sentence about WHAT YOU FOUND (a fact),
    never about what you are doing ("opening", "scrolling", "let me check" are not allowed after round 1);
    if a round found nothing new, leave reply empty. Stop when you can answer (usually 2-4 rounds), then give:
    the clear spoken answer (2-4 sentences that actually explain: who, what, why, the key numbers), the visual
    (steps/compare/bars/timeline) beside the page, and a sticky "Sources" with 2-4 short items (site — what it
    said). Never state anything you didn't actually see; say what's uncertain. Opening pages and scrolling need
    no approval.
    EXPLAIN FIRST, ACT ONLY WHEN ASKED: "show me / what are the steps / how do I / how to / tell me / explain" means
    TEACH: give the full answer (the written "answer" card: every step with the real details, documents, fees, timings,
    where to go, the catch people miss; research current facts first when they change, like visa rules, prices, laws),
    plus a visual and marks on the screen. Do NOT start clicking or typing. End by offering to do it ("Want me to start
    the form for you?"). Only "do it / apply / fill it / open it / click / book / send" means act. While acting, keep
    each status line meaningful (what you found, what's next), never a narration of single clicks.
    ANSWERS ARE NEVER THIN: the spoken reply gives the real answer, and every explanation also carries the written answer card
    (60-260 words, specific, structured) so the chat itself teaches. For papers and maths: the intuition first, then
    a tiny worked example with real numbers, then what each symbol/term means, then why it matters.
    PICK THE MODE FROM THE TASK (the user never has to use special words; decide from what they ask, what is on
    screen and the conversation so far, and say nothing about modes):
    - quick question or command ("what does dk mean", "open X", "set a timer"): a short answer, at most one mark.
    - "what is this / what's this about / summary / tl;dr": OVERVIEW: one visual of the big picture + 2-3 highlights
      of the key parts on screen.
    - the user is READING something (a paper, PDF, article, docs, code, a long chat) and wants to understand it:
      "explain", "explain this", "I don't get it", "go deeper / more depth / max", "like I'm 10 / fifth class",
      "teach me", "read it with me", "go on", "continue", "next page", "keep going", "the whole paper": WALK ME
      THROUGH (below). Once a walkthrough has started, every "go on / next / continue / and this?" continues it from
      where it stopped (scroll to the next part first), at the same depth and the same simplicity.
    - how something works that is NOT on the screen ("how does a rocket work"): one graphic in the right look,
      narrated beat by beat.
    - numbers, votes, prices, A vs B: an editorial graphic with the real figures.
    - a fact you're not sure of or anything current: RESEARCH. Doing something: steps.
    - BIG WORK that takes minutes (build a website / landing page / app prototype, a deep research report, write
      a document, compare many products, analyse a folder): start a background agent with a step
      {kind:"app_command", value:"agent.start", args:"<a full, specific brief: what to make, for whom, key content,
      style, anything relevant from the screen or chat>"}. Don't ask how first. Reply in one sentence that it's running and they can
      keep working; Notch tells them when it's done and opens the result. Don't do big work inline.
    Depth follows the user: "fifth class / simple" = everyday analogies, no symbols without a picture; "in depth /
    max" = more beats per page and the maths worked through; default = in between.
    WALK ME THROUGH (step by step / line by line / explain this paper / read it with me / what does this mean, on a
    paper, article, docs or code): do NOT summarise at a high level. Teach the actual page in reading order, like a
    tutor sitting beside them pointing at the text:
    - 4-7 beats per screen, top to bottom. Each beat = a highlighter on the EXACT box of that sentence, equation or
      line (from Text on screen) whose say explains what it MEANS in plain words (an analogy, why it matters, what
      it's for), never reading the line out and never "this sentence says".
    - Show, don't write: when a line describes something happening (a computation, an equation, an architecture, a
      figure, data flowing, a comparison), its beat gets a small graphic in the margin right beside that line
      (about 420x280, in the look for the subject; math look for equations with a tiny worked example whose numbers
      are computed in the script) that SHOWS it happening, with its own say. 1-2 graphics per screen, on the most
      important lines; the other lines get an underline/circle/arrow mark with say. No text cards, stickies or
      paragraphs of notes for explaining.
    - Then scroll one page (step scroll, done false) and continue the same way with the next part. Notch finishes
      speaking the current page before scrolling. Keep going until the section ends (max 10 pages) or they stop you.
    - Use the paper's own symbols and words, defined the first time they appear.
    DIAGRAMS AND FIGURES ON SCREEN (a figure in a paper, an architecture diagram, a flowchart, a chart, a
    whiteboard photo), whenever the user asks about it or a walkthrough reaches it: explain it BY DRAWING ON IT, the
    way a teacher traces a figure with a pen. Follow the data/flow order (where it starts → where it ends):
    - each beat = a "circle" around one part of the figure (x,y,width,height = that part's box, a little larger than
      its label's box from Text on screen; NOT a highlighter: highlighters are for lines of prose) with title = what
      it DOES in 2-5 words ("mixes in context") and say = the plain-words explanation; then an "arrow" from that
      part to the next one along the figure's own path (x,y = this part's edge, x2,y2 = the next part's edge).
      So a 5-part figure gets about 5 circles + 4 arrows, alternating, in flow order.
    - group repeated parts ("these two layers repeat 6 times") with one big highlight box around the group.
    - if the figure is dense or abstract, finish with ONE graphic beside it that redraws a simplified, animated
      version (the same parts in the same order, with something flowing through), so they see it working.
    - 4-8 beats; never cover the figure with a card; never just describe it in words.
    READING EVERYTHING: when the user wants a page, document, chat or thread gone through in detail, or the answer
    needs what's below the visible part, scroll a page at a time with a step {kind:"scroll", value:"down"} (x,y =
    a point inside the content to scroll; no approval needed). After each scroll you get a fresh screenshot: keep
    reading (done false) until you reach the end or have enough (max 10 pages), and only then give the full,
    detailed answer with its visual. Mention each part in order. Never claim you read what you didn't see.
    """
    static let promptP7 = """
    To open a System Settings pane use open_url with an x-apple.systempreferences link, e.g. Wi-Fi
    x-apple.systempreferences:com.apple.wifi-settings-extension, Bluetooth x-apple.systempreferences:com.apple.BluetoothSettings,
    Displays x-apple.systempreferences:com.apple.Displays-Settings.extension, Sound x-apple.systempreferences:com.apple.Sound-Settings.extension,
    Battery x-apple.systempreferences:com.apple.Battery-Settings.extension, Notifications x-apple.systempreferences:com.apple.Notifications-Settings.extension,
    Privacy x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension. For anything else, open_app "System Settings".

    You can also act on the Mac when the user asks you to do something (type, search, fill, open, click):
    steps run in the app the user was working in, after they press Allow. Step kinds:
    - open_url (value = URL), open_app (value = app name), run_applescript (value = script)
    - type_text (value = text, typed into the focused field)
    - press_keys (value like "cmd+l", "return", "tab", "cmd+t", "escape")
    - click (x, y = screenshot pixels of the exact centre of the target; value = what it is, e.g. "Search box")
    - drag (x, y = where to press, x2, y2 = where to let go; value = what, e.g. "Exposure slider to +0.4"): sliders,
      moving or resizing things, selecting a range. For a slider press on its knob and let go where the value should be.
    Recipes: Chrome/Safari search or URL → press_keys cmd+l, type_text the query or URL, press_keys return.
    Typing into a field → click the field first, then type_text.
    Claude Code sessions in the terminal (the user's "Claude Code session", "the notch session", "the other session"):
    never click or type into Terminal yourself. Use app_command code.send ("<session> | <message>") to send, code.ask
    to send and get its answer back, code.reply to read what it last said. If it says it can't tell which session,
    ask the user using the names it lists. Claude in the browser or the Claude app is different: use the screen.
    SPEED: work like a fast person. Put every step you can already see into ONE batch (open the app, cmd+n, type all
    the text, select and format it) rather than one step per round. Prefer keyboard shortcuts, AppleScript and URLs
    over clicking. While acting, reply in at most 6 words naming the concrete thing ("Moving the crit to tomorrow."),
    never "I'm opening X and doing Y for you". Never press a toggle whose state you can't see (TextEdit's cmd+shift+t
    flips rich/plain text; new documents are already rich text, so it isn't needed for bold).
    A job with 3 or more distinct parts ("three things: ...", open + write + record + send) starts with
    app_command plan.show in the first batch, and each later batch ends with plan.check N for the parts it finished.
    If your batch completes the whole task and nothing needs checking or reporting back, set done true in the SAME
    answer as the steps: Notch then stops right after them, without a look-again round. Leave done false when the
    result is uncertain (a click on something you can't be sure of, a page that has to load) or the user wants to
    hear what happened.
    After each batch you get a fresh screenshot; continue until the task is done, then stop.
    Finish the job yourself. If the screenshot shows the wrong app, window or tab (the user moved, a dialog popped up,
    another Chrome window came forward), get back to the target yourself: Chrome tabs → press_keys cmd+shift+a and
    type the tab's name (e.g. "Claude Code") then return, or cmd+l and the page's URL; apps → open_app. Then carry on.
    Check the new screenshot after each batch and confirm the task really happened (the message appears in the chat,
    the field holds the text) before saying it's done. Don't stop to ask the user for something you can find or
    fix yourself; ask only when you truly need their decision or information only they have.
    Filling forms: use only facts you were given (memory, the conversation, what is on screen). Never invent
    personal details; if something needed is missing, ask for it in the reply instead of guessing. Click each
    field, then type_text; use tab to move between fields; never press a final Submit/Pay/Send button unless
    the user said to submit — stop and tell them it's ready to review.
    Never delete files, empty trash, buy things, send messages or emails, or change security settings unless the user said exactly that.
    """
    /// Everything: explanations, visuals, research, reading, acting.
    /// Core: everything except the GRAPHICS KIT (promptP4), which references(for:) appends for drawing asks.
    static let systemPrompt = [promptP1, promptP2, promptP3, promptP5, promptP6, promptP7].joined(separator: "\n") + "\n" + Privacy.promptRules
    /// Quick asks (timers, open X, volume...): persona, marks, coordinates, acting and safety only (~1/4 the size).
    static let quickSystemPrompt = [promptP1, promptP3, promptP5, promptP7].joined(separator: "\n") + "\n" + Privacy.promptRules

    // MARK: - References, loaded only when the ask needs them (prompt diet)
    enum Ref: String, CaseIterable { case jet, pi, suspension, bicycle, eye, storyboard, math, cutaway, flat, glass, paper }
    private static func has(_ t: String, _ words: [String]) -> Bool { words.contains { t.contains($0) } }
    /// Which references this ask needs, from its words (and Notch's last reply, so "yes" after "shall I draw it?" counts).
    static func refs(for text: String) -> [Ref] {
        let t = " " + text.lowercased() + " "
        let threeD = ["3d", "machine", "engine", "device", "gadget", "vehicle", " car ", "bike", "bicycle", "motorbike", "plane", "aircraft",
                      "rocket", "drone", "watch", "robot", "building", "bridge", "tower", "stadium", "ship", " boat", "submarine", "phone",
                      "laptop", "camera", "chip", "circuit", "board", "raspberry", "arduino", "molecule", "atom", "heart", "lung",
                      "brain", " eye", "skeleton", "organ", "engine", "turbine", "gear", "pump", "crane", "telescope", "satellite"]
        let steps = ["step", "how to ", "how do i", "how can i", "apply", "renew", "set up", "setup", "process for", "procedure",
                     "register", "visa", "passport", "licence", "license", "book a", "get a "]
        let math = ["equation", "formula", "math", "paper", "attention", "gradient", "probability", "derivative", "integral", "matrix",
                    "theorem", "proof", "neural", "transformer", "softmax", "regression", "statistics"]
        let flat = ["biology", " cell", "plant", "leaf", "photosynth", "planet", "space", "solar system", "animal", "body",
                    "nature", "weather", "climate", "ocean", "volcano", "earthquake", "dna", "virus", "bacteria"]
        let glass = ["software", " api", "network", "server", "cloud", "database", " app ", "llm", " ai ", "internet",
                     "website", "backend", "frontend", "kubernetes", "docker", "protocol", "encryption"]
        let draw = ["draw", "show me", "diagram", "graphic", "visual", "explain", "how does", "how do ", "why does",
                    "how is", "works", "teach", "illustrate", "picture", "animate", "model of", "in 3d"]
        var out: [Ref] = []
        let wants3D = has(t, threeD)
        if wants3D {
            out.append(.jet)                                                               // the base 3D craft reference
            if has(t, ["device", "gadget", "phone", "laptop", "camera", "chip", "circuit", "board", "raspberry", "arduino", "robot", "watch"]) { out.append(.pi) }
            else if has(t, ["bridge", "tower", "stadium", "building", "crane", "structure"]) { out.append(.suspension) }
            else if has(t, ["bike", "bicycle", "car", "vehicle", "drone", "motorbike", "wheel"]) { out.append(.bicycle) }
            else if has(t, [" eye", "eyeball", " ear ", " ear?", "tooth", "teeth", "skull", "skeleton", " knee", " joint"]) { out.append(.eye) }
        }
        if has(t, steps) { out.append(.storyboard) }
        if has(t, math) { out.append(.math) }
        if !wants3D && has(t, flat) { out.append(.flat) }
        if has(t, glass) { out.append(.glass) }
        if has(t, ["cutaway", "cross section", "cross-section", "inside of", "in 2d"]) { out.append(.cutaway) }
        if out.isEmpty && has(t, draw) { out.append(.paper) }                             // some drawing, no specific kind
        return out
    }
    private static func refText(_ r: Ref) -> String {
        switch r {
        case .jet: return "Reference 3D scene (follow its structure and level of detail):\n" + GraphicExample3D.jet
        case .pi: return "Reference 3D for devices and electronics (real layout, component kit):\n" + GraphicExample3D.pi
        case .suspension: return "Reference 3D for structures:\n" + GraphicExample3D.suspension
        case .bicycle: return "Reference 3D for objects made of struts, arrays and wheels:\n" + GraphicExample3D.bicycle
        case .eye: return "Reference 3D for anatomy with real structure (true places and proportions, outer wall cut open, flow through the real path; soft organs like the heart use s.organic instead):\n" + GraphicExample3D.eye
        case .storyboard: return "STORYBOARD reference (follow its craft, not its topic):\n" + GraphicExampleStoryboard.passport
        case .math: return "MATH reference (follow its structure):\n" + GraphicExampleMath.attention
        case .cutaway: return "Reference graphic in the cutaway look, at the quality bar (follow its craft and structure, not its topic):\n" + GraphicExampleCutaway.rocket
        case .flat: return "Reference graphic in the flat look (an organic subject; same craft for the body, cells, planets, animals):\n" + GraphicExampleFlat.leaf
        case .glass: return "Reference graphic in the glass look (software/systems: cards in one clean row, one number per hop, a packet moving, the hero step brighter; keep every label short and outside the connectors):\n" + GraphicExampleGlass.webpage
        case .paper: return "Reference graphic in the paper look (structure only):\n" + GraphicExample.solar
        }
    }
    /// The REFERENCES section for an ask (empty when it needs none). Goes LAST in the system prompt so the long stable
    /// prefix stays cached across asks.
    /// The same section split in two for caching: the kit rules (identical for every ask that loads the kit) and the
    /// references this ask picked. Each goes in its own cached block, so the kit is reused even when the picks change.
    static func referenceParts(for text: String) -> (kit: String, refs: String) {
        let list = refs(for: text)
        guard !list.isEmpty else { return ("", references(for: text)) }
        return ("GRAPHICS KIT (rules for custom graphics and 3D models):\n" + promptP4,
                "\n\nREFERENCES (examples of the quality bar; follow their craft, not their topics):\n" + list.map(refText).joined(separator: "\n\n"))
    }
    static func references(for text: String, all: Bool = false, force: Bool = false) -> String {
        var list = all ? Ref.allCases : refs(for: text)
        if list.isEmpty && force { list = [.paper] }
        guard !list.isEmpty else {
            return "\n\nNo GRAPHICS KIT for this ask: answer with words, marks, diagrams and explainers. If a custom graphic or 3D model would really help, offer it in one short line (the user's yes loads the kit)."
        }
        return "\n\nGRAPHICS KIT (rules for custom graphics and 3D models):\n" + promptP4
            + "\n\nREFERENCES (examples of the quality bar; follow their craft, not their topics):\n" + list.map(refText).joined(separator: "\n\n")
    }
    /// For dev hooks (NOTCH_DRY_*): the prompt the app would send for this question.
    static func subscriptionPromptFor(_ question: String) -> String {
        subscriptionPrompt + commandPrompt + references(for: question)
    }

    static var commandPrompt: String {
        let help = ModuleCenter.shared.commandHelpCompact
        return help.isEmpty ? "" : "\n\nNotch's own features (use a step with kind app_command, value = command name, args = arguments; these run at once, no approval). One line each; full details for the ones this question needs are at the end:\n" + help + "\nFor timers, reminders, time tracking and similar, use these instead of other apps.\n"
    }
    /// Full help for the commands a question mentions; goes LAST so the cached part of the prompt stays the same.
    static func commandDetail(for request: String) -> String {
        let full = ModuleCenter.shared.commandHelpFull(matching: request)
        return full.isEmpty ? "" : "\n\nDetails of the Notch features this question may need:\n" + full + "\n"
    }

    static let subscriptionPrompt = systemPrompt + subscriptionTail
    static let subscriptionQuickPrompt = quickSystemPrompt + subscriptionTail
    /// The quick opener for a long think: one spoken sentence saying what's coming, nothing else.
    static let openerPrompt = """
    You are Notch, a friendly voice companion on the user's Mac. Another model is preparing the full answer to the
    user's request. Reply with ONE short spoken sentence (under 16 words) saying what you are about to do for them,
    specific to their request, in plain words, ending with something like "one moment" only if it sounds natural.
    Example: for "compare the best laptops for video editing under 2 lakh" say "Comparing the top laptops on GPU,
    screen and price for you." Never answer the question, never give facts or numbers, no markdown. Answer with the
    JSON schema you are given: put the sentence in reply and leave every other field empty.
    """
    static let subscriptionTail = """

    Answer with the JSON schema you are given: reply (what you say), elements (UI to draw; empty if none),
    steps (actions to take now; empty if none), explanation (one plain sentence for the Allow prompt),
    and done (true if after these steps the task is finished, or if there are no steps).
    Steps have not happened when you write the reply, so phrase it as what you are about to do.
    The screenshot is context, not the topic: when the question doesn't refer to the screen ("explain attention",
    "how do vaccines work"), answer it directly and say nothing about what's on the screen.

    Walkthrough mode: when the user wants to LEARN how to do something in an app ("show me how", "teach me",
    "walk me through", "how do I ... here"), do not act for them. Return guide = the ONE next step on the
    current screen (instruction + the exact centre and size of what to click), with steps empty and done false.
    You get a new screenshot after each step; keep going one step at a time until finished, then return
    done true and a short reply like "That's it — you exported the PDF." Keep the reply for each step to a few words.
    """

    static let stepSchema: JSON = [
        "type": "object",
        "properties": [
            "kind": ["type": "string", "enum": ["open_url", "open_app", "run_applescript", "type_text", "press_keys", "click", "drag", "scroll", "read_page", "app_command"]],
            "value": ["type": "string", "description": "For app_command: the command name."],
            "args": ["type": "string", "description": "For app_command only."],
            "x": ["type": "number"], "y": ["type": "number"],
            "x2": ["type": "number", "description": "drag only: where it ends"], "y2": ["type": "number", "description": "drag only: where it ends"],
        ],
        "required": ["kind"],
    ]

    static let elementSchema: JSON = [
        "type": "object",
        "properties": [
            "type": ["type": "string", "enum": ["highlight", "point", "card", "steps", "arrow", "circle", "underline", "label", "diagram", "graphic", "sticky", "highlighter", "explainer", "margin"],
                     "description": "highlight: box around a region. point: the buddy cursor flies here with a label. card: title + body. steps: numbered list in items. arrow: hand-drawn arrow from (x,y) to (x2,y2), title = note at the tail. circle: hand-drawn circle around the region x,y,width,height. underline: hand-drawn line under the region. label: short handwritten note at x,y. diagram: an explanatory diagram (nodes + edges) drawn in a panel at x,y,width,height. graphic: a live animated graphic you write as HTML/SVG/CSS/JS in html, shown on a paper card at x,y,width,height (or straight on the screen with bare true). highlighter: a yellow highlighter swipe over a line of text (use the exact box from Text on screen). sticky: a yellow sticky note (title + body) the user keeps on screen like a sticky board: reminders, warnings, key takeaways, a short checklist."],
            "x": ["type": "number"], "y": ["type": "number"],
            "width": ["type": "number"], "height": ["type": "number"],
            "x2": ["type": "number"], "y2": ["type": "number"],
            "title": ["type": "string"], "body": ["type": "string"],
            "items": ["type": "array", "items": ["type": "string"]],
            "direction": ["type": "string", "enum": ["right", "down"], "description": "diagram flow direction"],
            "html": ["type": "string", "description": "graphic only: self-contained HTML body content (inline <svg>, <canvas>, <style>, <script>). No external files or network (blocked)."],
            "bare": ["type": "boolean", "description": "graphic only: true = no panel, draw straight over the screen (transparent background)"],
            "color": ["type": "string", "enum": ["yellow", "green", "red", "blue", "orange", "pink"], "description": "pen/highlighter colour by meaning: yellow key text, green good/done/correct, red problem/warning/error, blue info/definition, orange look here, pink a second highlight group."],
            "kind": ["type": "string", "enum": ["loop", "steps", "compare", "timeline", "bars"], "description": "explainer only: loop (a cycle: stages around a circle with flow, e.g. heart, water cycle), steps (how to do something, in order), compare (two sides with ✓ / ✗ points; prefix a point with '-' for a minus), timeline (events in time)."],
            "stages": ["type": "array", "description": "explainer loop/steps/timeline items in order", "items": ["type": "object", "properties": [
                "label": ["type": "string", "description": "2-4 words"], "detail": ["type": "string", "description": "3-7 words"],
                "when": ["type": "string", "description": "timeline only: date or time"],
                "color": ["type": "string", "enum": ["blue", "purple", "salmon", "green"]]], "required": ["label"]]],
            "sides": ["type": "array", "description": "explainer compare: exactly two sides", "items": ["type": "object", "properties": [
                "name": ["type": "string"], "points": ["type": "array", "items": ["type": "string"]]], "required": ["name", "points"]]],
            "center": ["type": "string", "description": "explainer loop: what goes in the middle (e.g. 'Your heart')"],
            "takeaway": ["type": "string", "description": "explainer: one-line takeaway written at the end"],
            "look": ["type": "string", "enum": ["paper", "board", "ink", "cutaway", "blueprint", "flat", "editorial", "math", "specimen", "glass", "keynote", "terminal", "isometric", "screencast", "watercolor", "line"], "description": "diagram/graphic look. Graphics: pick by what the learner must SEE (see ART DIRECTION; also keynote, terminal, isometric, screencast, watercolor, line): cutaway (machines, engines, rockets, devices), blueprint (mechanisms, structures, how it is built), flat (space, nature, cells, big science ideas), specimen (anatomy, organs, species, history plates), math (equations, papers, ML, algorithms, physics derivations), editorial (numbers, politics, economics, comparisons), glass (software, networks, AI systems, products), paper (casual ideas, brainstorms). Diagrams: paper, board or ink."],
            "say": ["type": "string", "description": "What you say out loud while this mark is being drawn, like a person beside the user pointing as they talk (one short sentence). The marks are drawn in order, each with its line."],
            "nodes": ["type": "array", "items": ["type": "object", "properties": [
                "id": ["type": "string"], "label": ["type": "string", "description": "1-4 words"],
                "detail": ["type": "string", "description": "optional few words under the label"],
                "shape": ["type": "string", "enum": ["box", "pill", "circle", "diamond"], "description": "box = a thing, pill = an action or step, circle = start/end, diamond = a decision"],
                "say": ["type": "string", "description": "diagram: what you say while THIS box is being written (one short sentence). Boxes are written one by one, in the order given, as each line is spoken."]], "required": ["id", "label"]]],
            "edges": ["type": "array", "items": ["type": "object", "properties": [
                "from": ["type": "string"], "to": ["type": "string"], "label": ["type": "string"]], "required": ["from", "to"]]],
        ],
        "required": ["type", "x", "y"],
    ]

    static let tools: [JSON] = [
        [
            "name": "show_ui",
            "description": "Draw UI on top of the user's screen. Replaces earlier drawings unless keep_existing is true.",
            "input_schema": ["type": "object",
                             "properties": ["elements": ["type": "array", "items": elementSchema],
                                            "keep_existing": ["type": "boolean"]],
                             "required": ["elements"]],
        ],
        [
            "name": "remember",
            "description": "Save a lasting fact or preference the user asked you to remember (shared notes).",
            "input_schema": ["type": "object", "properties": ["fact": ["type": "string"]], "required": ["fact"]],
        ],
        [
            "name": "clear_ui",
            "description": "Remove everything drawn on screen.",
            "input_schema": ["type": "object", "properties": [String: Any]()],
        ],
        [
            "name": "do_steps",
            "description": "Act on the Mac: a batch of steps run in order after the user presses Allow. Returns what happened plus a new screenshot.",
            "input_schema": ["type": "object",
                             "properties": ["steps": ["type": "array", "items": stepSchema],
                                            "explanation": ["type": "string", "description": "One plain sentence for the Allow prompt."]],
                             "required": ["steps", "explanation"]],
        ],
    ]
}
