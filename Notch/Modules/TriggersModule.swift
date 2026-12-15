//
//  TriggersModule.swift
//  "Every time I snap my fingers, hit send." The user sets up a sound trigger by voice; while one is set, Notch
//  listens for that sound with Apple's on-device sound classifier (no audio leaves the Mac, nothing is recorded)
//  and runs the request each time it hears it. Triggers last until cleared or until Notch quits, so the
//  microphone is never left on across restarts. The orange mic dot shows while one is set.
//

import AppKit
import AVFoundation
import SoundAnalysis
import SwiftUI

@MainActor
final class TriggersModule: NotchModule {
    let id = "triggers"
    let title = "Triggers"
    let symbol = "hand.raised.fingers.spread"

    struct Trigger: Identifiable, Equatable {
        let id = UUID()
        let sound: String          // "snap" or "clap"
        let request: String
    }

    /// Runs a trigger's request (wired to the agent, which skips the Allow card: the user set this up themselves).
    var onFire: ((String) -> Void)?

    @Published private(set) var triggers: [Trigger] = []
    @Published private var lastFired: Date?
    private var listener: SoundListener?

    var livePriority: Int { triggers.isEmpty ? 0 : 15 }
    var compactLeading: AnyView? {
        guard let t = triggers.first else { return nil }
        let fired = lastFired.map { Date().timeIntervalSince($0) < 1.2 } ?? false
        return AnyView(Image(systemName: t.sound == "clap" ? "hands.clap" : "hand.raised.fingers.spread")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(fired ? NotchStyle.brand : .white.opacity(0.85)))
    }
    var compactTrailing: AnyView? { nil }
    var card: AnyView? { nil }
    var quiet: Bool { triggers.isEmpty }
    var glanceLine: String? {
        triggers.first.map { "\(Self.verb($0.sound)) to \($0.request.prefix(40))" }
    }
    func start() {}

    static func verb(_ sound: String) -> String { sound == "clap" ? "Clap" : "Snap" }

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "trigger.add",
                          help: "Set up a sound trigger: from now on, each time the user snaps their fingers (or claps), do something. args: 'snap | what to do' or 'clap | what to do', the what-to-do written as the user's own request, e.g. 'snap | hit send on the email I'm writing'. It runs without asking each time (the user set it up). Use when they say 'every time I snap…', 'when I clap…'.") { [weak self] a in
                guard let self else { return "" }
                return await self.add(a)
            },
            ModuleCommand(name: "trigger.list", help: "List the sound triggers that are set.") { [weak self] _ in
                guard let self else { return "" }
                return self.triggers.isEmpty ? "No triggers set." : self.triggers.map { "\(Self.verb($0.sound)): \($0.request)" }.joined(separator: "\n")
            },
            ModuleCommand(name: "trigger.clear", help: "Remove the sound triggers (all of them, or args 'snap' / 'clap' for one kind). Use for 'stop listening for snaps'.") { [weak self] a in
                guard let self else { return "" }
                let kind = a.lowercased()
                self.triggers.removeAll { kind.isEmpty || kind.contains($0.sound) }
                if self.triggers.isEmpty { self.listener?.stop(); self.listener = nil }
                return self.triggers.isEmpty ? "Triggers off; not listening any more." : "Removed. Still set: \(self.triggers.count)."
            },
        ]
    }

    private func add(_ a: String) async -> String {
        let parts = a.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count == 2, !parts[1].isEmpty else { return "Say it as 'snap | what to do'." }
        let sound = parts[0].lowercased().contains("clap") ? "clap" : "snap"
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else { return "Microphone access wasn't allowed." }
        default: return "The microphone is off for Notch, so I can't hear snaps."
        }
        triggers.removeAll { $0.sound == sound }          // one action per sound
        triggers.append(Trigger(sound: sound, request: parts[1]))
        if listener == nil {
            let l = SoundListener { [weak self] label in
                Task { @MainActor in self?.heard(label) }
            }
            do { try l.start() } catch { triggers.removeAll { $0.sound == sound }; return "Couldn't start listening: \(error.localizedDescription)" }
            listener = l
        }
        return "Set. Each time you \(sound), I'll: \(parts[1]). Say 'stop listening for snaps' to turn it off."
    }

    private func heard(_ label: String) {
        let sound = label == "clapping" ? "clap" : "snap"
        guard let t = triggers.first(where: { $0.sound == sound }) else { return }
        lastFired = Date()
        NSSound(named: "Tink")?.play()                    // a small tick: heard you
        onFire?(t.request)
    }
}

/// Listens to the microphone and reports finger snaps and claps, using Apple's built-in sound classifier.
final class SoundListener: NSObject, SNResultsObserving {
    private let engine = AVAudioEngine()
    private var analyzer: SNAudioStreamAnalyzer?
    private let queue = DispatchQueue(label: "notch.sound.listener")
    private let onHeard: (String) -> Void
    private var lastHit = Date.distantPast
    static let labels: Set<String> = ["finger_snapping", "clapping"]
    static let threshold = 0.6

    init(onHeard: @escaping (String) -> Void) { self.onHeard = onHeard }

    func start() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        let a = SNAudioStreamAnalyzer(format: format)
        let req = try SNClassifySoundRequest(classifierIdentifier: .version1)
        req.windowDuration = CMTime(seconds: 0.5, preferredTimescale: 48_000)   // short window: a snap is brief
        req.overlapFactor = 0.75
        try a.add(req, withObserver: self)
        analyzer = a
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buf, when in
            self?.queue.async { self?.analyzer?.analyze(buf, atAudioFramePosition: when.sampleTime) }
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        analyzer?.completeAnalysis()
        analyzer = nil
    }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let r = result as? SNClassificationResult else { return }
        for c in r.classifications.prefix(3) where Self.labels.contains(c.identifier) && c.confidence >= Self.threshold {
            // one snap is heard by several overlapping windows: act once per 1.5 s
            guard Date().timeIntervalSince(lastHit) > 1.5 else { return }
            lastHit = Date()
            onHeard(c.identifier)
            return
        }
    }

    /// Dev check: the top sounds Apple's classifier hears in a file (to test the pipeline without a microphone).
    static func classify(file: URL) -> [String] {
        final class Collect: NSObject, SNResultsObserving {
            var out: [String] = []
            func request(_ request: SNRequest, didProduce result: SNResult) {
                guard let r = result as? SNClassificationResult, let top = r.classifications.first else { return }
                out.append(String(format: "%.2fs %@ %.2f", r.timeRange.start.seconds, top.identifier, top.confidence))
            }
        }
        guard let fa = try? SNAudioFileAnalyzer(url: file),
              let req = try? SNClassifySoundRequest(classifierIdentifier: .version1) else { return ["can't open"] }
        req.windowDuration = CMTime(seconds: 0.5, preferredTimescale: 48_000)
        let c = Collect()
        try? fa.add(req, withObserver: c)
        fa.analyze()
        return c.out
    }
}
