//
//  OverlayDrawings.swift
//  Teacher-style drawings over the screen: hand-drawn arrows, circles,
//  underlines and notes that draw themselves in, plus explanatory diagrams
//  (boxes joined by arrows, laid out automatically, revealed step by step).
//

import SwiftUI

private let ink = Color(red: 0.13, green: 0.70, blue: 0.50)          // Notch's pen: deep mint, readable on light and dark apps
private let handFont = Font.custom("Virgil", size: 16)

/// Paper style shared with the graphics engine (same colours as GraphicTemplate).
enum Paper {
    static let paper = Color(red: 0.969, green: 0.949, blue: 0.906)
    static let ink = Color(red: 0.118, green: 0.118, blue: 0.118)
    static let muted = Color(red: 0.42, green: 0.42, blue: 0.39)
    static let grid = Color(red: 0.24, green: 0.2, blue: 0.12).opacity(0.05)
    /// (fill, stroke) by role: input, process, output, extra.
    static let roles: [(Color, Color)] = [
        (Color(red: 0.812, green: 0.886, blue: 0.953), Color(red: 0.369, green: 0.608, blue: 0.839)),   // blue
        (Color(red: 0.851, green: 0.824, blue: 0.965), Color(red: 0.518, green: 0.451, blue: 0.847)),   // purple
        (Color(red: 0.969, green: 0.835, blue: 0.788), Color(red: 0.816, green: 0.565, blue: 0.494)),   // salmon
        (Color(red: 0.827, green: 0.925, blue: 0.851), Color(red: 0.310, green: 0.659, blue: 0.420)),   // green
    ]
    static func font(_ size: CGFloat) -> Font { .custom("Virgil", size: size) }
    /// Calm ink (quiet restraint): a clean rounded sans for anything you must read; handwriting for asides.
    static var calm: Bool { UserDefaults.standard.object(forKey: "notch.calmInk") as? Bool ?? true }
    static func read(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        calm ? .system(size: size, weight: weight) : font(size + 1)
    }
    /// One ink for every mark on the screen; red is kept only for a problem.
    static func markInk(_ name: String, default d: Color) -> Color {
        guard calm else { return PenColor.of(name, default: d) }
        return ["red", "problem", "error", "warning"].contains(name.lowercased()) ? PenColor.of("red", default: d) : d
    }
}

/// Faint 24 pt grid, like graph paper.
/// The faint notebook grid. A vector shape, not a Canvas: a Canvas re-rasterised every frame while a card animates
/// cost a ~430 MB graphics-memory spike per card (measured with NOTCH_SPIKE_TEST); a shape is drawn once.
struct PaperGrid: View {
    var body: some View {
        GridLines(step: 24).stroke(Paper.grid, lineWidth: 1)
    }
}

struct GridLines: Shape {
    let step: CGFloat
    func path(in r: CGRect) -> Path {
        var p = Path()
        stride(from: r.minX, through: r.maxX, by: step).forEach { x in p.move(to: CGPoint(x: x, y: r.minY)); p.addLine(to: CGPoint(x: x, y: r.maxY)) }
        stride(from: r.minY, through: r.maxY, by: step).forEach { y in p.move(to: CGPoint(x: r.minX, y: y)); p.addLine(to: CGPoint(x: r.maxX, y: y)) }
        return p
    }
}

// MARK: - Annotations

struct AnnotationView: View {
    let el: OverlayElement
    @State private var drawn: CGFloat = 0

    var body: some View {
        ZStack(alignment: .topLeading) {
            switch el.kind {
            case .arrow:
                let (shaft, head) = Self.arrowPaths(from: el.rect.origin, to: el.end)
                pen(shaft, progress: drawn)
                pen(head, progress: 1, size: 2.8).opacity(drawn > 0.95 ? 1 : 0)
                if !el.title.isEmpty { note(el.title, near: el.rect.origin, away: el.end) }
            case .circle:
                pen(Self.scribbleEllipse(around: el.rect), progress: drawn)
                if !el.title.isEmpty {
                    note(el.title, near: CGPoint(x: el.rect.maxX + 14, y: el.rect.minY - 18), away: CGPoint(x: el.rect.midX, y: el.rect.midY))
                }
            case .underline:
                pen(Self.wavyLine(under: el.rect), progress: drawn)
            default: // label
                pill(Text(el.title.isEmpty ? el.body : el.title)
                    .font(Paper.calm ? Paper.read(14) : handFont).foregroundStyle(Paper.ink))
                    .fixedSize()
                    .offset(x: el.rect.minX, y: el.rect.minY)
                    .opacity(drawn)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .onAppear { withAnimation(.easeInOut(duration: 0.55)) { drawn = 1 } }
    }

    /// Notch's pen: tapered, pressure-like ink that draws itself.
    private func pen(_ p: Path, progress: CGFloat, size: CGFloat = 3.6) -> some View {
        let c = Paper.markInk(el.color, default: ink)
        return FreehandShape(source: p, progress: progress, size: Paper.calm ? size * 1.18 : size)
            .fill(c)
            .shadow(color: Paper.calm ? c.opacity(0.55) : .clear, radius: 6)          // marker glow, reads on any app
            .shadow(color: .black.opacity(Paper.calm ? 0.12 : 0.18), radius: 1.5, y: 0.5)
    }
    /// Label pill: outlined in the mark's ink (calm) or the old white chip.
    private func pill<V: View>(_ v: V) -> some View {
        let c = Paper.markInk(el.color, default: ink)
        return v.padding(.horizontal, 12).padding(.vertical, 5)
            .background(Capsule().fill(Color.white.opacity(Paper.calm ? 0.94 : 1)))
            .overlay(Capsule().stroke(Paper.calm ? c : .clear, lineWidth: 1.8))
            .shadow(color: Paper.calm ? c.opacity(0.35) : .black.opacity(0.18), radius: 6, y: Paper.calm ? 0 : 2)
    }

    /// Note placed at `p`, nudged away from what it points at.
    private func note(_ text: String, near p: CGPoint, away target: CGPoint) -> some View {
        let leftOf = target.x > p.x
        return pill(Text(text)
            .font(Paper.calm ? Paper.read(14) : handFont).foregroundStyle(Paper.ink))
            .fixedSize()
            .alignmentGuide(.leading) { d in leftOf ? d.width + 6 : -6 }
            .alignmentGuide(.top) { d in d.height / 2 }
            .offset(x: p.x, y: p.y)
            .opacity(drawn)
    }

    static func arrowPaths(from a: CGPoint, to b: CGPoint) -> (Path, Path) {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = max(1, sqrt(dx * dx + dy * dy))
        // Gentle curve, like a quick pen stroke.
        let bend = min(60, len * 0.18)
        let ctrl = CGPoint(x: (a.x + b.x) / 2 - dy / len * bend, y: (a.y + b.y) / 2 + dx / len * bend)
        var shaft = Path()
        shaft.move(to: a)
        shaft.addQuadCurve(to: b, control: ctrl)
        // Head follows the curve's end direction.
        let ex = b.x - ctrl.x, ey = b.y - ctrl.y
        let el = max(1, sqrt(ex * ex + ey * ey))
        let ux = ex / el, uy = ey / el
        let size: CGFloat = 16
        var head = Path()
        head.move(to: CGPoint(x: b.x - ux * size - uy * size * 0.6, y: b.y - uy * size + ux * size * 0.6))
        head.addLine(to: b)
        head.addLine(to: CGPoint(x: b.x - ux * size + uy * size * 0.6, y: b.y - uy * size - ux * size * 0.6))
        return (shaft, head)
    }

    /// A slightly wobbly loop that overshoots its start, like circling with a pen.
    static func scribbleEllipse(around r: CGRect) -> Path {
        let c = CGPoint(x: r.midX, y: r.midY)
        let rx = max(r.width / 2 + 14, 22), ry = max(r.height / 2 + 12, 18)
        var p = Path()
        let start = -2.4, end = start + 2 * .pi + 0.45
        let steps = 90
        for i in 0...steps {
            let t = start + (end - start) * Double(i) / Double(steps)
            let wobble = 1 + 0.035 * sin(t * 3.1) + 0.02 * Double(i) / Double(steps)
            let pt = CGPoint(x: c.x + rx * wobble * cos(t), y: c.y + ry * wobble * sin(t))
            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
        }
        return p
    }

    static func wavyLine(under r: CGRect) -> Path {
        var p = Path()
        let y = r.maxY + 5
        let w = max(r.width, 30)
        let steps = 40
        for i in 0...steps {
            let f = Double(i) / Double(steps)
            let pt = CGPoint(x: r.minX - 4 + (w + 8) * f, y: y + 2.2 * sin(f * .pi * 5))
            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
        }
        return p
    }
}

// MARK: - Diagrams

/// Where each diagram box is on screen, so a click on the card can tell which part was clicked.
@MainActor enum DiagramHit {
    static var frames: [UUID: [(label: String, rect: CGRect)]] = [:]
    static func node(in id: UUID, at p: CGPoint) -> String? {
        frames[id]?.first { $0.rect.insetBy(dx: -6, dy: -6).contains(p) }?.label
    }
}

struct DiagramPanel: View {
    let el: OverlayElement
    let screen: CGSize
    /// Voice-synced: index of the node being spoken (nil = write on a timer, ~1 box a second).
    var beat: Int? = nil
    /// The box the user just clicked (a ring pulses on it while Notch zooms in).
    var focus: String? = nil
    @State private var shown = false
    @State private var step = -1
    @State private var pulse = false

    private struct Placed { let node: OverlayElement.Node; let level: Int; let center: CGPoint }

    var body: some View {
        let w0: CGFloat = el.rect.width >= 260 ? el.rect.width : 620
        // the card hugs its drawing: no sea of empty paper around one row of boxes
        let size = CGSize(width: w0, height: min(el.rect.height >= 180 ? el.rect.height : 380, fittedHeight(width: w0)))
        let origin = el.rect.width >= 260
            ? CGPoint(x: min(max(12, el.rect.minX), screen.width - size.width - 12),
                      y: min(max(40, el.rect.minY), screen.height - size.height - 12))
            : CGPoint(x: (screen.width - size.width) / 2, y: (screen.height - size.height) / 2)
        let headerH: CGFloat = el.title.isEmpty ? 16 : 48
        let area = CGRect(x: 0, y: headerH, width: size.width, height: size.height - headerH - (el.body.isEmpty ? 10 : 40))
        let placed = layout(in: area)
        let byID = Dictionary(placed.map { ($0.node.id, $0) }, uniquingKeysWith: { a, _ in a })
        let nodeSize = self.nodeSize(count: placed.count, area: area)

        let look = DrawLook(rawValue: el.look) ?? DrawLook.current
        ZStack(alignment: .topLeading) {
            switch look {
            case .paper:
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Paper.paper)
                PaperGrid().clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            case .board:
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(red: 0.10, green: 0.11, blue: 0.13).opacity(0.93))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.10)))
            case .ink:
                Color.clear
            }
            if !el.title.isEmpty {
                WriteOn(text: el.title, font: Paper.calm ? Paper.read(21) : Paper.font(23), color: look.ink, delay: 0.05, halo: look == .ink)
                    .frame(maxWidth: size.width - 22 - 86, alignment: .leading)     // clear of the pin / × buttons
                    .padding(.leading, 22).padding(.top, 14)
            }
            // Written like a person: for each step the arrow is drawn first, then the box is traced,
            // then its words are written left to right.
            ForEach(Array(el.edges.enumerated()), id: \.offset) { _, e in
                if let a = byID[e.from], let b = byID[e.to], revealed(e.from), revealed(e.to) {
                    let (path, head, _) = edgePath(a.center, b.center, nodeSize)
                    let t = 0.0
                    ZStack(alignment: .topLeading) {
                        DiagramArrow(path: path, head: head, ink: look.ink, halo: look == .ink, t: t)
                    }
                }
            }
            ForEach(placed.filter { revealed($0.node.id) }, id: \.node.id) { p in
                // calm: two fills only (where it starts and where it ends = blue; the steps between = clean paper)
                let role = Paper.calm
                    ? ((p.level == 0 || p.level == levelCount - 1) ? Paper.roles[0] : (Color(red: 0.995, green: 0.99, blue: 0.975), Color(red: 0.36, green: 0.36, blue: 0.34)))
                    : (p.level == 0 ? Paper.roles[0] : (p.level == levelCount - 1 ? Paper.roles[2] : Paper.roles[1]))
                let t = 0.25
                DiagramBox(node: p.node, look: look, fill: look == .paper ? role.0 : role.1.opacity(look == .board ? 0.22 : 0.16),
                           stroke: look == .paper ? role.1 : (look == .board ? role.0 : .white), t: t)
                .frame(width: nodeSize.width, height: nodeSize.height)
                .overlay {
                    // clicked: a ring pulses while Notch zooms into this part
                    if focus == p.node.label {
                        NodeShape(kind: p.node.shape)
                            .stroke(Color(red: 1.0, green: 0.62, blue: 0.2), style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [7, 6]))
                            .frame(width: nodeSize.width + 16, height: nodeSize.height + 16)
                            .opacity(pulse ? 1 : 0.35)
                            .animation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true), value: pulse)
                            .onAppear { pulse = true }
                    }
                }
                .position(p.center)
            }
            // arrow labels on top of everything, on a paper chip, never hidden behind a box
            ForEach(Array(el.edges.enumerated()), id: \.offset) { _, e in
                if !e.label.isEmpty, let a = byID[e.from], let b = byID[e.to], revealed(e.from), revealed(e.to) {
                    let (_, _, mid) = edgePath(a.center, b.center, nodeSize)
                    let horizontal = abs(a.center.y - b.center.y) < 4
                    WriteOn(text: e.label, font: Paper.font(13), color: look.muted, delay: 0.3, halo: look == .ink)
                        .fixedSize()
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 5).fill(look == .paper ? Paper.paper : (look == .board ? Color(red: 0.10, green: 0.11, blue: 0.13) : .clear)))
                        .position(x: mid.x, y: horizontal ? mid.y - nodeSize.height / 2 - 12 : mid.y)
                }
            }
            // the pen tip, at the box being written (like a person's pen moving across the page)
            if look != .ink, step >= 0, step < el.nodes.count, let cur = byID[el.nodes[step].id] {
                PenTip()
                    .position(x: cur.center.x - nodeSize.width / 2 + 6, y: cur.center.y - nodeSize.height / 2 + 4)
                    .animation(.spring(duration: 0.45, bounce: 0.1), value: step)
                    .transition(.opacity)
            }
            if !el.body.isEmpty, step >= el.nodes.count - 1 {
                // the conclusion, marked like a student marks the key line: a mint highlighter swipe behind it
                let long = el.body.count > 64
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "arrow.turn.down.right").font(.system(size: 12, weight: .bold)).foregroundStyle(look.ink.opacity(0.7))
                    WriteOn(text: el.body, font: Paper.font(long ? 15 : 17), color: look.ink, delay: 0.6, halo: look == .ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .background(alignment: .leading) {
                            if look != .ink { HighlighterSwipe().padding(.horizontal, -6).padding(.vertical, 1) }
                        }
                }
                .padding(.horizontal, 22)
                .frame(width: size.width, alignment: .leading)
                .offset(y: size.height - (long ? 54 : 42))
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .shadow(color: .black.opacity((DrawLook(rawValue: el.look) ?? DrawLook.current) == .ink ? 0 : 0.18), radius: 24, y: 8)
        .offset(x: origin.x, y: origin.y)
        .allowsHitTesting(false)
        .onAppear {
            shown = true
            DiagramHit.frames[el.id] = hitFrames(placed, origin: origin, nodeSize: nodeSize)
            if let beat { withAnimation(.smooth(duration: 0.3)) { step = beat } }
            else {
                // no voice: write one box about every second, in the order given
                for k in 0...el.nodes.count {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6 + Double(k) * 1.0) { withAnimation(.smooth(duration: 0.3)) { step = k } }
                }
            }
        }
        .onChange(of: beat) { _, b in if let b { withAnimation(.smooth(duration: 0.3)) { step = b } } }
        // boxes still arriving (drawn while written): keep the click map in step with the card
        .onChange(of: el.nodes.count) { _, _ in DiagramHit.frames[el.id] = hitFrames(placed, origin: origin, nodeSize: nodeSize) }
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
    }

    private func hitFrames(_ placed: [Placed], origin: CGPoint, nodeSize: CGSize) -> [(String, CGRect)] {
        placed.map { p in
            (p.node.label, CGRect(x: origin.x + p.center.x - nodeSize.width / 2, y: origin.y + p.center.y - nodeSize.height / 2,
                                  width: nodeSize.width, height: nodeSize.height))
        }
    }

    /// A box is on the card once the explanation has reached it.
    private func revealed(_ id: String) -> Bool {
        guard let i = el.nodes.firstIndex(where: { $0.id == id }) else { return true }
        return i <= step
    }

    /// The height the drawing actually needs at this width (title + rows of boxes with room for labels + takeaway).
    func fittedHeight(width: CGFloat) -> CGFloat {
        let hasDetail = el.nodes.contains { !$0.detail.isEmpty }
        let longDetail = el.nodes.contains { $0.detail.count > 22 }
        let boxH: CGFloat = hasDetail ? (longDetail ? 84 : 64) : 50
        let header: CGFloat = el.title.isEmpty ? 16 : 48
        let footer: CGFloat = el.body.isEmpty ? 14 : (el.body.count > 64 ? 62 : 50)
        let rows = el.vertical ? CGFloat(levelCount) : CGFloat(wraps ? 2 : 1) * CGFloat(maxPerLevel)
        let perRow: CGFloat = boxH + (el.vertical ? 34 : 58)                // room for arrow labels above each row
        return max(200, header + rows * perRow + 18 + footer)
    }

    /// Long left-to-right chains wrap onto a second row (snaking back) so boxes keep room for arrows.
    private var wraps: Bool { !el.vertical && levelCount > 4 }
    private var perRow: Int { wraps ? (levelCount + 1) / 2 : levelCount }

    private func nodeSize(count: Int, area: CGRect) -> CGSize {
        let hasDetail = el.nodes.contains { !$0.detail.isEmpty }
        if el.vertical {
            let along = area.height / CGFloat(max(1, levelCount))
            return CGSize(width: min(180, area.width / CGFloat(max(1, maxPerLevel)) - 24), height: min(hasDetail ? 62 : 50, along - 30))
        }
        let along = area.width / CGFloat(max(1, perRow))
        let rows = CGFloat(wraps ? 2 : 1) * CGFloat(maxPerLevel)
        let longDetail = el.nodes.contains { $0.detail.count > 22 }
        let h = min(hasDetail ? (longDetail ? 84 : 64) : 50, area.height / rows - 34)
        return CGSize(width: min(170, along - 64), height: max(40, h))
    }

    private var levels: [String: Int] {
        // Longest-path layering from the roots; cycles are cut after a few rounds.
        var level = Dictionary(el.nodes.map { ($0.id, 0) }, uniquingKeysWith: { a, _ in a })
        for _ in 0..<el.nodes.count {
            var changed = false
            for e in el.edges where e.from != e.to {
                if let lf = level[e.from], let lt = level[e.to], lt < lf + 1, lf + 1 < el.nodes.count {
                    level[e.to] = lf + 1; changed = true
                }
            }
            if !changed { break }
        }
        return level
    }
    private var levelCount: Int { (levels.values.max() ?? 0) + 1 }
    private var maxPerLevel: Int {
        Dictionary(grouping: levels.values, by: { $0 }).values.map(\.count).max() ?? 1
    }

    private func layout(in area: CGRect) -> [Placed] {
        let lv = levels
        let count = levelCount
        var out: [Placed] = []
        for l in 0..<count {
            let group = el.nodes.filter { lv[$0.id] == l }
            for (i, n) in group.enumerated() {
                let c: CGPoint
                if wraps {
                    let row = l / perRow
                    var col = l % perRow
                    if row == 1 { col = perRow - 1 - col }            // snake back on the second row
                    let x = area.minX + area.width * (CGFloat(col) + 0.5) / CGFloat(perRow)
                    let rowH = area.height / 2
                    let y = area.minY + rowH * CGFloat(row) + rowH * (CGFloat(i) + 0.5) / CGFloat(group.count)
                    c = CGPoint(x: x, y: y)
                } else {
                    let a = (CGFloat(l) + 0.5) / CGFloat(count)
                    let b = (CGFloat(i) + 0.5) / CGFloat(group.count)
                    c = el.vertical
                        ? CGPoint(x: area.minX + area.width * b, y: area.minY + area.height * a)
                        : CGPoint(x: area.minX + area.width * a, y: area.minY + area.height * b)
                }
                out.append(Placed(node: n, level: l, center: c))
            }
        }
        return out
    }

    /// Curve from the edge of box a to the edge of box b, with an arrowhead and a label point.
    private func edgePath(_ a: CGPoint, _ b: CGPoint, _ s: CGSize) -> (Path, Path, CGPoint) {
        var start = a, end = b
        let horizontal = abs(b.x - a.x) > abs(b.y - a.y)
        if horizontal {
            let dir: CGFloat = b.x > a.x ? 1 : -1
            start.x += dir * s.width / 2; end.x -= dir * (s.width / 2 + 3)
        } else {
            let dir: CGFloat = b.y >= a.y ? 1 : -1
            start.y += dir * s.height / 2; end.y -= dir * (s.height / 2 + 3)
        }
        var p = Path()
        p.move(to: start)
        let c1 = horizontal ? CGPoint(x: (start.x + end.x) / 2, y: start.y) : CGPoint(x: start.x, y: (start.y + end.y) / 2)
        let c2 = horizontal ? CGPoint(x: (start.x + end.x) / 2, y: end.y) : CGPoint(x: end.x, y: (start.y + end.y) / 2)
        p.addCurve(to: end, control1: c1, control2: c2)
        let ux: CGFloat, uy: CGFloat
        if horizontal { ux = end.x > start.x ? 1 : -1; uy = 0 } else { ux = 0; uy = end.y > start.y ? 1 : -1 }
        var head = Path()
        let k: CGFloat = 8
        head.move(to: CGPoint(x: end.x - ux * k - uy * k * 0.7, y: end.y - uy * k + ux * k * 0.7))
        head.addLine(to: CGPoint(x: end.x + ux * 2, y: end.y + uy * 2))
        head.addLine(to: CGPoint(x: end.x - ux * k + uy * k * 0.7, y: end.y - uy * k - ux * k * 0.7))
        return (p, head, CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2))
    }
}

/// A rounded rectangle with a slight hand-drawn wobble (stable, not random per frame).
struct SketchRect: Shape {
    func path(in r: CGRect) -> Path {
        let j: CGFloat = 1.4, c: CGFloat = 8
        var p = Path()
        p.move(to: CGPoint(x: r.minX + c, y: r.minY + j * 0.3))
        p.addQuadCurve(to: CGPoint(x: r.maxX - c, y: r.minY - j * 0.4), control: CGPoint(x: r.midX, y: r.minY + j))
        p.addQuadCurve(to: CGPoint(x: r.maxX + j * 0.3, y: r.minY + c), control: CGPoint(x: r.maxX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - j * 0.2, y: r.maxY - c), control: CGPoint(x: r.maxX + j, y: r.midY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - c, y: r.maxY + j * 0.3), control: CGPoint(x: r.maxX, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX + c, y: r.maxY - j * 0.2), control: CGPoint(x: r.midX, y: r.maxY + j))
        p.addQuadCurve(to: CGPoint(x: r.minX - j * 0.3, y: r.maxY - c), control: CGPoint(x: r.minX, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX + j * 0.2, y: r.minY + c), control: CGPoint(x: r.minX - j, y: r.midY))
        p.addQuadCurve(to: CGPoint(x: r.minX + c, y: r.minY + j * 0.3), control: CGPoint(x: r.minX, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// How explanation drawings look: on paper, as white ink straight on the screen, or chalk on a glass board.
enum DrawLook: String {
    case paper, ink, board
    static var current: DrawLook {
        if let o = ProcessInfo.processInfo.environment["NOTCH_LOOK"], let l = DrawLook(rawValue: o) { return l }
        return DrawLook(rawValue: UserDefaults.standard.string(forKey: "drawLook") ?? "") ?? .paper
    }
    var ink: Color { self == .paper ? Paper.ink : .white }
    var muted: Color { self == .paper ? Paper.muted : .white.opacity(0.8) }
}

/// Text that appears as if handwritten: revealed left to right at a writing pace.
struct WriteOn: View {
    let text: String
    let font: Font
    let color: Color
    var delay: Double = 0
    var halo = false
    var lines = 2
    @State private var on = false
    var body: some View {
        Text(text).font(font).foregroundStyle(color)
            .multilineTextAlignment(.center).lineLimit(lines).minimumScaleFactor(0.7)
            .shadow(color: halo ? .black.opacity(0.75) : .clear, radius: 2)
            .mask(alignment: .leading) {
                GeometryReader { g in Rectangle().frame(width: on ? g.size.width + 12 : 0) }
            }
            .onAppear {
                withAnimation(.linear(duration: min(1.4, max(0.3, Double(text.count) * 0.035))).delay(delay)) { on = true }
            }
    }
}

/// Wraps a Path so its trim animates (a plain Path can't), letting arrows draw themselves.
struct PathShape: Shape {
    let path: Path
    func path(in rect: CGRect) -> Path { path }
}

/// Diagram box shapes with meaning: box (a thing), pill (an action/step), circle (start/end), diamond (a decision).
struct NodeShape: Shape {
    let kind: String
    func path(in r: CGRect) -> Path {
        switch kind {
        case "pill":
            return Path(roundedRect: r, cornerRadius: min(22, r.height / 2 - 1), style: .continuous)
        case "circle":
            return Path(ellipseIn: r.insetBy(dx: max(0, (r.width - r.height * 1.6) / 2), dy: 0))
        case "diamond":
            var p = Path()
            p.move(to: CGPoint(x: r.midX, y: r.minY - 6)); p.addLine(to: CGPoint(x: r.maxX + 8, y: r.midY))
            p.addLine(to: CGPoint(x: r.midX, y: r.maxY + 6)); p.addLine(to: CGPoint(x: r.minX - 8, y: r.midY)); p.closeSubpath()
            return p
        default:
            return SketchRect().path(in: r)
        }
    }
}

/// The little pen nib that sits where Notch is writing.
struct PenTip: View {
    var body: some View {
        Path { p in
            p.move(to: CGPoint(x: 0, y: 0)); p.addLine(to: CGPoint(x: 13, y: 5)); p.addLine(to: CGPoint(x: 5, y: 13)); p.closeSubpath()
        }
        .fill(Color(red: 1.0, green: 0.78, blue: 0.2))
        .overlay(Path { p in
            p.move(to: CGPoint(x: 0, y: 0)); p.addLine(to: CGPoint(x: 13, y: 5)); p.addLine(to: CGPoint(x: 5, y: 13)); p.closeSubpath()
        }.stroke(Color.black.opacity(0.55), lineWidth: 1))
        .frame(width: 14, height: 14)
        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
    }
}

/// One box of a sketch diagram, traced then filled then written, the moment it's added (voice-synced).
struct DiagramBox: View {
    let node: OverlayElement.Node
    let look: DrawLook
    let fill: Color
    let stroke: Color
    var t: Double = 0
    @State private var on = false
    var body: some View {
        ZStack {
            NodeShape(kind: node.shape).fill(fill)
                .opacity(on ? 1 : 0)
                .animation(.easeOut(duration: 0.3).delay(t + 0.35), value: on)
            FreehandOutline(base: NodeShape(kind: node.shape), progress: on ? 1 : 0.001, size: 2.9)
                .fill(stroke)
                .shadow(color: look == .ink ? .black.opacity(0.6) : .clear, radius: 2)
                .animation(.easeInOut(duration: 0.45).delay(t), value: on)
            VStack(spacing: 2) {
                WriteOn(text: node.label, font: Paper.calm ? Paper.read(16) : Paper.font(17), color: look.ink, delay: t + 0.4, halo: look == .ink)
                if !node.detail.isEmpty {
                    WriteOn(text: node.detail, font: Paper.calm ? Paper.read(13, .regular) : Paper.font(13), color: look.muted, delay: t + 0.4 + Double(node.label.count) * 0.03,
                            halo: look == .ink, lines: 3)
                }
            }
            .padding(.horizontal, 8)
        }
        .onAppear { on = true }
    }
}

/// An arrow of a sketch diagram that draws itself from tail to head when added.
struct DiagramArrow: View {
    let path: Path
    let head: Path
    let ink: Color
    var halo = false
    var t: Double = 0
    @State private var on = false
    var body: some View {
        ZStack(alignment: .topLeading) {
            FreehandShape(source: path, progress: on ? 1 : 0.001, size: 2.7, thinning: 0.45)
                .fill(ink)
                .shadow(color: halo ? .black.opacity(0.6) : .clear, radius: 2)
                .animation(.easeInOut(duration: 0.4).delay(t), value: on)
            FreehandShape(source: head, size: 2.5, thinning: 0.3, taperStart: 0.1, taperEnd: 0.2).fill(ink)
                .opacity(on ? 1 : 0)
                .animation(.easeOut(duration: 0.08).delay(t + 0.38), value: on)
        }
        .onAppear { on = true }
    }
}

/// Any shape's outline drawn in Notch's tapered pen (a box traced by hand: starts thin, swells, closes).
struct FreehandOutline<S: Shape>: Shape {
    let base: S
    var progress: CGFloat = 1
    var size: CGFloat = 2.8
    var animatableData: CGFloat { get { progress } set { progress = newValue } }
    func path(in rect: CGRect) -> Path {
        FreehandShape(source: base.path(in: rect), progress: progress, size: size, thinning: 0.4, taperStart: 0.06, taperEnd: 0.08)
            .path(in: rect)
    }
}

/// A mint highlighter swipe behind the key line (tapered like a real marker, slightly uneven).
struct HighlighterSwipe: View {
    @State private var on = false
    var body: some View {
        GeometryReader { g in
            FreehandShape(source: Path { p in
                p.move(to: CGPoint(x: 0, y: g.size.height * 0.62))
                p.addCurve(to: CGPoint(x: g.size.width, y: g.size.height * 0.55),
                           control1: CGPoint(x: g.size.width * 0.3, y: g.size.height * 0.7), control2: CGPoint(x: g.size.width * 0.7, y: g.size.height * 0.48))
            }, progress: on ? 1 : 0.01, size: max(10, g.size.height * 0.62), thinning: 0.12, taperStart: 0.02, taperEnd: 0.04)
            .fill(Color(red: 0.36, green: 0.90, blue: 0.66).opacity(0.38))
            .animation(.easeOut(duration: 0.6).delay(0.9), value: on)
        }
        .onAppear { on = true }
    }
}
