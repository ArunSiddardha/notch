//
//  LiveMarks.swift
//  Marks point at things, not at places on the glass. Claude answers about a picture taken a few seconds ago; by the
//  time a mark is drawn the user may have scrolled, moved the window or gone to another page. So Notch keeps that
//  picture, and right before drawing a mark (and while it is up) finds the same patch of screen on the live screen:
//    found, same place  -> draw it
//    found, moved       -> draw it where the thing is now
//    not there any more -> don't draw it; it comes back if the user scrolls back
//  Plain image matching (normalized correlation, Accelerate), all on the Mac: no model, nothing stored, nothing sent.
//  Our own design.
//

import Accelerate
import AppKit
import ScreenCaptureKit

/// A grey picture, 0-255 per pixel, top-left origin, with a quarter-size copy for the first search.
nonisolated final class GrayImage: @unchecked Sendable {
    let w: Int, h: Int
    let px: [Float]
    private let small: Bool          // the quarter-size copy (searched everywhere, so it gets lookup tables)
    private(set) lazy var quarter: GrayImage? = w >= 80 && h >= 80 ? shrunk(4) : nil
    private lazy var sums: (s: [Double], q: [Double]) = integrals()
    private let lock = NSLock()

    init(w: Int, h: Int, px: [Float], small: Bool = false) { self.w = w; self.h = h; self.px = px; self.small = small }

    convenience init?(_ cg: CGImage, width: Int) {
        let w = width, h = Int((Double(cg.height) * Double(width) / Double(cg.width)).rounded())
        guard w > 0, h > 0 else { return nil }
        var b = [UInt8](repeating: 0, count: w * h)
        let ok = b.withUnsafeMutableBytes { p -> Bool in
            guard let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            c.interpolationQuality = .medium
            c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h)); return true
        }
        guard ok else { return nil }
        // A light 3x3 blur: the same text drawn half a pixel lower then still looks the same.
        var soft = [UInt8](repeating: 0, count: w * h)
        b.withUnsafeMutableBytes { i in soft.withUnsafeMutableBytes { o in
            var src = vImage_Buffer(data: i.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
            var dst = vImage_Buffer(data: o.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
            _ = vImageBoxConvolve_Planar8(&src, &dst, nil, 0, 0, 3, 3, 0, vImage_Flags(kvImageEdgeExtend))
        } }
        var f = [Float](repeating: 0, count: w * h)
        vDSP_vfltu8(soft, 1, &f, 1, vDSP_Length(w * h))
        self.init(w: w, h: h, px: f)
    }

    /// Built once, safely, before several searches use it.
    /// The same picture? (compares the quarter-size copies: about a millisecond)
    func same(as o: GrayImage) -> Bool {
        let (a, b) = lock.withLock { (quarter?.px, o.quarter?.px) }
        guard let a, let b, a.count == b.count else { return false }
        var d = [Float](repeating: 0, count: a.count), m: Float = 0
        vDSP_vsub(a, 1, b, 1, &d, 1, vDSP_Length(a.count)); vDSP_svesq(d, 1, &m, vDSP_Length(a.count))
        return m / Float(a.count) < 0.15
    }
    func prepare() { lock.withLock { if let q = quarter { _ = q.sums } } }

    private func shrunk(_ k: Int) -> GrayImage {
        let nw = w / k, nh = h / k
        var o = [Float](repeating: 0, count: nw * nh)
        let filter = [Float](repeating: 1 / Float(k), count: k)
        var row = [Float](repeating: 0, count: nw)
        px.withUnsafeBufferPointer { p in
            for y in 0..<nh {
                for j in 0..<k {
                    vDSP_desamp(p.baseAddress! + (y * k + j) * w, vDSP_Stride(k), filter, &row, vDSP_Length(nw), vDSP_Length(k))
                    for x in 0..<nw { o[y * nw + x] += row[x] / Float(k) }
                }
            }
        }
        return GrayImage(w: nw, h: nh, px: o, small: true)
    }

    private func integrals() -> ([Double], [Double]) {
        var s = [Double](repeating: 0, count: (w + 1) * (h + 1)), q = s
        for y in 0..<h {
            var a = 0.0, b = 0.0
            for x in 0..<w {
                let v = Double(px[y * w + x]); a += v; b += v * v
                s[(y + 1) * (w + 1) + x + 1] = s[y * (w + 1) + x + 1] + a
                q[(y + 1) * (w + 1) + x + 1] = q[y * (w + 1) + x + 1] + b
            }
        }
        return (s, q)
    }
    /// mean and spread (standard deviation x sqrt n) of a window
    private func stats(_ x: Int, _ y: Int, _ pw: Int, _ ph: Int) -> (mean: Double, norm: Double) {
        if !small {                                      // full size: only a few windows are ever asked for, no tables
            var s = 0.0, q = 0.0
            px.withUnsafeBufferPointer { p in
                for j in 0..<ph {
                    var a: Float = 0, b: Float = 0; let r = p.baseAddress! + (y + j) * w + x
                    vDSP_sve(r, 1, &a, vDSP_Length(pw)); vDSP_svesq(r, 1, &b, vDSP_Length(pw)); s += Double(a); q += Double(b)
                }
            }
            let n = Double(pw * ph); return (s / n, max(0, q - s * s / n).squareRoot())
        }
        let W = w + 1, a = y * W + x, b = a + pw, c = (y + ph) * W + x, d = c + pw, n = Double(pw * ph)
        let s = sums.s[d] - sums.s[b] - sums.s[c] + sums.s[a], q = sums.q[d] - sums.q[b] - sums.q[c] + sums.q[a]
        return (s / n, max(0, q - s * s / n).squareRoot())
    }

    /// likeness() of the patch at every position, row by row. Raw memory and four workers: a few milliseconds.
    func everywhere(_ p: Patch) -> [Float] {
        let rows = h - p.h + 1, cols = w - p.w + 1, W = w + 1, n = Double(p.w * p.h), w = self.w
        var out = [Float](repeating: -1, count: rows * cols)
        let (S, Q) = sums
        px.withUnsafeBufferPointer { ip in p.px.withUnsafeBufferPointer { pp in S.withUnsafeBufferPointer { sp in Q.withUnsafeBufferPointer { qp in
            out.withUnsafeMutableBufferPointer { op in
                nonisolated(unsafe) let i = ip.baseAddress!, k = pp.baseAddress!, s = sp.baseAddress!, q = qp.baseAddress!, o = op.baseAddress!
                let (pw, ph, pn) = (p.w, p.h, p.norm)
                DispatchQueue.concurrentPerform(iterations: 4) { t in
                    for y in stride(from: t, to: rows, by: 4) { for x in 0..<cols {
                        let a = y * W + x, b = a + pw, c = (y + ph) * W + x, d = c + pw
                        let sum = s[d] - s[b] - s[c] + s[a], sq = q[d] - q[b] - q[c] + q[a]
                        let v = max(0, sq - sum * sum / n).squareRoot()
                        if v < pn * 0.7 || v > pn * 1.4 || v <= 1 { continue }     // far more or less contrast: not the same thing
                        var total: Float = 0, r: Float = 0
                        for j in 0..<ph { vDSP_dotpr(i + (y + j) * w + x, 1, k + j * pw, 1, &r, vDSP_Length(pw)); total += r }
                        o[y * cols + x] = Float(Double(total) / (v * pn))
                    } }
                }
            }
        } } } }
        return out
    }

    struct Patch { let x: Int, y: Int, w: Int, h: Int, px: [Float], norm: Double }
    func patch(_ x: Int, _ y: Int, _ pw: Int, _ ph: Int) -> Patch {
        var o = [Float](); o.reserveCapacity(pw * ph)
        for j in 0..<ph { o += px[((y + j) * w + x)..<((y + j) * w + x + pw)] }
        let st = stats(x, y, pw, ph); var m = Float(-st.mean)
        vDSP_vsadd(o, 1, &m, &o, 1, vDSP_Length(o.count))
        return Patch(x: x, y: y, w: pw, h: ph, px: o, norm: st.norm)
    }
    /// -1...1: how alike the patch and the window at (x, y) are, whatever the brightness.
    func likeness(_ p: Patch, at x: Int, _ y: Int) -> Double {
        guard x >= 0, y >= 0, x + p.w <= w, y + p.h <= h else { return -1 }
        let n = stats(x, y, p.w, p.h).norm
        guard n > 1, p.norm > 1 else { return -1 }
        var total = 0.0
        px.withUnsafeBufferPointer { a in
            p.px.withUnsafeBufferPointer { b in
                for j in 0..<p.h {
                    var d: Float = 0
                    vDSP_dotpr(a.baseAddress! + (y + j) * w + x, 1, b.baseAddress! + j * p.w, 1, &d, vDSP_Length(p.w))
                    total += Double(d)
                }
            }
        }
        return total / (n * p.norm)
    }
}

nonisolated enum PatchFinder {
    enum Found: Equatable { case at(dx: Int, dy: Int), gone, plain }     // plain = nothing there to recognise (blank area)

    /// Where the things in `r` (pixels of `old`) are in `new`. `hint` = how far the user scrolled since, if known.
    /// First with some of what is around it (tells lookalikes apart); if that fails, the thing alone, which must then
    /// beat everything else on the screen clearly (its surroundings may be off screen or under a header).
    static func find(_ r: CGRect, old: GrayImage, new: GrayImage, hint: (Int, Int) = (0, 0), tries: [(Int, Int)] = []) -> Found {
        guard old.w == new.w, old.h == new.h else { return .gone }
        // Everything on a page moves together: where the last mark was found is nearly always right for this one.
        if !tries.isEmpty {
            let pw = Int(min(420, max(200, r.width + 48))), ph = Int(min(140, max(56, r.height + 28)))
            let x = max(0, min(old.w - pw, Int(r.midX) - pw / 2)), y = max(0, min(old.h - ph, Int(r.midY) - ph / 2))
            let p = old.patch(x, y, pw, ph)
            if p.norm / Double(pw * ph).squareRoot() > 5 {
                for (tx, ty) in tries where new.likeness(p, at: x + tx, y + ty) >= 0.96 { return .at(dx: tx, dy: ty) }
            }
        }
        let f = search(CGSize(width: min(420, max(200, r.width + 48)), height: min(140, max(56, r.height + 28))), r, old, new, hint, tries, atLeast: wide)
        guard f == .gone else { return f }
        let t = search(CGSize(width: min(420, max(64, r.width + 6)), height: min(140, max(24, r.height + 4))), r, old, new, hint, tries, atLeast: tight)
        return t == .plain ? .gone : t
    }
    private static func dev(_ k: String, _ d: Double) -> Double { ProcessInfo.processInfo.environment[k].flatMap(Double.init) ?? d }
    static let clear = dev("NOTCH_LM_CLEAR", 0.80), lead = dev("NOTCH_LM_LEAD", 0.12)
    static let wide = dev("NOTCH_LM_WIDE", 0.96), tight = dev("NOTCH_LM_TIGHT", 2)

    private static func search(_ size: CGSize, _ r: CGRect, _ old: GrayImage, _ new: GrayImage, _ hint: (Int, Int), _ tries: [(Int, Int)], atLeast: Double) -> Found {
        // a patch big enough to be unique, small enough to stay on screen
        let pw = min(old.w, Int(size.width)), ph = min(old.h, Int(size.height))
        let x = max(0, min(old.w - pw, Int(r.midX) - pw / 2)), y = max(0, min(old.h - ph, Int(r.midY) - ph / 2))
        let p = old.patch(x, y, pw, ph)
        guard p.norm / Double(pw * ph).squareRoot() > 5 else { return .plain }
        // Quick answers: nothing moved, or it moved exactly as far as the user scrolled.
        for (hx, hy) in [(0, 0), hint] where new.likeness(p, at: x + hx, y + hy) >= 0.96 { return .at(dx: hx, dy: hy) }
        guard let oq = old.quarter, let nq = new.quarter else { return .gone }
        let t0 = Date()
        let q = oq.patch(x / 4, y / 4, min(pw / 4, oq.w - x / 4), min(ph / 4, oq.h - y / 4))
        // Everywhere on a quarter-size picture then the best few at full size.
        let rows = nq.h - q.h + 1, cols = nq.w - q.w + 1
        guard rows > 0, cols > 0 else { return .gone }
        var scores = nq.everywhere(q)
        var tops: [(Double, Int, Int)] = []
        func refine(_ cx: Int, _ cy: Int, _ by: Int) {
            var best = (-1.0, 0, 0)
            for yy in (cy - by)...(cy + by) { for xx in (cx - by)...(cx + by) {
                let s = new.likeness(p, at: xx, yy); if s > best.0 { best = (s, xx, yy) }
            } }
            if !tops.contains(where: { $0.1 == best.1 && $0.2 == best.2 }) { tops.append(best) }
        }
        for (gx, gy) in [hint] + tries { refine(x + gx, y + gy, 3) }          // where it probably went
        for _ in 0..<8 {
            var v: Float = 0; var i: vDSP_Length = 0
            vDSP_maxvi(scores, 1, &v, &i, vDSP_Length(scores.count))
            guard v > 0.5 else { break }
            let cy = Int(i) / cols, cx = Int(i) % cols
            refine(cx * 4, cy * 4, 5)
            for yy in max(0, cy - 3)...min(rows - 1, cy + 3) { for xx in max(0, cx - 3)...min(cols - 1, cx + 3) { scores[yy * cols + xx] = -1 } }
        }
        if ProcessInfo.processInfo.environment["NOTCH_LM_DEBUG"] != nil {
            print("LM patch \(pw)x\(ph) at \(x),\(y) hint \(hint) still \(String(format: "%.3f", new.likeness(p, at: x, y))) byhint \(String(format: "%.3f", new.likeness(p, at: x + hint.0, y + hint.1))) best \(tops.map { "\(String(format: "%.3f", $0.0))@\($0.1 - x),\($0.2 - y)" }.prefix(4)) coarse \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        }
        guard let top = tops.map(\.0).max(), top >= clear else { return .gone }
        let win = tops.max { $0.0 < $1.0 }!
        let rival = tops.filter { abs($0.1 - win.1) > 12 || abs($0.2 - win.2) > 12 }.map(\.0).max() ?? 0
        // A near-perfect match counts. A good one counts only if nothing else on the screen comes close.
        if top < atLeast, top - rival < lead { return .gone }
        // Things that look the same (rows of a list): the one nearest to where scrolling should have put it.
        let pick = tops.filter { $0.0 >= top - 0.03 }.min { a, b in
            func d(_ t: (Double, Int, Int)) -> Int { abs(t.1 - x - hint.0) + abs(t.2 - y - hint.1) }
            return d(a) < d(b)
        }!
        // Two that look alike: only believe the one where the scrolling, or the marks beside it, say it should be.
        if top - rival < 0.05 {
            let near = ([hint] + tries).contains { ($0.0 != 0 || $0.1 != 0) && abs(pick.1 - x - $0.0) <= 40 && abs(pick.2 - y - $0.1) <= 40 }
            guard near else { return .gone }
        }
        return .at(dx: pick.1 - x, dy: pick.2 - y)
    }
}

@MainActor
final class LiveMarks {
    static let shared = LiveMarks()

    /// The picture Claude was shown, kept in memory only for as long as its marks may need it.
    final class Reference {
        let display: CGRect, scrolled: CGPoint
        private var jpeg: Data?
        private var decoded: GrayImage?
        init(jpeg: Data, display: CGRect, scrolled: CGPoint) { self.jpeg = jpeg; self.display = display; self.scrolled = scrolled }
        func image() async -> GrayImage? {
            if let decoded { return decoded }
            guard let j = jpeg else { return nil }
            let width = LiveMarks.width(of: display)
            let g = await Task.detached { () -> GrayImage? in
                guard let cg = NSBitmapImageRep(data: j)?.cgImage, let g = GrayImage(cg, width: width) else { return nil }
                g.prepare(); return g
            }.value
            decoded = g; jpeg = nil
            return g
        }
    }
    /// One pixel per point on every monitor, wide, tall or turned on its side.
    nonisolated static func width(of display: CGRect) -> Int { Int(display.width.rounded()) }
    nonisolated static let testWidth = 1600

    /// Every scroll the user made, added up (points). A reference remembers the total when it was taken.
    private(set) var scrolled = CGPoint.zero
    /// A monitor was added, removed or rearranged: nothing remembered about the old layout holds.
    func displaysChanged() { lastFound = nil }

    /// The monitor most of the app's front window is on (AppKit frame), and that window in its points, top-left origin.
    static func screen(ofFrontWindowOf pid: pid_t) -> (screen: NSScreen, window: CGRect, number: Int)? {
        guard let (w, number) = frontWindowAndNumber(of: pid), let main = NSScreen.screens.first else { return nil }
        let best = NSScreen.screens.map { s -> (NSScreen, CGRect, CGFloat) in
            let f = CGRect(x: s.frame.minX, y: main.frame.height - s.frame.maxY, width: s.frame.width, height: s.frame.height)   // top-left origin
            let i = f.intersection(w); return (s, f, i.isNull ? 0 : i.width * i.height)
        }.max { $0.2 < $1.2 }
        guard let (s, f, area) = best, area > 0 else { return nil }
        return (s, w.offsetBy(dx: -f.minX, dy: -f.minY), number)
    }
    /// The app's front window on the whole desktop (top-left origin, as mouse events use).
    static func frontWindow(of pid: pid_t) -> CGRect? { frontWindowAndNumber(of: pid)?.0 }
    private static func frontWindowAndNumber(of pid: pid_t) -> (CGRect, Int)? {
        let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in l where (w[kCGWindowOwnerPID as String] as? pid_t) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let d = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: d), r.width > 150, r.height > 120 else { continue }
            return (r, w[kCGWindowNumber as String] as? Int ?? 0)
        }
        return nil
    }

    func noteScroll(dx: CGFloat, dy: CGFloat) { scrolled.x += dx; scrolled.y += dy }

    private var lastFound: (Int, Int)?

    enum Place { case shift(CGSize), gone, unknown }

    /// How far the thing in `rect` (points on that display) has moved since the picture was taken.
    func locate(_ rect: CGRect, since ref: Reference, on now: GrayImage) async -> Place {
        guard let old = await ref.image() else { return .unknown }
        let k = CGFloat(Self.width(of: ref.display)) / ref.display.width
        let byScroll = CGSize(width: scrolled.x - ref.scrolled.x, height: scrolled.y - ref.scrolled.y)
        let r = CGRect(x: rect.minX * k, y: rect.minY * k, width: rect.width * k, height: rect.height * k)
        let hint = (Int((byScroll.width * k).rounded()), Int((byScroll.height * k).rounded()))
        let tries = lastFound.map { [$0] } ?? []
        switch await Task.detached(operation: { PatchFinder.find(r, old: old, new: now, hint: hint, tries: tries) }).value {
        case .at(let dx, let dy): lastFound = (dx, dy); return .shift(CGSize(width: CGFloat(dx) / k, height: CGFloat(dy) / k))
        case .gone: return .gone
        case .plain: return .shift(byScroll)            // blank there: trust the scrolling
        }
    }

    /// The screen right now, without Notch's own drawings and without private apps (same rules as the picture Claude gets).
    func grab(_ display: CGRect) async -> GrayImage? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return nil }
        let id = NSScreen.screens.first { $0.frame == display }?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        guard let d = content.displays.first(where: { $0.displayID == id }) else { return nil }
        let hide = content.windows.filter { w in
            let b = w.owningApplication?.bundleIdentifier
            return b == Bundle.main.bundleIdentifier || b.map { Privacy.privateBundleIDs.contains($0) } ?? false
        }
        let cfg = SCStreamConfiguration()
        let width = Self.width(of: display)
        cfg.width = width; cfg.height = Int(display.height.rounded()); cfg.showsCursor = false
        guard let cg = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: d, excludingWindows: hide), configuration: cfg) else { return nil }
        return await Task.detached { let g = GrayImage(cg, width: width); g?.prepare(); return g }.value
    }

    /// Two looks at the same screen: did a real part of it change?
    /// Only inside `area` (points on that monitor): a video or a clock in another window doesn't count.
    static func differ(_ a: GrayImage, _ b: GrayImage, in area: CGRect) async -> Bool {
        await Task.detached {
            guard let p = a.quarter, let q = b.quarter, p.px.count == q.px.count else { return true }
            let x0 = max(0, Int(area.minX / 4)), x1 = min(p.w, Int(area.maxX / 4)), y0 = max(0, Int(area.minY / 4)), y1 = min(p.h, Int(area.maxY / 4))
            guard x1 > x0, y1 > y0 else { return true }
            var n = 0
            for y in y0..<y1 { for x in x0..<x1 where abs(p.px[y * p.w + x] - q.px[y * p.w + x]) > 12 { n += 1 } }
            return n > (x1 - x0) * (y1 - y0) / 50
        }.value
    }

    /// Has the screen changed since that picture? (more than a blinking cursor or a clock)
    func changed(since ref: Reference) async -> Bool {
        if abs(scrolled.x - ref.scrolled.x) + abs(scrolled.y - ref.scrolled.y) > 2 { return true }
        guard let a = await ref.image()?.quarter, let b = await grab(ref.display)?.quarter, a.px.count == b.px.count else { return false }
        return await Task.detached { zip(a.px, b.px).reduce(0) { $0 + (abs($1.0 - $1.1) > 12 ? 1 : 0) } > a.px.count / 200 }.value
    }

    // MARK: dev check (NOTCH_LIVEMARKS_TEST=<folder with cases.json and pictures>)

    static func benchmark(_ dir: String) async {
        struct C: Decodable, Sendable { let page, old, new: String; let rect: [Double]; let now: [Double]?; let hint: [Double]; let exact: Bool }
        guard let d = FileManager.default.contents(atPath: dir + "/cases.json"), let all = try? JSONDecoder().decode([C].self, from: d) else { print("LIVEMARKS bad data"); return }
        let half = ProcessInfo.processInfo.environment["NOTCH_LM_HALF"].flatMap(Int.init)      // 0 = tuning pages, 1 = scoring pages
        let names = Set(all.map { String($0.page.split(separator: " ")[0]) }).sorted()
        let cs = all.filter { c in half == nil || names.firstIndex(of: String(c.page.split(separator: " ")[0]))! % 2 == half! }
        nonisolated func img(_ f: String) -> GrayImage? {
            guard let x = FileManager.default.contents(atPath: dir + "/" + f), let cg = NSBitmapImageRep(data: x)?.cgImage, let g = GrayImage(cg, width: LiveMarks.testWidth) else { return nil }
            g.prepare(); return g
        }
        // one pair of pictures at a time per worker, so memory stays small
        let groups = Dictionary(grouping: cs.indices, by: { cs[$0].old + "|" + cs[$0].new }).values.map { Array($0) }
        var found = [[(PatchFinder.Found, Double)?]](repeating: Array(repeating: nil, count: cs.count), count: 2)
        await withTaskGroup(of: [(Int, Int, PatchFinder.Found, Double)].self) { g in
            for ix in groups { g.addTask {
                guard let o = img(cs[ix[0]].old), let w = img(cs[ix[0]].new) else { return [] }
                return ix.flatMap { i in [0, 1].map { m in
                    let c = cs[i], r = CGRect(x: c.rect[0], y: c.rect[1], width: c.rect[2], height: c.rect[3]), t = Date()
                    let f = PatchFinder.find(r, old: o, new: w, hint: m == 0 ? (Int(c.hint[0]), Int(c.hint[1])) : (0, 0))
                    return (m, i, f, Date().timeIntervalSince(t) * 1000)
                } }
            } }
            for await rs in g { for (m, i, f, t) in rs { found[m][i] = (f, t) } }
        }
        for useHint in [true, false] {
            var n = 0, right = 0, wrong = 0, missed = 0, goneN = 0, goneOK = 0, before = 0; var ms: [Double] = []; var bad: [String] = []
            for (i, c) in cs.enumerated() {
                guard let (f, t) = found[useHint ? 0 : 1][i] else { continue }
                ms.append(t)
                if let now = c.now {
                    n += 1
                    let ex = now[0] - c.rect[0], ey = now[1] - c.rect[1]
                    if abs(ex) <= 6 && abs(ey) <= 6 { before += 1 }
                    if case .at(let dx, let dy) = f {
                        if abs(Double(dx) - ex) <= 6 && abs(Double(dy) - ey) <= 6 { right += 1 } else { wrong += 1; bad.append("\(c.page) want \(Int(ex)),\(Int(ey)) got \(dx),\(dy)") }
                    } else { missed += 1 }
                } else { goneN += 1; if f == .gone || f == .plain { goneOK += 1 } else { bad.append("\(c.page) gone but found \(f)") } }
            }
            ms.sort()
            print("LIVEMARKS hint=\(useHint): still on screen \(n): right place \(right), wrong place \(wrong), not drawn \(missed); (without this feature, right \(before)) | gone from screen \(goneN): correctly not drawn \(goneOK) | median \(Int(ms[ms.count / 2])) ms, slowest \(Int(ms.last ?? 0)) ms")
            for b in bad.prefix(14) { print("  LIVEMARKS miss: \(b)") }
        }
    }
}
