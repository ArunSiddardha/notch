//
//  ScreenText.swift
//  On-device text recognition (Apple Vision) on the screenshot, so Claude
//  gets the exact pixel box of every line of text. Marks on text (terminal
//  lines, values, menu items) then land exactly, instead of being guessed
//  from the image. Nothing leaves the Mac except the text list itself, which
//  goes with the screenshot the user already agreed to share.
//

import AppKit
import Vision

enum ScreenText {
    /// "Text on screen" block: one line per recognised text, `"text" @ x,y,w,h` in image pixels (top-left origin).
    /// The same, read from a sharper picture; the boxes are given in the smaller picture's pixels (scale = small / sharp).
    static func lines(inSharp d: Data, scale: Double, maxLines: Int = 160) async -> String? {
        guard let t = await lines(in: d, maxLines: maxLines) else { return nil }
        guard abs(scale - 1) > 0.01 else { return t }
        return t.split(separator: "\n", omittingEmptySubsequences: false).map { l -> String in
            guard let m = l.firstMatch(of: #/ @ (-?\d+),(-?\d+),(\d+),(\d+)$/#) else { return String(l) }
            let v = [m.output.1, m.output.2, m.output.3, m.output.4].map { String(Int(((Double($0) ?? 0) * scale).rounded())) }
            return l[..<m.range.lowerBound] + " @ " + v.joined(separator: ",")
        }.joined(separator: "\n")
    }

    static func lines(in imageData: Data, maxLines: Int = 160) async -> String? {
        // in a throwaway helper process, so the ~300 MB the text model uses never stays in Notch (OCRHelper.swift)
        if !inProcess, let out = await viaHelper(imageData, maxLines: maxLines) { return out.isEmpty ? nil : out }
        return await linesInProcess(in: imageData, maxLines: maxLines)
    }

    static func linesInProcess(in imageData: Data, maxLines: Int = 160) async -> String? {
        guard let rep = NSBitmapImageRep(data: imageData), let cg = rep.cgImage else { return nil }
        let t0 = Date()
        defer { if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("TIMING ocr \(String(format: "%.2f", Date().timeIntervalSince(t0)))s") } }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        // never hold an ask for more than 1.5 s: the first load of the recognition model can take far longer
        let once = ResumeOnce()
        return await withCheckedContinuation { cont in
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
                if once.claim() {
                    if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("TIMING ocr skipped (still loading after 1.5 s)") }
                    cont.resume(returning: nil)
                }
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let req = VNRecognizeTextRequest()
                req.recognitionLevel = .accurate
                req.usesLanguageCorrection = false
                let handler = VNImageRequestHandler(cgImage: cg, options: [:])
                guard (try? handler.perform([req])) != nil, let obs = req.results, !obs.isEmpty else {
                    if once.claim() { cont.resume(returning: nil) }; return
                }
                // Reading order: top to bottom, then left to right.
                let items: [(String, CGRect)] = obs.compactMap { o in
                    guard let t = o.topCandidates(1).first?.string.trimmingCharacters(in: .whitespaces), !t.isEmpty else { return nil }
                    let b = o.boundingBox
                    return (t, CGRect(x: b.minX * w, y: (1 - b.maxY) * h, width: b.width * w, height: b.height * h))
                }
                .sorted { abs($0.1.minY - $1.1.minY) > 6 ? $0.1.minY < $1.1.minY : $0.1.minX < $1.1.minX }
                let out = items.prefix(maxLines).map { t, r in
                    let text = t.count > 90 ? String(t.prefix(87)) + "…" : t
                    return "\"\(text.replacingOccurrences(of: "\"", with: "'"))\" @ \(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))"
                }
                let more = items.count > maxLines ? "\n(+\(items.count - maxLines) more lines not listed)" : ""
                if once.claim() {
                    cont.resume(returning: "Text on screen (exact pixel boxes x,y,width,height from on-device text recognition):\n"
                                + out.joined(separator: "\n") + more)
                }
            }
        }
    }

    /// Load the recognition model once, quietly, at launch, so the first real ask doesn't wait for it.
    static func warmUp() {
        if !inProcess { primeHelper(); return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
            let size = NSSize(width: 160, height: 40)
            let img = NSImage(size: size, flipped: false) { r in
                NSColor.white.setFill(); r.fill()
                ("Notch" as NSString).draw(at: NSPoint(x: 10, y: 8), withAttributes: [.font: NSFont.systemFont(ofSize: 20)])
                return true
            }
            guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            let req = VNRecognizeTextRequest(); req.recognitionLevel = .accurate
            let t0 = Date()
            try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])
            if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("TIMING ocr warm-up \(String(format: "%.2f", Date().timeIntervalSince(t0)))s") }
        }
    }
}

/// Lets exactly one of two racing paths resume a continuation.
final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock(); private var done = false
    func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
}
