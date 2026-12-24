//
//  TextClick.swift
//  "Click Sign in" when the button has no Accessibility name (most web pages): read the words on the front window
//  with Apple's on-device text recognition and click the words that match, in about 0.2-0.5 s, with no model call.
//  It only clicks when the match is clear, using the rule and thresholds measured in notch-click-bench v2
//  (method B: 96% right on the clicks it answered, tuned on separate pages from the ones it was scored on).
//  Anything unclear goes to Claude as before. The matcher below is a line-for-line port of that test's Python
//  (v1_m1.score, run_AB.best2, v1_common.ocr_candidates), so the measured accuracy carries over. Our own design.
//

import AppKit
import ScreenCaptureKit

@MainActor
enum TextClick {
    /// From notch-click-bench/v2/thresholds.json, method B: chosen on the DEV pages only.
    static let minScore = 0.85, minMargin = 0.10

    struct Word { let t: String; let box: CGRect }
    struct Line { let text: String; let box: CGRect; let words: [Word] }
    struct Cand { let text: String; let box: CGRect }

    /// nil = not handled (no permission, not allowed to look, no clear match, risky): ask Claude instead.
    static func tryClick(_ what: String, allowedToLook: Bool, allowRisky: Bool = false) async -> String? {
        guard allowedToLook, MacStep.canControlInput else { return nil }
        if !allowRisky, QuickClick.risky.contains(where: { what.lowercased().contains($0) }) { return nil }
        guard let app = PersonalContext.visibleApp(), app.bundleIdentifier != Bundle.main.bundleIdentifier,
              !Privacy.isPrivate(app) else { return nil }
        let t0 = Date()
        guard let (png, frame, pxPerPt) = await captureFrontWindow(app) else { log("TEXTCLICK no capture"); return nil }
        let t1 = Date()
        guard let lines = await ScreenText.wordsViaHelper(png) else { log("TEXTCLICK no text"); return nil }
        let cands = candidates(lines)
        let (best, second) = best2(what, cands, sep: 20 * pxPerPt)
        let ms = { (d: Date) in Int(Date().timeIntervalSince(d) * 1000) }
        guard let b = best.cand, best.score >= minScore, best.score - second >= minMargin else {
            log("TEXTCLICK no clear match for '\(what)': best '\(best.cand?.text ?? "-")' \(String(format: "%.2f", best.score)), second \(String(format: "%.2f", second)), capture \(Int(t1.timeIntervalSince(t0) * 1000)) ms, total \(ms(t0)) ms")
            return nil
        }
        if !allowRisky, QuickClick.risky.contains(where: { b.text.lowercased().contains($0) }) { return nil }
        let p = CGPoint(x: frame.minX + b.box.midX / pxPerPt, y: frame.minY + b.box.midY / pxPerPt)
        MacStep.click(at: p)
        log("TEXTCLICK '\(what)' -> '\(b.text)' score \(String(format: "%.2f", best.score)) margin \(String(format: "%.2f", best.score - second)), capture \(Int(t1.timeIntervalSince(t0) * 1000)) ms, total \(ms(t0)) ms")
        return "Clicked \(b.text)."
    }

    // MARK: capture (the front app's focused window only, at full resolution)

    static func captureFrontWindow(_ app: NSRunningApplication) async -> (Data, CGRect, CGFloat)? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return nil }
        let mine = content.windows.filter { $0.owningApplication?.processID == app.processIdentifier && $0.windowLayer == 0 && $0.frame.width > 60 && $0.frame.height > 60 }
        // the focused window by Accessibility, else the largest one
        var focus: CGRect?
        let root = AXUIElementCreateApplication(app.processIdentifier)
        var w: AnyObject?
        if AXUIElementCopyAttributeValue(root, kAXFocusedWindowAttribute as CFString, &w) == .success, let win = w {
            var pv: AnyObject?, sv: AnyObject?
            if AXUIElementCopyAttributeValue(win as! AXUIElement, kAXPositionAttribute as CFString, &pv) == .success,
               AXUIElementCopyAttributeValue(win as! AXUIElement, kAXSizeAttribute as CFString, &sv) == .success {
                var p = CGPoint.zero, s = CGSize.zero
                AXValueGetValue(pv as! AXValue, .cgPoint, &p); AXValueGetValue(sv as! AXValue, .cgSize, &s)
                focus = CGRect(origin: p, size: s)
            }
        }
        let pick = focus.flatMap { f in mine.min { abs($0.frame.minX - f.minX) + abs($0.frame.minY - f.minY) + abs($0.frame.width - f.width) < abs($1.frame.minX - f.minX) + abs($1.frame.minY - f.minY) + abs($1.frame.width - f.width) } }
            ?? mine.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        guard let win = pick else { return nil }
        let scale = NSScreen.screens.first { $0.frame.width >= win.frame.width }?.backingScaleFactor ?? 2
        let cfg = SCStreamConfiguration()
        cfg.width = Int(win.frame.width * scale); cfg.height = Int(win.frame.height * scale)
        cfg.showsCursor = false
        guard let img = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: win), configuration: cfg),
              let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else { return nil }
        return (png, win.frame, CGFloat(img.width) / win.frame.width)
    }

    // MARK: the tested matcher (port of notch-click-bench v2 Python)

    static let stop: Set<String> = Set("""
        open the a an go to click press tap show me my this that it please button menu tab page section folder file
        on of in for and with up into new select switch jump see run look at view take
        """.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))

    static func toks(_ s: String) -> [String] {
        s.lowercased().matches(of: #/[a-z0-9]+/#).map { String($0.output) }
    }

    static func content(_ cmd: String) -> [String] {
        let t = toks(cmd).filter { !stop.contains($0) }
        return t.isEmpty ? toks(cmd) : t
    }

    /// rapidfuzz fuzz.ratio: 100 * 2 * LCS / (len a + len b) (normalized Indel similarity).
    static func ratio(_ a: String, _ b: String) -> Double {
        let x = Array(a.unicodeScalars), y = Array(b.unicodeScalars)
        if x.isEmpty && y.isEmpty { return 100 }
        if x.isEmpty || y.isEmpty { return 0 }
        var prev = [Int](repeating: 0, count: y.count + 1), cur = prev
        for i in 1...x.count {
            for j in 1...y.count {
                cur[j] = x[i - 1] == y[j - 1] ? prev[j - 1] + 1 : max(prev[j], cur[j - 1])
            }
            swap(&prev, &cur)
        }
        let lcs = prev[y.count]
        return 100 * 2 * Double(lcs) / Double(x.count + y.count)
    }

    static func score(_ cmdToks: [String], _ candText: String) -> Double {
        let k = toks(candText)
        guard !k.isEmpty, !cmdToks.isEmpty else { return 0 }
        var got = 0.0
        var used = Set<Int>()
        for c in cmdToks {
            var best = 0.0, bj = -1
            for (j, w) in k.enumerated() { let r = ratio(c, w); if r > best { best = r; bj = j } }
            if best >= 80 { got += best / 100; used.insert(bj) }
        }
        let recall = got / Double(cmdToks.count)
        let precision = Double(used.count) / Double(k.count)
        return recall * (0.6 + 0.4 * precision)
    }

    static func candidates(_ lines: [Line], maxn: Int = 6) -> [Cand] {
        var out: [Cand] = []
        var seen = Set<String>()
        func union(_ bs: [CGRect]) -> CGRect { bs.dropFirst().reduce(bs[0]) { $0.union($1) } }
        for ln in lines {
            var items: [(String, CGRect)] = [(ln.text, ln.box)]
            let w = ln.words
            for i in 0..<w.count {
                for n in 1...maxn {
                    if i + n > w.count { break }
                    let seg = Array(w[i..<(i + n)])
                    items.append((seg.map(\.t).joined(separator: " "), union(seg.map(\.box))))
                }
            }
            for (t, b) in items {
                let key = "\(t)|\(Int(b.minX.rounded()))|\(Int(b.minY.rounded()))|\(Int(b.width.rounded()))|\(Int(b.height.rounded()))"
                if seen.contains(key) || toks(t).isEmpty { continue }
                seen.insert(key); out.append(Cand(text: t, box: b))
            }
        }
        return out
    }

    /// Best candidate and the best score of anything at least `sep` pixels away (centre to centre, Manhattan).
    static func best2(_ cmd: String, _ cands: [Cand], sep: CGFloat) -> (best: (score: Double, cand: Cand?), second: Double) {
        let ct = content(cmd)
        var best: (score: Double, cand: Cand?) = (0, nil)
        var second = 0.0
        func far(_ a: CGRect, _ b: CGRect) -> Bool { abs(a.midX - b.midX) + abs(a.midY - b.midY) > sep }
        for c in cands {
            let s = score(ct, c.text)
            if s > best.score + 1e-9 {
                if best.cand == nil || far(c.box, best.cand!.box) { second = best.score }
                best = (s, c)
            } else if s > second, let b = best.cand, far(c.box, b.box) {
                second = s
            }
        }
        return (best, second)
    }

    private static func log(_ s: String) { if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print(s) } }

    // MARK: dev check against the v2 test set (NOTCH_TEXTCLICK_TEST=<notch-click-bench/v2 folder>)

    /// Runs the same OCR path (the helper process) on v2's frozen TEST pages and prints accuracy, then quits.
    static func benchmark(_ dir: String) async {
        struct T: Decodable { let id: String; let page: String; let kind: String; let box: [Double] }
        guard let td = FileManager.default.contents(atPath: dir + "/targets.json"),
              let targets = try? JSONDecoder().decode([T].self, from: td),
              let cd = FileManager.default.contents(atPath: dir + "/commands.json"),
              let cmds = try? JSONSerialization.jsonObject(with: cd) as? [String: String],
              let sd = FileManager.default.contents(atPath: dir + "/split.json"),
              let split = (try? JSONSerialization.jsonObject(with: sd) as? [String: Any])?["target_split"] as? [String: String]
        else { print("TEXTCLICK-BENCH bad data"); return }
        let test = targets.filter { split[$0.id] == "test" }
        var linesByPage: [String: [Line]] = [:]
        var ocrMs: [Double] = []
        for page in Set(test.map(\.page)).sorted() {
            guard let png = FileManager.default.contents(atPath: dir + "/shots/\(page).png") else { continue }
            let t0 = Date()
            linesByPage[page] = await ScreenText.wordsViaHelper(png, cap: 30) ?? []
            ocrMs.append(Date().timeIntervalSince(t0) * 1000)
        }
        var answered = 0, correct = 0, n = 0
        var byKind: [String: (Int, Int, Int)] = [:]
        for t in test {
            guard let cmd = cmds[t.id], let lines = linesByPage[t.page] else { continue }
            n += 1
            let (best, second) = best2(cmd, candidates(lines), sep: 40)
            var k = byKind[t.kind] ?? (0, 0, 0); k.0 += 1
            if let b = best.cand, best.score >= minScore, best.score - second >= minMargin {
                answered += 1; k.1 += 1
                let x = Double(b.box.midX), y = Double(b.box.midY)
                if x >= t.box[0] - 4 && x <= t.box[0] + t.box[2] + 4 && y >= t.box[1] - 4 && y <= t.box[1] + t.box[3] + 4 { correct += 1; k.2 += 1 }
            }
            byKind[t.kind] = k
        }
        ocrMs.sort()
        print("TEXTCLICK-BENCH test commands \(n), answered \(answered), correct \(correct), precision \(answered > 0 ? String(format: "%.3f", Double(correct) / Double(answered)) : "-"), helper OCR median \(ocrMs.isEmpty ? 0 : Int(ocrMs[ocrMs.count / 2])) ms per page")
        for (k, v) in byKind.sorted(by: { $0.key < $1.key }) { print("TEXTCLICK-BENCH kind \(k): \(v.0) commands, answered \(v.1), correct \(v.2)") }
    }
}
