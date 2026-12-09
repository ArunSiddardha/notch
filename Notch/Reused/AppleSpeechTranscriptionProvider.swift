//
//  AppleSpeechTranscriptionProvider.swift
//  leanring-buddy
//
//  Local fallback transcription provider backed by Apple's Speech framework.
//

import AVFoundation
import Foundation
import Speech

struct AppleSpeechTranscriptionProviderError: LocalizedError {
    let message: String

    var errorDescription: String? {
        message
    }
}

final class AppleSpeechTranscriptionProvider: BuddyTranscriptionProvider {
    let displayName = "Apple Speech"
    let requiresSpeechRecognitionPermission = true
    let isConfigured = true
    let unavailableExplanation: String? = nil

    func startStreamingSession(
        keyterms: [String],
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession {
        if #available(macOS 26, *), let modern = await ModernSpeechStream.make(contextualStrings: keyterms) {
            return ModernSpeechSession(stream: modern, onTranscriptUpdate: onTranscriptUpdate,
                                       onFinalTranscriptReady: onFinalTranscriptReady)
        }
        guard let speechRecognizer = Self.makeBestAvailableSpeechRecognizer() else {
            throw AppleSpeechTranscriptionProviderError(message: "dictation is not available on this mac.")
        }

        return try AppleSpeechTranscriptionSession(
            speechRecognizer: speechRecognizer,
            onTranscriptUpdate: onTranscriptUpdate,
            onFinalTranscriptReady: onFinalTranscriptReady,
            onError: onError
        )
    }

    private static func makeBestAvailableSpeechRecognizer() -> SFSpeechRecognizer? {
        let preferredLocales = [
            Locale.autoupdatingCurrent,
            Locale(identifier: "en-US")
        ]

        for preferredLocale in preferredLocales {
            if let speechRecognizer = SFSpeechRecognizer(locale: preferredLocale) {
                return speechRecognizer
            }
        }

        return SFSpeechRecognizer()
    }
}

private final class AppleSpeechTranscriptionSession: NSObject, BuddyStreamingTranscriptionSession {
    let finalTranscriptFallbackDelaySeconds: TimeInterval = 1.8

    private let recognitionRequest: SFSpeechAudioBufferRecognitionRequest
    /// Must be kept alive for the whole session, or recognition silently stops.
    private let speechRecognizer: SFSpeechRecognizer
    private var recognitionTask: SFSpeechRecognitionTask?
    private let onTranscriptUpdate: (String) -> Void
    private let onFinalTranscriptReady: (String) -> Void
    private let onError: (Error) -> Void

    private var latestRecognizedText = ""
    private var hasRequestedFinalTranscript = false
    private var hasDeliveredFinalTranscript = false

    init(
        speechRecognizer: SFSpeechRecognizer,
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) throws {
        self.recognitionRequest = SFSpeechAudioBufferRecognitionRequest()
        self.speechRecognizer = speechRecognizer
        self.onTranscriptUpdate = onTranscriptUpdate
        self.onFinalTranscriptReady = onFinalTranscriptReady
        self.onError = onError

        super.init()

        recognitionRequest.shouldReportPartialResults = true
        recognitionRequest.taskHint = .dictation
        recognitionRequest.addsPunctuation = true

        if speechRecognizer.supportsOnDeviceRecognition {
            recognitionRequest.requiresOnDeviceRecognition = true
        }

        recognitionTask = speechRecognizer.recognitionTask(with: recognitionRequest) { [weak self] result, error in
            self?.handleRecognitionEvent(result: result, error: error)
        }
    }

    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) {
        guard !hasRequestedFinalTranscript else { return }
        recognitionRequest.append(audioBuffer)
    }

    func requestFinalTranscript() {
        guard !hasRequestedFinalTranscript else { return }
        hasRequestedFinalTranscript = true
        recognitionRequest.endAudio()
    }

    func cancel() {
        recognitionTask?.cancel()
        recognitionTask = nil
    }

    private func handleRecognitionEvent(
        result: SFSpeechRecognitionResult?,
        error: Error?
    ) {
        if let result {
            latestRecognizedText = result.bestTranscription.formattedString
            onTranscriptUpdate(latestRecognizedText)

            if result.isFinal {
                deliverFinalTranscriptIfNeeded(latestRecognizedText)
                return
            }
        }

        guard let error else { return }

        if hasRequestedFinalTranscript && !latestRecognizedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            deliverFinalTranscriptIfNeeded(latestRecognizedText)
        } else {
            onError(error)
        }
    }

    private func deliverFinalTranscriptIfNeeded(_ transcriptText: String) {
        guard !hasDeliveredFinalTranscript else { return }
        hasDeliveredFinalTranscript = true
        onFinalTranscriptReady(transcriptText)
    }

    deinit {
        cancel()
    }
}

// MARK: - New Apple speech model (macOS 26+)

@available(macOS 26, *)
final class ModernSpeechStream: @unchecked Sendable {
    private let analyzer: SpeechAnalyzer
    private let transcriber: SpeechTranscriber
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let format: AVAudioFormat
    private var converter: AVAudioConverter?
    private var resultsTask: Task<Void, Never>?
    private let lock = NSLock()
    private var finalized = ""
    private var volatile = ""
    private var closed = false
    var onUpdate: ((String) -> Void)?

    private static var downloading = false

    var text: String { lock.withLock { Self.join(finalized, volatile) } }

    /// nil when the new model can't be used right now (older Mac, no English model yet: download started).
    static func make(contextualStrings: [String] = []) async -> ModernSpeechStream? {
        guard SpeechTranscriber.isAvailable else { return nil }
        let want = Locale.current.language.languageCode?.identifier == "en" ? Locale.current : Locale(identifier: "en-US")
        var found = await SpeechTranscriber.supportedLocale(equivalentTo: want)
        if found == nil { found = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) }
        guard let locale = found else { return nil }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
        let installed = await SpeechTranscriber.installedLocales.contains { $0.identifier(.bcp47) == locale.identifier(.bcp47) }
        if !installed {
            if !downloading, let req = try? await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                downloading = true
                Task.detached { try? await req.downloadAndInstall(); downloading = false; print("🎙️ new speech model installed for \(locale.identifier)") }
            }
            return nil
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { return nil }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        // product words a general model mishears; plus whatever the caller passes
        let words = Array(NSOrderedSet(array: contextualStrings + ["Notch", "Feynix", "Claude", "Claude Code"]).compactMap { $0 as? String }.prefix(100))
        if !words.isEmpty {
            let ctx = AnalysisContext(); ctx.contextualStrings[.general] = words
            try? await analyzer.setContext(ctx)
        }
        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
        do { try await analyzer.start(inputSequence: stream) } catch { cont.finish(); return nil }
        let s = ModernSpeechStream(analyzer: analyzer, transcriber: transcriber, input: cont, format: format)
        s.listen()
        print("🎙️ Transcription: Apple SpeechAnalyzer (\(locale.identifier))")
        return s
    }

    private init(analyzer: SpeechAnalyzer, transcriber: SpeechTranscriber, input: AsyncStream<AnalyzerInput>.Continuation, format: AVAudioFormat) {
        self.analyzer = analyzer; self.transcriber = transcriber; self.input = input; self.format = format
    }

    private func listen() {
        resultsTask = Task { [weak self, transcriber] in
            do {
                for try await r in transcriber.results {
                    guard let self else { return }
                    let t = String(r.text.characters)
                    let now = self.take(t, final: r.isFinal)
                    self.onUpdate?(now)
                }
            } catch { }
        }
    }

    private func take(_ t: String, final: Bool) -> String {
        lock.withLock {
            if final { finalized = Self.join(finalized, t); volatile = "" } else { volatile = t }
            return Self.join(finalized, volatile)
        }
    }
    private func close() -> Bool { lock.withLock { let was = closed; closed = true; return was } }

    private static func join(_ a: String, _ b: String) -> String {
        let a = a.trimmingCharacters(in: .whitespaces), b = b.trimmingCharacters(in: .whitespaces)
        return a.isEmpty ? b : b.isEmpty ? a : a + " " + b
    }

    /// Call from the audio thread with mic buffers in any format.
    func append(_ buffer: AVAudioPCMBuffer) {
        guard !lock.withLock({ closed }) else { return }
        if buffer.format == format { input.yield(AnalyzerInput(buffer: buffer)); return }
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: format)
            converter?.primeMethod = .none
        }
        guard let converter else { return }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let cap = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: cap) else { return }
        var fed = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData; return buffer
        }
        if err == nil, out.frameLength > 0 { input.yield(AnalyzerInput(buffer: out)) }
    }

    /// Stop listening and return everything heard.
    func finish() async -> String {
        if !close() {
            input.finish()
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
            _ = await resultsTask?.value
        }
        return text
    }

    func cancel() {
        _ = close()
        input.finish()
        resultsTask?.cancel()
        Task { [analyzer] in await analyzer.cancelAndFinishNow() }
    }
}

@available(macOS 26, *)
private final class ModernSpeechSession: BuddyStreamingTranscriptionSession {
    let finalTranscriptFallbackDelaySeconds: TimeInterval = 3
    private let stream: ModernSpeechStream
    private let onFinal: (String) -> Void
    private var requested = false

    init(stream: ModernSpeechStream, onTranscriptUpdate: @escaping (String) -> Void, onFinalTranscriptReady: @escaping (String) -> Void) {
        self.stream = stream; self.onFinal = onFinalTranscriptReady
        stream.onUpdate = { t in DispatchQueue.main.async { onTranscriptUpdate(t) } }
    }
    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) { stream.append(audioBuffer) }
    func requestFinalTranscript() {
        guard !requested else { return }
        requested = true
        Task { [stream, onFinal] in
            let t = await stream.finish()
            DispatchQueue.main.async { onFinal(t) }
        }
    }
    func cancel() { stream.cancel() }
}
