//
//  OCRHelper.swift
//  Text recognition in a short-lived helper process. Apple's accurate text model takes ~300 MB while it reads and
//  keeps ~50-90 MB afterwards (more for big images). Notch runs it as `Notch --ocr <maxLines>`: its own binary, a
//  separate process that reads the screenshot from stdin, prints the text block and exits, so Notch's own memory
//  never grows from screen questions. Our own design.
//

import AppKit
import Vision

/// At most one OCR helper runs at a time (N46): later questions skip screen text instead of stacking helpers.
nonisolated final class HelperGate: @unchecked Sendable {
    static let shared = HelperGate()
    private let lock = NSLock()
    private var running = 0
    /// true = you may start a helper (and must call leave() when it ends); false = one is still busy
    func tryEnter() -> Bool { lock.lock(); defer { lock.unlock() }; if running > 0 { return false }; running += 1; return true }
    func leave() { lock.lock(); running = max(0, running - 1); lock.unlock() }
}

extension ScreenText {
    /// Read inside Notch instead (debugging): NOTCH_OCR_INPROCESS=1.
    static var inProcess: Bool { ProcessInfo.processInfo.environment["NOTCH_OCR_INPROCESS"] == "1" }

    /// Ask the helper; nil means "couldn't run it" (the caller then reads in-process), "" means "too slow, skip".
    static func viaHelper(_ data: Data, maxLines: Int, cap: Double = 1.5) async -> String? {
        guard let exe = Bundle.main.executablePath else { return nil }
        let t0 = Date()
        let once = ResumeOnce()
        let log = ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1"
        guard HelperGate.shared.tryEnter() else {
            if log { print("TIMING ocr skipped (a helper is still busy, e.g. building macOS's model cache)") }
            return ""
        }
        return await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = ["--ocr", String(maxLines)]
            let i = Pipe(), o = Pipe()
            p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
            DispatchQueue.global().asyncAfter(deadline: .now() + cap) {
                if once.claim() {
                    // the helper keeps going in the background (it may be building macOS's model cache); we just stop waiting
                    if log { print("TIMING ocr helper not waited for (over \(cap) s)") }
                    cont.resume(returning: "")
                }
            }
            DispatchQueue.global(qos: .userInitiated).async {
                do { try p.run() } catch { HelperGate.shared.leave(); if once.claim() { cont.resume(returning: nil) }; return }
                i.fileHandleForWriting.write(data)
                try? i.fileHandleForWriting.close()
                let out = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)   // read before waiting
                p.waitUntilExit()
                HelperGate.shared.leave()
                if log { print("TIMING ocr helper \(String(format: "%.2f", Date().timeIntervalSince(t0)))s") }
                if once.claim() { cont.resume(returning: p.terminationStatus == 0 ? out : nil) }
            }
        }
    }

    /// The helper side, started before any app code. Synchronous on the main thread (Vision may need it), with no
    /// time cap: the first run after an install builds macOS's model cache and must be allowed to finish.
    static func runHelper() -> Never {
        // Watchdog: Apple's text recognition can deadlock on an internal lock (seen 3 Dec: 42 helpers stuck for
        // hours, 1.6 GB). A helper never outlives its Notch, and never runs longer than 120 s (cache build included).
        let parent = getppid(), born = Date()
        Thread.detachNewThread {
            while true {
                sleep(2)
                if getppid() != parent || Date().timeIntervalSince(born) > 120 { exit(3) }
            }
        }
        let data = FileHandle.standardInput.readDataToEndOfFile()
        if CommandLine.arguments.contains("--ocr-words") {
            FileHandle.standardOutput.write(recognizeWords(data) ?? Data())
            exit(0)
        }
        let maxLines = Int(CommandLine.arguments.last ?? "") ?? 160
        FileHandle.standardOutput.write(Data((recognize(data, maxLines: maxLines) ?? "").utf8))
        exit(0)
    }

    /// Lines with each word's box, in image pixels from the top-left, as JSON (for TextClick). Same settings as
    /// notch-click-bench's ocr.swift: accurate level, words split on spaces, boxes from boundingBox(for:).
    static func recognizeWords(_ imageData: Data) -> Data? {
        guard let rep = NSBitmapImageRep(data: imageData), let cg = rep.cgImage else { return nil }
        let w = Double(cg.width), h = Double(cg.height)
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true          // as in the tested run (ocr_raw.json lang_correction: true)
        guard (try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])) != nil, let obs = req.results else { return nil }
        func px(_ r: CGRect) -> [Double] { [Double(r.minX) * w, (1 - Double(r.maxY)) * h, Double(r.width) * w, Double(r.height) * h] }
        var lines: [[String: Any]] = []
        for o in obs {
            guard let cand = o.topCandidates(1).first else { continue }
            let s = cand.string
            var words: [[String: Any]] = []
            var idx = s.startIndex
            while idx < s.endIndex {
                while idx < s.endIndex && s[idx] == " " { idx = s.index(after: idx) }
                if idx >= s.endIndex { break }
                var e = idx
                while e < s.endIndex && s[e] != " " { e = s.index(after: e) }
                if let box = try? cand.boundingBox(for: idx..<e) { words.append(["t": String(s[idx..<e]), "box": px(box.boundingBox)]) }
                idx = e
            }
            lines.append(["text": s, "box": px(o.boundingBox), "words": words])
        }
        return try? JSONSerialization.data(withJSONObject: lines)
    }

    /// Ask the helper for word boxes; nil = couldn't run or too slow.
    static func wordsViaHelper(_ data: Data, cap: Double = 2.0) async -> [TextClick.Line]? {
        guard let exe = Bundle.main.executablePath, HelperGate.shared.tryEnter() else { return nil }
        let once = ResumeOnce()
        let out: Data? = await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = ["--ocr", "--ocr-words"]
            let i = Pipe(), o = Pipe()
            p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
            DispatchQueue.global().asyncAfter(deadline: .now() + cap) { if once.claim() { cont.resume(returning: nil) } }
            DispatchQueue.global(qos: .userInitiated).async {
                do { try p.run() } catch { HelperGate.shared.leave(); if once.claim() { cont.resume(returning: nil) }; return }
                i.fileHandleForWriting.write(data)
                try? i.fileHandleForWriting.close()
                let d = o.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                HelperGate.shared.leave()
                if once.claim() { cont.resume(returning: p.terminationStatus == 0 ? d : nil) }
            }
        }
        guard let out, let arr = try? JSONSerialization.jsonObject(with: out) as? [[String: Any]] else { return nil }
        func rect(_ a: Any?) -> CGRect? { guard let v = a as? [Double], v.count == 4 else { return nil }; return CGRect(x: v[0], y: v[1], width: v[2], height: v[3]) }
        return arr.compactMap { l in
            guard let t = l["text"] as? String, let b = rect(l["box"]) else { return nil }
            let ws = (l["words"] as? [[String: Any]] ?? []).compactMap { w -> TextClick.Word? in
                guard let s = w["t"] as? String, let r = rect(w["box"]) else { return nil }
                return TextClick.Word(t: s, box: r)
            }
            return TextClick.Line(text: t, box: b, words: ws)
        }
    }

    /// The recognition itself, synchronous.
    static func recognize(_ imageData: Data, maxLines: Int) -> String? {
        guard let rep = NSBitmapImageRep(data: imageData), let cg = rep.cgImage else { return nil }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        guard (try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])) != nil,
              let obs = req.results, !obs.isEmpty else { return nil }
        let items: [(String, CGRect)] = obs.compactMap { o in
            guard let t = o.topCandidates(1).first?.string.trimmingCharacters(in: .whitespaces), !t.isEmpty else { return nil }
            let b = o.boundingBox
            return (t, CGRect(x: b.minX * w, y: (1 - b.maxY) * h, width: b.width * w, height: b.height * h))
        }
        .sorted { abs($0.1.minY - $1.1.minY) > 6 ? $0.1.minY < $1.1.minY : $0.1.minX < $1.1.minX }
        let out = items.prefix(maxLines).map { t, r -> String in
            let text = t.count > 90 ? String(t.prefix(87)) + "…" : t
            let clean = text.replacingOccurrences(of: "\"", with: "'")
            return "\"\(clean)\" @ \(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))"
        }
        let more = items.count > maxLines ? "\n(+\(items.count - maxLines) more lines not listed)" : ""
        return "Text on screen (exact pixel boxes x,y,width,height from on-device text recognition):\n" + out.joined(separator: "\n") + more
    }

    /// At launch: build macOS's model cache in a throwaway helper, so nothing stays in Notch's memory.
    static func primeHelper() {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
            guard let exe = Bundle.main.executablePath else { return }
            let img = NSImage(size: NSSize(width: 160, height: 40), flipped: false) { r in
                NSColor.white.setFill(); r.fill()
                ("Notch" as NSString).draw(at: NSPoint(x: 10, y: 8), withAttributes: [.font: NSFont.systemFont(ofSize: 20)])
                return true
            }
            guard let tiff = img.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
            guard HelperGate.shared.tryEnter() else { return }
            defer { HelperGate.shared.leave() }
            let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = ["--ocr", "1"]
            let i = Pipe(); p.standardInput = i; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return }
            i.fileHandleForWriting.write(png); try? i.fileHandleForWriting.close()
            p.waitUntilExit()
        }
    }
}
