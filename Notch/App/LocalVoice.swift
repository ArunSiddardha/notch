//
//  LocalVoice.swift
//  Notch's built-in natural voice: Kokoro-82M running on the Mac's Neural Engine via
//  FluidAudio (Apache 2.0). No server, no key, no per-minute cost, works offline.
//  The model is fetched once on first use (into Application Support), loaded only
//  while Notch talks, and unloaded after a few idle minutes so Notch stays light.
//

import Foundation
import FluidAudio

@MainActor
final class LocalVoice {
    static let shared = LocalVoice()

    /// Kokoro English voices (downloaded on demand; af_heart is bundled with the model).
    static let voices: [(id: String, name: String)] = [
        ("af_heart", "Heart · warm"), ("af_bella", "Bella · bright"), ("am_michael", "Michael · calm"), ("bm_george", "George · British"),
    ]
    var voice: String {
        get { UserDefaults.standard.string(forKey: "localVoice") ?? "af_heart" }
        set { UserDefaults.standard.set(newValue, forKey: "localVoice") }
    }
    private var manager: KokoroAneManager?
    private var loading: Task<KokoroAneManager?, Never>?
    private var idle: DispatchWorkItem?
    private(set) var failed = false

    var available: Bool { !failed }

    /// Load the model ahead of time (e.g. at launch), so the first answer speaks without a wait.
    func warmUp() { Task { _ = await load() } }

    func clip(_ text: String) async -> VoiceClip? {
        guard let m = await load() else { return nil }
        defer { scheduleUnload() }
        let t0 = Date()
        guard let wav = try? await m.synthesize(text: text, voice: voice) else { return nil }
        if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" {
            print("LOCALVOICE \(String(format: "%.2f", Date().timeIntervalSince(t0)))s for \(text.count) chars")
        }
        return VoiceClip(audio: wav, words: Self.estimateWords(text, duration: Self.duration(ofWAV: wav)))
    }

    private func load() async -> KokoroAneManager? {
        if let manager { idle?.cancel(); return manager }
        if let loading { return await loading.value }
        let task = Task<KokoroAneManager?, Never> {
            let version: KokoroAneVersion
            if #available(macOS 15, *) { version = .v3 } else { version = .legacy }
            let m = KokoroAneManager(variant: .english, defaultVoice: "af_heart", version: version)
            do { try await m.initialize(); return m } catch {
                if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("LOCALVOICE load failed: \(error)") }
                return nil
            }
        }
        loading = task
        let m = await task.value
        loading = nil
        manager = m
        if m == nil { failed = true }
        return m
    }

    /// Free the model's memory after 4 idle minutes.
    private func scheduleUnload() {
        idle?.cancel()
        let w = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, let m = self.manager else { return }
                self.manager = nil
                await m.cleanup()
            }
        }
        idle = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 240, execute: w)
    }

    static func duration(ofWAV d: Data) -> Double {
        // 24 kHz mono 16-bit PCM after a 44-byte header
        max(0.1, Double(max(0, d.count - 44)) / 2 / 24_000)
    }

    /// Word start times spread by word length (Kokoro gives no word timings): close enough for captions.
    static func estimateWords(_ text: String, duration: Double) -> [(range: NSRange, start: Double)] {
        let ns = text as NSString
        let ms = (try? NSRegularExpression(pattern: "\\S+"))?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? []
        let weights = ms.map { Double($0.range.length) + 2.5 }
        let total = max(1, weights.reduce(0, +))
        let lead = 0.12, usable = max(0.1, duration - 0.25)
        var t = lead
        return ms.enumerated().map { i, m in
            defer { t += usable * weights[i] / total }
            return (m.range, t)
        }
    }
}
