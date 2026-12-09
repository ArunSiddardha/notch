//
//  Freehand.swift
//  Notch's pen: strokes that swell and taper like real ink (in the spirit of perfect-freehand, MIT, written
//  from scratch for Notch). A path is sampled into points, smoothed, given a width from simulated pressure
//  (slower = heavier), tapered at both ends, and filled as an outline. Animatable, so a stroke draws itself.
//

import SwiftUI

struct FreehandShape: Shape {
    let source: Path
    var progress: CGFloat = 1
    var size: CGFloat = 3.2
    /// 0 = even line, 1 = strong thick/thin from speed
    var thinning: CGFloat = 0.55
    var taperStart: CGFloat = 0.18
    var taperEnd: CGFloat = 0.28
    var closed = false

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let pts = Self.sample(source.trimmedPath(from: 0, to: max(0.001, min(1, progress))))
        return Self.outline(pts, size: size, thinning: thinning, taperStart: closed ? 0 : taperStart,
                            taperEnd: closed ? 0 : (progress < 1 ? 0.04 : taperEnd))
    }

    /// Points along a path every ~2.5 pt (curves flattened).
    static func sample(_ p: Path) -> [CGPoint] {
        var out: [CGPoint] = []
        var last = CGPoint.zero
        func add(_ q: CGPoint) {
            if let l = out.last {
                let d = hypot(q.x - l.x, q.y - l.y)
                if d < 0.6 { return }
                if d > 2.5 {                                 // fill long straight runs so pressure stays smooth
                    let n = Int(d / 2.5)
                    for i in 1..<n { out.append(CGPoint(x: l.x + (q.x - l.x) * CGFloat(i) / CGFloat(n), y: l.y + (q.y - l.y) * CGFloat(i) / CGFloat(n))) }
                }
            }
            out.append(q)
        }
        p.forEach { e in
            switch e {
            case .move(let to): add(to); last = to
            case .line(let to): add(to); last = to
            case .quadCurve(let to, let c):
                for i in 1...12 { let t = CGFloat(i) / 12; let a = 1 - t
                    add(CGPoint(x: a*a*last.x + 2*a*t*c.x + t*t*to.x, y: a*a*last.y + 2*a*t*c.y + t*t*to.y)) }
                last = to
            case .curve(let to, let c1, let c2):
                for i in 1...16 { let t = CGFloat(i) / 16; let a = 1 - t
                    add(CGPoint(x: a*a*a*last.x + 3*a*a*t*c1.x + 3*a*t*t*c2.x + t*t*t*to.x,
                                y: a*a*a*last.y + 3*a*a*t*c1.y + 3*a*t*t*c2.y + t*t*t*to.y)) }
                last = to
            case .closeSubpath: break
            }
        }
        return out
    }

    /// The filled outline of a pressure-varying, tapered stroke through `pts`.
    static func outline(_ raw: [CGPoint], size: CGFloat, thinning: CGFloat, taperStart: CGFloat, taperEnd: CGFloat) -> Path {
        guard raw.count > 1 else {
            var p = Path(); if let q = raw.first { p.addEllipse(in: CGRect(x: q.x - size / 2, y: q.y - size / 2, width: size, height: size)) }; return p
        }
        // streamline: soften jitter (like a steady hand)
        var pts = [raw[0]]
        for q in raw.dropFirst() { let l = pts.last!; pts.append(CGPoint(x: l.x + (q.x - l.x) * 0.55, y: l.y + (q.y - l.y) * 0.55)) }
        pts.append(raw.last!)
        // cumulative length
        var len: [CGFloat] = [0]
        for i in 1..<pts.count { len.append(len[i - 1] + hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)) }
        let total = max(1, len.last!)
        // pressure from speed: denser points (slower pen) press harder; eased so it changes gently
        var pressure: CGFloat = 0.5
        var widths: [CGFloat] = []
        for i in 0..<pts.count {
            let step = i == 0 ? 0 : len[i] - len[i - 1]
            let target = 1 - min(1, step / (size * 1.4))
            pressure += (target - pressure) * 0.28
            var w = size * (1 - thinning * (0.5 - pressure))
            let s = len[i] / total
            if taperStart > 0, s < taperStart { let k = s / taperStart; w *= 0.25 + 0.75 * (1 - (1 - k) * (1 - k)) }
            if taperEnd > 0, s > 1 - taperEnd { let k = (1 - s) / taperEnd; w *= 0.15 + 0.85 * (1 - (1 - k) * (1 - k)) }
            widths.append(max(0.4, w))
        }
        var left: [CGPoint] = [], right: [CGPoint] = []
        for i in 0..<pts.count {
            let a = pts[max(0, i - 1)], b = pts[min(pts.count - 1, i + 1)]
            var dx = b.x - a.x, dy = b.y - a.y
            let d = max(0.0001, hypot(dx, dy)); dx /= d; dy /= d
            let h = widths[i] / 2
            left.append(CGPoint(x: pts[i].x - dy * h, y: pts[i].y + dx * h))
            right.append(CGPoint(x: pts[i].x + dy * h, y: pts[i].y - dx * h))
        }
        var p = Path()
        p.move(to: left[0])
        for q in left.dropFirst() { p.addLine(to: q) }
        // round end cap
        let e = pts.last!, he = widths.last! / 2
        p.addArc(center: e, radius: he, startAngle: angle(e, left.last!), endAngle: angle(e, right.last!), clockwise: true)
        for q in right.reversed() { p.addLine(to: q) }
        let s = pts[0], hs = widths[0] / 2
        p.addArc(center: s, radius: hs, startAngle: angle(s, right[0]), endAngle: angle(s, left[0]), clockwise: true)
        p.closeSubpath()
        return p
    }

    private static func angle(_ c: CGPoint, _ q: CGPoint) -> Angle { .radians(atan2(q.y - c.y, q.x - c.x)) }
}
