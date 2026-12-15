//
//  Narrator.swift
//  "A person beside you": speech that the drawing can wait on. Each mark has a
//  spoken line; the buddy draws the mark while that line is being said.
//  Lines play one after another from Notch's own queue. Each line is spoken by the
//  natural cloud voice (CloudVoice, fetched as soon as it is queued so the next line
//  is ready when the current one ends); only if that's unavailable does the system
//  voice read it, so Notch is never silent. We wait for a line to START before drawing.
//

import AVFoundation

@MainActor
final class Narrator: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    let synth = AVSpeechSynthesizer()
    /// Captions: (whole sentence, range of the word being spoken). nil sentence = finished.
    var onWord: ((String?, NSRange) -> Void)?

    /// One spoken line.
    final class Line {
        let text: String
        var clip: Task<VoiceClip?, Never>?
        init(_ t: String) { text = t }
    }
    private var queue: [Line] = []
    private var current: Line?
    private var player: AVAudioPlayer?
    private var wordTimer: Timer?
    private var fallbackLines: [ObjectIdentifier: Line] = [:]     // system-voice utterance → line
    private var startWaiters: [ObjectIdentifier: CheckedContinuation<Void, Never>] = [:]
    private var finishWaiters: [ObjectIdentifier: CheckedContinuation<Void, Never>] = [:]

    override init() {
        super.init()
        synth.delegate = self
    }

    var isSpeaking: Bool { current != nil || !queue.isEmpty || synth.isSpeaking }
    /// Set when the user cuts Notch off: the rest of that answer (still streaming in) stays silent,
    /// so a barge-in sticks. The next question clears it.
    var muted = false

    func stop() {
        queue.forEach { $0.clip?.cancel() }
        queue = []
        current = nil
        wordTimer?.invalidate(); wordTimer = nil
        player?.stop(); player = nil
        synth.stopSpeaking(at: .immediate)
        fallbackLines = [:]
        onWord?(nil, NSRange(location: 0, length: 0))       // captions go the moment speech stops
        startWaiters.values.forEach { $0.resume() }; startWaiters = [:]
        finishWaiters.values.forEach { $0.resume() }; finishWaiters = [:]
    }

    @discardableResult
    func speak(_ raw: String) -> Line {
        // code marks are for the eye: a voice reads `x` as "backtick x", so drop them before speaking
        let text = raw.replacingOccurrences(of: "`", with: "")
        let line = Line(text)
        if muted { return line }
        // A developer test copy is silent: it must never talk over the user's real Notch.
        if AppDelegate.hidden && ProcessInfo.processInfo.environment["NOTCH_VOICE_TEST"] == nil { return line }
        line.clip = Task { await Self.render(text) }        // render now, play in turn
        queue.append(line)
        pump()
        return line
    }

    /// Queue `text` and return when it starts being spoken (so a drawing can begin with the words).
    @discardableResult
    func speakAndWaitForStart(_ text: String) async -> Line {
        let l = speak(text)
        if muted { return l }
        if AppDelegate.hidden && ProcessInfo.processInfo.environment["NOTCH_VOICE_TEST"] == nil { return l }
        if current === l && (player?.isPlaying == true || synth.isSpeaking) { return l }
        await withCheckedContinuation { c in startWaiters[ObjectIdentifier(l)] = c }
        return l
    }

    func waitForFinish(_ l: Line) async {
        guard !muted, current === l || queue.contains(where: { $0 === l }) else { return }
        await withCheckedContinuation { c in finishWaiters[ObjectIdentifier(l)] = c }
    }

    /// Which voice speaks: "builtin" (default, on-device Kokoro) or "cloud" (premium, ElevenLabs).
    static var engine: String {
        get { UserDefaults.standard.string(forKey: "voiceEngine") ?? "builtin" }
        set { UserDefaults.standard.set(newValue, forKey: "voiceEngine") }
    }

    /// The best available natural voice for this line; nil = only the system voice is left.
    static func render(_ text: String) async -> VoiceClip? {
        if engine == "cloud", CloudVoice.shared.available, let c = await CloudVoice.shared.clip(text) { return c }
        if LocalVoice.shared.available, let c = await LocalVoice.shared.clip(text) { return c }
        if engine != "cloud", CloudVoice.shared.available { return await CloudVoice.shared.clip(text) }
        return nil
    }

    // MARK: Playback

    private func pump() {
        guard current == nil, !queue.isEmpty else { return }
        let l = queue.removeFirst()
        current = l
        Task { @MainActor in
            let clip = await l.clip?.value
            guard self.current === l else { return }           // stopped meanwhile
            if let clip, let p = try? AVAudioPlayer(data: clip.audio) {
                self.player = p
                p.delegate = self
                p.prepareToPlay()
                p.play(); Agent.tmark("voice starts (cloud/local audio)")
                self.started(l)
                self.followWords(clip, of: l, player: p)
            } else {
                self.speakWithSystemVoice(l)
            }
        }
    }

    /// Captions: move the highlighted word with the audio.
    private func followWords(_ clip: VoiceClip, of l: Line, player p: AVAudioPlayer) {
        wordTimer?.invalidate()
        var last = -1
        let t = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.current === l else { return }
                let now = p.currentTime
                let i = (clip.words.lastIndex { $0.start <= now + 0.03 }) ?? 0
                if i != last, i < clip.words.count { last = i; self.onWord?(l.text, clip.words[i].range) }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        wordTimer = t
        if let first = clip.words.first { onWord?(l.text, first.range) }
    }

    private func started(_ l: Line) {
        startWaiters.removeValue(forKey: ObjectIdentifier(l))?.resume()
    }

    private func finished(_ l: Line) {
        guard current === l else { return }
        wordTimer?.invalidate(); wordTimer = nil
        player = nil
        current = nil
        startWaiters.removeValue(forKey: ObjectIdentifier(l))?.resume()
        finishWaiters.removeValue(forKey: ObjectIdentifier(l))?.resume()
        if queue.isEmpty { onWord?(nil, NSRange(location: 0, length: 0)) }
        pump()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in if let l = self.current, self.player === p { self.finished(l) } }
    }

    // MARK: System voice (fallback only)

    private func speakWithSystemVoice(_ l: Line) {
        let u = AVSpeechUtterance(string: l.text)
        u.voice = Self.voice
        u.rate = Self.voice?.quality == .default ? 0.52 : AVSpeechUtteranceDefaultSpeechRate * 0.98
        u.prefersAssistiveTechnologySettings = false
        fallbackLines[ObjectIdentifier(u)] = l
        synth.speak(u); Agent.tmark("voice starts (system voice)")
    }

    /// The user's chosen system voice, or the best natural-sounding English one on this Mac.
    static var voice: AVSpeechSynthesisVoice? {
        if let id = UserDefaults.standard.string(forKey: "voiceID"), let v = AVSpeechSynthesisVoice(identifier: id) { return v }
        return bestVoices.first ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    static var bestVoices: [AVSpeechSynthesisVoice] {
        let region = Locale.current.region?.identifier ?? "US"
        func score(_ v: AVSpeechSynthesisVoice) -> Int {
            var s = v.quality == .premium ? 30 : v.quality == .enhanced ? 20 : 0
            if v.identifier.contains("siri") || v.identifier.contains("neural") { s += 15 }
            if v.language.hasSuffix(region) { s += 5 }
            return s
        }
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") && $0.quality != .default }
            .sorted { score($0) > score($1) }
    }

    /// Settings preview: the cloud voice when it's on, otherwise the given system voice.
    func preview(_ v: AVSpeechSynthesisVoice?) {
        stop()
        if Self.engine == "cloud" || LocalVoice.shared.available { speak("Hi, I'm Notch. Ask me anything about your screen."); return }
        guard let v else { return }
        let u = AVSpeechUtterance(string: "Hi, I'm Notch. Ask me anything about your screen.")
        u.voice = v
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 0.98
        synth.speak(u); Agent.tmark("voice starts (system voice)")
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, willSpeakRangeOfSpeechString r: NSRange, utterance u: AVSpeechUtterance) {
        let text = u.speechString
        Task { @MainActor in self.onWord?(text, r) }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        let id = ObjectIdentifier(u)
        Task { @MainActor in if let l = self.fallbackLines[id] { self.started(l) } }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        let id = ObjectIdentifier(u)
        Task { @MainActor in
            if let l = self.fallbackLines.removeValue(forKey: id) { self.finished(l) }
            else if !self.synth.isSpeaking { self.onWord?(nil, NSRange(location: 0, length: 0)) }
        }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        let id = ObjectIdentifier(u)
        Task { @MainActor in
            if let l = self.fallbackLines.removeValue(forKey: id) { self.finished(l) }
            if !self.synth.isSpeaking { self.onWord?(nil, NSRange(location: 0, length: 0)) }
        }
    }
}
