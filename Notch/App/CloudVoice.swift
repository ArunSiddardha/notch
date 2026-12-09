//
//  CloudVoice.swift
//  A natural, human-sounding voice for Notch (ElevenLabs Flash v2.5): low latency, the
//  same voice in any language, and per-character timings so captions follow every word.
//  The key lives in ~/Library/Application Support/Notch/voice.key (later: a Feynix proxy,
//  so users never need a key). If there's no key or the network fails, Notch falls back
//  to the system voice so it is never silent.
//

import Foundation

struct VoiceClip {
    let audio: Data
    /// Each word's range in the spoken text and the second it starts.
    let words: [(range: NSRange, start: Double)]
}

@MainActor
final class CloudVoice {
    static let shared = CloudVoice()

    /// Warm, friendly default voices (ElevenLabs premade).
    static let voices: [(id: String, name: String)] = [
        ("EXAVITQu4vr4xnSDxMaL", "Sarah · warm"),
        ("nPczCjzI2devNBz1zQrb", "Brian · calm"),
        ("JBFqnCBsd6RMkjVDRZzb", "George · storyteller"),
        ("21m00Tcm4TlvDq8ikWAM", "Rachel · clear"),
    ]
    var voiceID: String {
        get { UserDefaults.standard.string(forKey: "cloudVoiceID") ?? Self.voices[0].id }
        set { UserDefaults.standard.set(newValue, forKey: "cloudVoiceID") }
    }
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "cloudVoiceOn") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "cloudVoiceOn") }
    }

    private lazy var key: String? = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Notch/voice.key")
        let k = (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (k?.isEmpty ?? true) ? nil : k
    }()
    var available: Bool { enabled && key != nil && !failingUntil.map { $0 > Date() }.unwrapOr(false) }
    private var failingUntil: Date?
    private var cache: [String: VoiceClip] = [:]
    private var cacheOrder: [String] = []

    func clip(_ text: String) async -> VoiceClip? {
        guard let key, enabled else { return nil }
        let cacheKey = voiceID + "|" + text
        if let c = cache[cacheKey] { return c }
        var req = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(voiceID)/with-timestamps?output_format=mp3_44100_128")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue(key, forHTTPHeaderField: "xi-api-key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "text": text,
            "model_id": "eleven_flash_v2_5",
            "voice_settings": ["stability": 0.45, "similarity_boost": 0.8, "style": 0.15, "use_speaker_boost": true, "speed": 1.04],
        ])
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let j = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let b64 = j["audio_base64"] as? String, let audio = Data(base64Encoded: b64) else {
                if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" {
                    print("VOICE http \((resp as? HTTPURLResponse)?.statusCode ?? 0): \(String(data: data.prefix(200), encoding: .utf8) ?? "")")
                }
                failingUntil = Date().addingTimeInterval(120)      // fall back for a while, then retry
                return nil
            }
            let clip = VoiceClip(audio: audio, words: Self.words(in: text, alignment: j["alignment"] as? [String: Any]))
            cache[cacheKey] = clip; cacheOrder.append(cacheKey)
            if cacheOrder.count > 40 { cache.removeValue(forKey: cacheOrder.removeFirst()) }
            return clip
        } catch {
            failingUntil = Date().addingTimeInterval(60)
            return nil
        }
    }

    /// Word start times from ElevenLabs' character alignment.
    static func words(in text: String, alignment: [String: Any]?) -> [(range: NSRange, start: Double)] {
        let ns = text as NSString
        var out: [(NSRange, Double)] = []
        let starts = alignment?["character_start_times_seconds"] as? [Double] ?? []
        let chars = alignment?["characters"] as? [String] ?? []
        // Walk the text's words; map each word's first character to the aligned character index.
        var charIdx = 0, utf16Pos = 0
        let regex = try? NSRegularExpression(pattern: "\\S+")
        for m in regex?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? [] {
            // advance the alignment pointer to this word's first character
            while utf16Pos < m.range.location && charIdx < chars.count {
                utf16Pos += (chars[charIdx] as NSString).length
                charIdx += 1
            }
            let t = charIdx < starts.count ? starts[charIdx] : (out.last?.1 ?? 0) + 0.3
            out.append((m.range, t))
        }
        return out
    }
}

private extension Optional where Wrapped == Bool {
    func unwrapOr(_ d: Bool) -> Bool { self ?? d }
}
