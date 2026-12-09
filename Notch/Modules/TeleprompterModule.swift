//
//  TeleprompterModule.swift
//  A teleprompter right under the notch, beside the camera, so the eyes stay on the lens while reading.
//    • "teleprompter" with a script pasted or copied: the script appears in a glass strip under the notch
//    • Voice mode (default): it listens on this Mac (Apple's on-device speech, nothing leaves the Mac) and moves
//      on as the words are spoken; it waits when the speaker pauses or ad-libs, and catches up when they skip ahead
//    • Steady mode: scrolls at a set pace (words per minute), for when the mic is busy
//    • The strip is left out of screen recordings and screen sharing, so it never shows in the video
//  Hover shows the controls: pause, slower/faster, voice/steady, close. Our own design.
//

import AppKit
@preconcurrency import AVFoundation
import Speech
import SwiftUI

@MainActor
final class TeleprompterModule: NotchModule {
    static weak var shared: TeleprompterModule?
    let id = "teleprompter"
    let title = "Teleprompter"
    let symbol = "text.aligncenter"
    var livePriority: Int { 0 }
    var compactLeading: AnyView? { nil }
    var compactTrailing: AnyView? { nil }
    var card: AnyView? { nil }
    var quiet: Bool { true }
    func start() {}
    init() { Self.shared = self }

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "prompter.start", help: "Open the teleprompter under the notch (beside the camera) for recording a video. args: the script text, or 'clipboard' to use what the user copied, or a path to a .txt/.md file. It follows the user's voice on-device.") { a in
                let t = a.trimmingCharacters(in: .whitespacesAndNewlines)
                var script = t
                if t.isEmpty || t.lowercased() == "clipboard" { script = NSPasteboard.general.string(forType: .string) ?? "" }
                else if t.hasPrefix("/") || t.hasPrefix("~"), let s = try? String(contentsOfFile: (t as NSString).expandingTildeInPath, encoding: .utf8) { script = s }
                guard script.split(separator: " ").count >= 3 else { return "Copy or paste the script first, then say 'teleprompter'." }
                Prompter.shared.open(script)
                return "Teleprompter open under the notch. It follows your voice; say 'stop teleprompter' when you're done."
            },
            ModuleCommand(name: "prompter.stop", help: "Close the teleprompter.") { _ in Prompter.shared.close(); return "Closed." },
            ModuleCommand(name: "prompter.pause", help: "Pause or resume the teleprompter.") { _ in Prompter.shared.model.paused.toggle(); return Prompter.shared.model.paused ? "Paused." : "Going." },
            ModuleCommand(name: "prompter.speed", help: "Steady mode pace. args: slower | faster | a number of words per minute.") { a in
                let m = Prompter.shared.model
                if let n = Int(a.filter(\.isNumber)) { m.wpm = min(260, max(80, n)) }
                else { m.wpm = min(260, max(80, m.wpm + (a.lowercased().contains("slow") ? -15 : 15))) }
                m.voice = false
                return "Steady at \(m.wpm) words a minute."
            },
        ]
    }
}

/// What the strip shows: the script as lines of words, and where the reader is.
@MainActor
final class PrompterModel: ObservableObject {
    struct Line: Identifiable { let id: Int; let words: [String]; let first: Int }
    @Published var lines: [Line] = []
    @Published var index = 0                       // the next word to be read
    @Published var paused = false
    @Published var voice = true
    @Published var listening = false
    @Published var wpm = 150
    var words: [String] = []                       // display words
    var keys: [String] = []                        // normalised, for matching speech

    func load(_ script: String, perLine: Int = 46) {
        words = script.split(whereSeparator: \.isWhitespace).map(String.init)
        keys = words.map(Self.norm)
        var out: [Line] = [], cur: [String] = [], first = 0, len = 0
        for (i, w) in words.enumerated() {
            if len + w.count + 1 > perLine, !cur.isEmpty { out.append(Line(id: out.count, words: cur, first: first)); cur = []; len = 0; first = i }
            cur.append(w); len += w.count + 1
            if w.hasSuffix(".") || w.hasSuffix("?") || w.hasSuffix("!") || w.hasSuffix(":") , len > perLine / 2 {
                out.append(Line(id: out.count, words: cur, first: first)); cur = []; len = 0; first = i + 1
            }
        }
        if !cur.isEmpty { out.append(Line(id: out.count, words: cur, first: first)) }
        lines = out; index = 0
    }

    var currentLine: Int { lines.lastIndex { $0.first <= index } ?? 0 }

    static func norm(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Follow speech: line up the last few words heard with the script just ahead of the reader and move there.
    /// The newest heard word is matched at position p (from the reader's place up to 40 words ahead, so a skipped
    /// sentence is caught up), with the words before it matched backwards. Two or more matching words may jump;
    /// a single word only moves the reader if it is the next word or one after, so stray words and ad-libs never
    /// send it flying. It never goes backwards.
    func follow(heard: [String]) {
        let h = heard.map(Self.norm).filter { !$0.isEmpty }
        guard let last = h.last, index < keys.count else { return }
        let tail = Array(h.suffix(4))
        let lo = max(0, index - 1), hi = min(keys.count, index + 40)
        var best: (pos: Int, score: Int)? = nil
        for p in lo..<hi where keys[p] == last {
            var score = 1
            for k in 1..<tail.count {                    // an unbroken run only: gaps don't count
                guard p - k >= 0, keys[p - k] == tail[tail.count - 1 - k] else { break }
                score += 1
            }
            let near = p - index <= 1
            guard score >= 2 || near else { continue }
            if best == nil || score > best!.score || (score == best!.score && p < best!.pos) { best = (p, score) }
        }
        if let b = best, b.pos + 1 > index { index = b.pos + 1 }
    }
}

@MainActor
final class Prompter {
    static let shared = Prompter()
    let model = PrompterModel()
    private var panel: NSPanel?
    private var steady: Timer?
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let recognizer = SFSpeechRecognizer()

    func open(_ script: String) {
        model.load(script)
        model.paused = false
        show()
        startSteadyTimer()
        if model.voice { startListening() }
    }

    func close() {
        stopListening()
        steady?.invalidate(); steady = nil
        panel?.orderOut(nil); panel?.contentView = nil
    }

    private func show() {
        if panel == nil {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.level = .statusBar; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]; p.hidesOnDeactivate = false
            p.sharingType = .none                       // never appears in screen recordings or screen sharing
            panel = p
        }
        guard let panel, let screen = NSScreen.main else { return }
        let host = NSHostingView(rootView: PrompterView(model: model, close: { [weak self] in self?.close() },
                                                        toggleVoice: { [weak self] in self?.toggleVoice() }))
        let size = CGSize(width: 560, height: 176)
        host.frame.size = size
        panel.contentView = host
        let top = screen.frame.maxY - (screen.safeAreaInsets.top > 0 ? screen.safeAreaInsets.top : 24) - 4
        panel.setFrame(NSRect(x: screen.frame.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height), display: true)
        if AppDelegate.devRun { panel.alphaValue = 0.01 }
        panel.orderFrontRegardless()
    }

    func toggleVoice() {
        model.voice.toggle()
        if model.voice { startListening() } else { stopListening() }
    }

    /// Steady mode advances by the pace; in voice mode the timer only nudges forward through long silences? No:
    /// voice mode waits for the speaker, so the timer does nothing then.
    private func startSteadyTimer() {
        steady?.invalidate()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let m = self?.model, !m.paused, !m.voice, m.index < m.words.count else { return }
                m.index = min(m.words.count, m.index + max(1, Int((Double(m.wpm) / 60 * 0.25).rounded())))
            }
        }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)
        steady = t
    }

    // MARK: on-device speech

    private func startListening() {
        if AppDelegate.devRun { return }
        SFSpeechRecognizer.requestAuthorization { st in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard st == .authorized, let r = self.recognizer, r.isAvailable, r.supportsOnDeviceRecognition else {
                    self.model.voice = false; return                   // no on-device speech: steady mode
                }
                self.beginRecognition(r)
            } }
        }
    }

    private func beginRecognition(_ r: SFSpeechRecognizer) {
        stopListening()
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.requiresOnDeviceRecognition = true                       // nothing leaves the Mac
        req.shouldReportPartialResults = true
        request = req
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: fmt) { buf, _ in req.append(buf) }
        engine.prepare()
        guard (try? engine.start()) != nil else { model.voice = false; return }
        model.listening = true
        task = r.recognitionTask(with: req) { [weak self] result, error in
            let words = result?.bestTranscription.segments.suffix(6).map(\.substring) ?? []
            let done = error != nil || (result?.isFinal ?? false)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self else { return }
                if !self.model.paused { self.model.follow(heard: words) }
                // recognition sessions end after a while: start a fresh one while the strip is open
                if done, self.panel?.isVisible == true, self.model.voice { self.beginRecognition(r) }
            } }
        }
    }

    private func stopListening() {
        task?.cancel(); task = nil
        request?.endAudio(); request = nil
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        model.listening = false
    }
}

/// The strip: the line being read in white, read words dimmed, the next lines fading; controls on hover.
private struct PrompterView: View {
    @ObservedObject var model: PrompterModel
    let close: () -> Void
    let toggleVoice: () -> Void
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let cur = model.currentLine
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 6) {
                ForEach(model.lines.filter { $0.id >= cur - 1 && $0.id <= cur + 2 }) { line in
                    lineText(line, cur: cur)
                        .font(.system(size: line.id == cur ? 24 : 21, weight: line.id == cur ? .semibold : .medium))
                        .opacity(line.id < cur ? 0.32 : line.id == cur ? 1 : (line.id == cur + 1 ? 0.75 : 0.45))
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity)
                }
                if model.index >= model.words.count, !model.words.isEmpty {
                    Text("End of script").font(.system(size: 13, weight: .semibold)).foregroundStyle(NotchStyle.mint)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: cur)
            .padding(.horizontal, 22).padding(.vertical, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)

            if hover {
                HStack(spacing: 6) {
                    ctl(model.paused ? "play.fill" : "pause.fill", "Pause or go") { model.paused.toggle() }
                    ctl(model.voice ? "waveform" : "metronome", model.voice ? "Following your voice (tap for steady pace)" : "Steady pace (tap to follow your voice)", toggleVoice)
                    if !model.voice {
                        ctl("minus", "Slower") { model.wpm = max(80, model.wpm - 15) }
                        Text("\(model.wpm)").font(NotchStyle.number(11)).foregroundStyle(.white.opacity(0.8))
                        ctl("plus", "Faster") { model.wpm = min(260, model.wpm + 15) }
                    }
                    ctl("backward.end.fill", "Back to the start") { model.index = 0 }
                    ctl("xmark", "Close", close)
                }
                .padding(8)
            }
        }
        .frame(width: 540, height: 160)
        .notchGlass(cornerRadius: 22)
        .overlay(alignment: .topLeading) {
            if model.voice && model.listening {
                Circle().fill(NotchStyle.mint).frame(width: 6, height: 6).padding(12).help("Listening on this Mac").accessibilityLabel("Listening on this Mac")
            }
        }
        .padding(8)
        .onHover { hover = $0 }
    }

    private func lineText(_ line: PrompterModel.Line, cur: Int) -> Text {
        var t = Text("")
        for (k, w) in line.words.enumerated() {
            let i = line.first + k
            let read = i < model.index
            t = t + Text((k == 0 ? "" : " ") + w).foregroundColor(read && line.id == cur ? .white.opacity(0.45) : .white)
        }
        return t
    }

    private func ctl(_ s: String, _ help: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: s).font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                .frame(width: 24, height: 24).notchGlass(Circle(), interactive: true)
        }.buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}
