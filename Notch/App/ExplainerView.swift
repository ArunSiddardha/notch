//
//  ExplainerView.swift
//  Premium explainers drawn natively (no web view, near-zero memory): Claude gives
//  the meaning (stages, steps, sides, events) and Notch draws it beautifully,
//  written live in its handwriting, in the paper / board / ink look.
//   loop     – stages around a circle with flow moving through them (heart, water cycle, funnel)
//   steps    – a numbered path that lights up one step at a time (how to do something)
//   compare  – two columns with ✓ / ✗ (A vs B)
//   timeline – events along a line (history, schedule)
//

import SwiftUI

struct ExplainerView: View {
    let el: OverlayElement
    /// When the voice drives it: index of the stage being said (-1 = title only). nil = timed reveal.
    var narratedBeat: Int? = nil
    @State private var shown = false
    @State private var active = 0

    private var spec: [String: Any] { el.spec }
    private var kind: String { spec["kind"] as? String ?? "steps" }
    private var look: DrawLook { DrawLook(rawValue: el.look) ?? .current }
    private var items: [[String: Any]] {
        (spec["items"] as? [[String: Any]]) ?? (spec["stages"] as? [[String: Any]]) ?? (spec["steps"] as? [[String: Any]])
            ?? (spec["events"] as? [[String: Any]]) ?? []
    }
    private func label(_ i: [String: Any]) -> String { i["label"] as? String ?? i["title"] as? String ?? "" }
    private func detail(_ i: [String: Any]) -> String { i["detail"] as? String ?? "" }
    private func tint(_ i: [String: Any], _ n: Int) -> (Color, Color) {
        let byName: [String: Int] = ["blue": 0, "purple": 1, "salmon": 2, "red": 2, "green": 3]
        if let c = i["color"] as? String, let k = byName[c] { return Paper.roles[k] }
        return Paper.roles[n % Paper.roles.count]
    }
    private func beat(_ n: Int) -> Double { 0.5 + Double(n) * 1.0 }
    /// Delay before stage k starts writing: timed, or right away once the voice reaches it.
    private func d(_ k: Int) -> Double { narratedBeat == nil ? beat(k) : 0.05 }
    /// Is stage k on screen yet?
    private func isOn(_ k: Int) -> Bool { narratedBeat.map { $0 >= k } ?? true }
    private var current: Int { narratedBeat ?? active }

    var body: some View {
        let size = el.rect.size
        ZStack(alignment: .topLeading) {
            background
            if !el.title.isEmpty {
                WriteOn(text: el.title, font: Paper.font(23), color: look.ink, delay: 0.05, halo: look == .ink)
                    .padding(.leading, 22).padding(.top, 14)
            }
            Group {
                switch kind {
                case "loop": loop(in: CGRect(x: 0, y: 50, width: size.width, height: size.height - 90))
                case "compare": compare(in: CGRect(x: 0, y: 56, width: size.width, height: size.height - 96))
                case "timeline": timeline(in: CGRect(x: 0, y: 56, width: size.width, height: size.height - 96))
                case "bars": bars(in: CGRect(x: 0, y: 60, width: size.width, height: size.height - 100))
                default: steps(in: CGRect(x: 0, y: 58, width: size.width, height: size.height - 98))
                }
            }
            if let take = spec["takeaway"] as? String, !take.isEmpty, isOn(items.count) {
                WriteOn(text: take, font: Paper.font(take.count > 56 ? 14 : 16), color: look.ink, delay: narratedBeat == nil ? beat(items.count) + 0.2 : 0.1, halo: look == .ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 22)
                    .frame(width: size.width, alignment: .leading)
                    .offset(y: size.height - 34)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .coordinateSpace(name: "xcard")
        .onPreferenceChange(PartFramesKey.self) { parts in
            // stages are clickable: register where each one is (screen coordinates)
            let o = el.rect.origin
            DiagramHit.frames[el.id] = parts.map { ($0.key, $0.value.offsetBy(dx: o.x, dy: o.y)) }
        }
        .shadow(color: .black.opacity(look == .ink ? 0 : 0.18), radius: 24, y: 8)
        .offset(x: el.rect.minX, y: el.rect.minY)
        .allowsHitTesting(false)
        .onAppear {
            shown = true
            // walk through the items one by one, then keep cycling gently
            for n in 0..<max(1, items.count) {
                DispatchQueue.main.asyncAfter(deadline: .now() + beat(n)) { withAnimation(.smooth(duration: 0.3)) { active = n } }
            }
        }
    }

    @ViewBuilder private var background: some View {
        switch look {
        case .paper:
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Paper.paper)
            PaperGrid().clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        case .board:
            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(red: 0.10, green: 0.11, blue: 0.13).opacity(0.93))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.1)))
        case .ink: Color.clear
        }
    }

    // MARK: Loop

    private func loop(in r: CGRect) -> some View {
        let n = max(2, items.count)
        let c = CGPoint(x: r.midX, y: r.midY)
        // An oval loop: wide enough that the side cards never cover the centre label.
        let rx = r.width * 0.36, ry = r.height * 0.36
        func pt(_ k: Int) -> CGPoint {
            let a = -Double.pi / 2 + Double(k) / Double(n) * 2 * .pi
            return CGPoint(x: c.x + rx * cos(a), y: c.y + ry * sin(a))
        }
        let cardW = min(150, r.width * 0.26), cardH: CGFloat = 52
        return ZStack(alignment: .topLeading) {
            // the loop itself, drawn once, then flow dots travel around it forever
            PathShape(path: Path { p in p.addEllipse(in: CGRect(x: c.x - rx, y: c.y - ry, width: rx * 2, height: ry * 2)) })
                .trim(from: 0, to: shown ? 1 : 0)
                .stroke(look.ink.opacity(0.55), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, dash: [2, 7]))
                .animation(.easeInOut(duration: Double(n) * 0.9).delay(0.4), value: shown)
            LoopFlow(center: c, rx: rx, ry: ry, color: look == .paper ? Paper.roles[2].1 : .white)
                .opacity(shown ? 1 : 0).animation(.easeOut(duration: 0.4).delay(0.6), value: shown)
            if let mid = spec["center"] as? String, !mid.isEmpty {
                WriteOn(text: mid, font: Paper.font(20), color: look.muted, delay: 0.3, halo: look == .ink)
                    .position(c)
            }
            ForEach(Array(items.enumerated()), id: \.offset) { k, it in
                let p = pt(k), (fill, stroke) = tint(it, k)
                card(label(it), detail(it), fill: fill, stroke: stroke, number: k + 1, delay: d(k), isActive: current == k)
                    .clickPart(label(it))
                    .frame(width: cardW, height: cardH)
                    .position(p)
                    .opacity(isOn(k) ? 1 : 0).id("loop\(k)-\(isOn(k))")
            }
        }
    }

    // MARK: Steps

    /// Steps as a JOURNEY: a hand-drawn road from "you" to a finish flag; every step is a stop with an icon stamp,
    /// its words, and a chip with the real figure (cost, time, place). Stops light up as the voice reaches them.
    private func steps(in r: CGRect) -> some View {
        let n = max(1, items.count)
        let twoRows = n > 4
        let perRow = twoRows ? Int(ceil(Double(n) / 2)) : n
        let margin: CGFloat = 70
        let usable = el.rect.width - margin * 2
        let gap = perRow > 1 ? usable / CGFloat(perRow - 1) : 0
        let rowY: [CGFloat] = twoRows ? [r.minY + r.height * 0.22, r.minY + r.height * 0.66] : [r.minY + r.height * 0.36]
        let stops: [CGPoint] = (0..<n).map { k in
            let row = twoRows ? k / perRow : 0
            var col = twoRows ? k % perRow : k
            if row == 1 { col = perRow - 1 - col }                       // snake back on the second row
            let x = perRow > 1 ? margin + gap * CGFloat(col) : el.rect.width / 2
            let wave: CGFloat = twoRows ? 0 : (k % 2 == 0 ? -10 : 10)
            return CGPoint(x: x, y: rowY[row] + wave)
        }
        let start = CGPoint(x: max(18, stops[0].x - 44), y: stops[0].y)
        let endPt = twoRows ? CGPoint(x: max(18, stops[n - 1].x - 44), y: stops[n - 1].y) : CGPoint(x: min(el.rect.width - 18, stops[n - 1].x + 44), y: stops[n - 1].y)
        let road = Self.roadPath([start] + stops + [endPt])
        let labelW = twoRows ? max(80, min(150, gap - 8)) : max(90, min(170, gap - 10))
        return ZStack(alignment: .topLeading) {
            // the road: a soft band plus a dashed centre line, drawing itself from start to finish
            PathShape(path: road).trim(from: 0, to: shown ? 1 : 0)
                .stroke(look.ink.opacity(look == .paper ? 0.07 : 0.12), style: StrokeStyle(lineWidth: 18, lineCap: .round, lineJoin: .round))
                .animation(.easeInOut(duration: 0.9 + Double(n) * 0.25).delay(0.3), value: shown)
            PathShape(path: road).trim(from: 0, to: shown ? 1 : 0)
                .stroke(look.ink.opacity(0.45), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [6, 7]))
                .animation(.easeInOut(duration: 0.9 + Double(n) * 0.25).delay(0.3), value: shown)
            // you are here → finish
            Image(systemName: "mappin.circle.fill").font(.system(size: 20)).foregroundStyle(Color(nsColor: .systemRed))
                .position(start).opacity(shown ? 1 : 0).animation(.easeOut(duration: 0.3).delay(0.2), value: shown)
            Image(systemName: "flag.checkered").font(.system(size: 17, weight: .semibold)).foregroundStyle(look.ink)
                .position(endPt).opacity(current >= n - 1 ? 1 : 0.25).animation(.easeOut(duration: 0.3), value: current)
            ForEach(Array(items.enumerated()), id: \.offset) { k, it in
                let p = stops[k], (fill, stroke) = tint(it, k)
                let reached = current >= k
                ZStack {
                    Circle().fill(reached ? fill : (look == .paper ? Paper.paper : Color.black.opacity(0.35)))
                    Circle().trim(from: 0, to: shown ? 1 : 0).stroke(stroke, lineWidth: 2.4).rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.35).delay(d(k)), value: shown)
                    Image(systemName: Self.icon(for: it)).font(.system(size: 17, weight: .semibold)).foregroundStyle(stroke)
                    Text("\(k + 1)").font(.system(size: 9.5, weight: .bold, design: .rounded)).foregroundStyle(.white)
                        .frame(width: 16, height: 16).background(Circle().fill(stroke)).offset(x: 17, y: -17)
                }
                .frame(width: 44, height: 44)
                .scaleEffect(current == k ? 1.14 : 1)
                .shadow(color: current == k ? stroke.opacity(0.45) : .clear, radius: 8)
                .animation(.spring(duration: 0.35, bounce: 0.3), value: current)
                .position(p)
                .opacity(isOn(k) ? 1 : 0.0).id("stop\(k)-\(isOn(k))")
                VStack(spacing: 2) {
                    WriteOn(text: label(it), font: Paper.font(15.5), color: look.ink, delay: d(k) + 0.2, halo: look == .ink)
                    if !detail(it).isEmpty {
                        WriteOn(text: detail(it), font: Paper.font(12.5), color: look.muted, delay: d(k) + 0.45, halo: look == .ink, lines: 2)
                    }
                    if let chip = Self.chip(for: it) {
                        Text(chip).font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(stroke)
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(Capsule().fill(fill.opacity(look == .paper ? 1 : 0.3)))
                            .overlay(Capsule().stroke(stroke.opacity(0.5), lineWidth: 1))
                            .padding(.top, 2)
                    }
                }
                .frame(width: labelW)
                .clickPart(label(it), pad: 8)
                .position(x: min(max(p.x, labelW / 2 + 10), el.rect.width - labelW / 2 - 10), y: p.y + 30 + 30)
                .opacity(isOn(k) ? 1 : 0).id("lab\(k)-\(isOn(k))")
            }
        }
    }

    /// A smooth hand-drawn road through the stops (Catmull-Rom turned into curves).
    static func roadPath(_ pts: [CGPoint]) -> Path {
        var p = Path()
        guard pts.count > 1 else { return p }
        p.move(to: pts[0])
        for i in 0..<(pts.count - 1) {
            let p0 = pts[max(0, i - 1)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[min(pts.count - 1, i + 2)]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            p.addCurve(to: p2, control1: c1, control2: c2)
        }
        return p
    }

    /// The step's icon: the one the model named (an SF Symbol), else picked from its words.
    static func icon(for it: [String: Any]) -> String {
        if let s = it["icon"] as? String, !s.isEmpty, NSImage(systemSymbolName: s, accessibilityDescription: nil) != nil { return s }
        let title = (it["label"] as? String ?? "").lowercased(), more = (it["detail"] as? String ?? "").lowercased()
        let map: [(String, String)] = [
            ("fingerprint", "touchid"), ("biometric", "touchid"), ("photo", "camera.fill"), ("picture", "camera.fill"),
            ("fee", "indianrupeesign.circle"), ("pay", "creditcard.fill"), ("price", "indianrupeesign.circle"), ("cost", "indianrupeesign.circle"),
            ("appointment", "calendar.badge.clock"), ("book", "calendar.badge.clock"), ("schedule", "calendar"), ("date", "calendar"),
            ("form", "doc.text.fill"), ("fill", "square.and.pencil"), ("apply", "square.and.pencil"), ("sign", "signature"), ("print", "printer.fill"),
            ("upload", "arrow.up.doc.fill"), ("document", "folder.fill"), ("passport", "book.closed.fill"), ("collect", "checkmark.seal.fill"),
            ("receive", "checkmark.seal.fill"), ("wait", "hourglass"), ("days", "hourglass"), ("visit", "building.columns.fill"),
            ("centre", "building.columns.fill"), ("center", "building.columns.fill"), ("office", "building.2.fill"), ("embassy", "building.columns.fill"),
            ("travel", "airplane"), ("flight", "airplane"), ("pick", "hand.point.up.left.fill"), ("choose", "hand.point.up.left.fill"),
            ("type", "list.bullet.rectangle"), ("install", "arrow.down.app.fill"), ("download", "arrow.down.circle.fill"), ("open", "macwindow"),
            ("click", "cursorarrow.click"), ("settings", "gearshape.fill"), ("email", "envelope.fill"), ("mail", "envelope.fill"),
            ("call", "phone.fill"), ("search", "magnifyingglass"), ("check", "checklist"), ("verify", "checkmark.shield.fill"),
            ("ship", "shippingbox.fill"), ("deliver", "shippingbox.fill"), ("cook", "frying.pan.fill"), ("heat", "flame.fill"), ("code", "chevron.left.forwardslash.chevron.right"),
        ]
        for (k, v) in map where title.contains(k) { return v }      // the step's own words first
        for (k, v) in map where more.contains(k) { return v }
        return "circle.dashed"
    }

    /// The chip under a stop: the real figure (cost, time, place) if the model gave one.
    static func chip(for it: [String: Any]) -> String? {
        for k in ["display", "when", "chip"] { if let s = it[k] as? String, !s.isEmpty { return s } }
        return nil
    }

    // MARK: Compare

    private func compare(in r: CGRect) -> some View {
        let sides = (spec["sides"] as? [[String: Any]]) ?? []
        let colW = (r.width - 66) / 2
        return HStack(alignment: .top, spacing: 22) {
            ForEach(Array(sides.prefix(2).enumerated()), id: \.offset) { s, side in
                let (fill, stroke) = Paper.roles[s == 0 ? 0 : 2]
                VStack(alignment: .leading, spacing: 10) {
                    WriteOn(text: side["name"] as? String ?? "", font: Paper.font(20), color: look.ink, delay: 0.3 + Double(s) * 0.4, halo: look == .ink)
                        .padding(.horizontal, 12).padding(.vertical, 4)
                        .background(SketchRect().fill(look == .paper ? fill : stroke.opacity(0.22)))
                    ForEach(Array(((side["points"] as? [String]) ?? []).enumerated()), id: \.offset) { k, pnt in
                        let good = !pnt.hasPrefix("-")
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(good ? "✓" : "✗").font(Paper.font(17))
                                .foregroundStyle(good ? Color(red: 0.25, green: 0.65, blue: 0.4) : Color(red: 0.85, green: 0.3, blue: 0.3))
                            WriteOn(text: good ? pnt : String(pnt.dropFirst()).trimmingCharacters(in: .whitespaces),
                                    font: Paper.font(15.5), color: look.ink, delay: d(k) + Double(s) * 0.5, halo: look == .ink)
                        }
                    }
                }
                .frame(width: colW, alignment: .topLeading)
            }
        }
        .padding(.horizontal, 22)
        .offset(y: r.minY)
    }

    // MARK: Timeline

    private func timeline(in r: CGRect) -> some View {
        let n = max(1, items.count)
        let y = r.midY
        let x0: CGFloat = 80, x1 = r.width - 80      // room for the first and last labels
        func x(_ k: Int) -> CGFloat { n == 1 ? (x0 + x1) / 2 : x0 + (x1 - x0) * CGFloat(k) / CGFloat(n - 1) }
        return ZStack(alignment: .topLeading) {
            PathShape(path: Path { p in p.move(to: CGPoint(x: x0, y: y)); p.addLine(to: CGPoint(x: x1, y: y)) })
                .trim(from: 0, to: shown ? 1 : 0)
                .stroke(look.ink.opacity(0.6), style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                .animation(.easeInOut(duration: Double(n) * 0.9).delay(0.3), value: shown)
            ForEach(Array(items.enumerated()), id: \.offset) { k, it in
                let up = k % 2 == 0, (fill, stroke) = tint(it, k)
                Circle().fill(fill).overlay(Circle().stroke(stroke, lineWidth: 2.4)).frame(width: 16, height: 16)
                    .scaleEffect(current >= k ? 1 : 0.01)
                    .animation(.spring(duration: 0.4, bounce: 0.3), value: current)
                    .position(x: x(k), y: y)
                VStack(spacing: 2) {
                    WriteOn(text: it["when"] as? String ?? "", font: Paper.font(14), color: look.muted, delay: d(k) + 0.1, halo: look == .ink)
                    WriteOn(text: label(it), font: Paper.font(16), color: look.ink, delay: d(k) + 0.3, halo: look == .ink)
                        .clickPart(label(it), pad: 14)
                }
                .frame(width: min(150, (x1 - x0) / CGFloat(max(1, n - 1)) + 30))
                .position(x: x(k), y: up ? y - 42 : y + 42)
                .opacity(isOn(k) ? 1 : 0).id("tl\(k)-\(isOn(k))")
            }
        }
    }

    // MARK: Bars (numbers: seats, votes, prices, shares)

    private func bars(in r: CGRect) -> some View {
        let vals = items.map { ($0["value"] as? NSNumber)?.doubleValue ?? Double($0["value"] as? String ?? "") ?? 0 }
        let maxV = max(vals.max() ?? 1, 0.0001)
        let n = max(1, items.count)
        let rowH = min(46, r.height / CGFloat(n))
        let labelW: CGFloat = min(170, r.width * 0.32)
        let barMax = r.width - labelW - 110
        return ZStack(alignment: .topLeading) {
            ForEach(Array(items.enumerated()), id: \.offset) { k, it in
                let (fill, stroke) = tint(it, k)
                let w = barMax * CGFloat(vals[k] / maxV)
                HStack(spacing: 10) {
                    WriteOn(text: label(it), font: Paper.font(16), color: look.ink, delay: d(k) * 0.5, halo: look == .ink)
                        .clickPart(label(it), pad: 14)
                        .frame(width: labelW, alignment: .trailing)
                    HStack(spacing: 8) {
                        SketchRect().fill(look == .paper ? fill : stroke.opacity(0.35))
                            .overlay(SketchRect().stroke(stroke, lineWidth: 2))
                            .frame(width: shown ? max(6, w) : 0, height: rowH * 0.56)
                            .animation(.spring(duration: 0.7, bounce: 0.15).delay(d(k) * 0.5 + 0.2), value: shown)
                        WriteOn(text: (it["display"] as? String) ?? Self.short(vals[k]), font: Paper.font(16), color: look.ink,
                                delay: d(k) * 0.5 + 0.7, halo: look == .ink)
                    }
                    .frame(width: barMax + 90, alignment: .leading)
                }
                .frame(height: rowH)
                .position(x: r.width / 2 + 6, y: r.minY + rowH * (CGFloat(k) + 0.5))
                .opacity(isOn(k) ? 1 : 0).id("bar\(k)-\(isOn(k))")
            }
        }
    }

    static func short(_ v: Double) -> String {
        if v >= 1_000_000 { return String(format: "%.1fM", v / 1_000_000) }
        if v >= 10_000 { return String(format: "%.0fK", v / 1_000) }
        return v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
    }

    // MARK: Pieces

    private func card(_ title: String, _ sub: String, fill: Color, stroke: Color, number: Int, delay: Double, isActive: Bool) -> some View {
        ZStack {
            SketchRect().fill(look == .paper ? fill : stroke.opacity(look == .board ? 0.24 : 0.18))
                .opacity(shown ? 1 : 0).animation(.easeOut(duration: 0.3).delay(delay + 0.3), value: shown)
            SketchRect().trim(from: 0, to: shown ? 1 : 0)
                .stroke(look == .paper ? stroke : .white.opacity(0.9), style: StrokeStyle(lineWidth: isActive ? 3.2 : 2.4, lineCap: .round, lineJoin: .round))
                .animation(.easeInOut(duration: 0.4).delay(delay), value: shown)
            VStack(spacing: 1) {
                WriteOn(text: title, font: Paper.font(16.5), color: look.ink, delay: delay + 0.35, halo: look == .ink)
                if !sub.isEmpty { WriteOn(text: sub, font: Paper.font(12.5), color: look.muted, delay: delay + 0.6, halo: look == .ink) }
            }
            .padding(.horizontal, 6)
        }
        .scaleEffect(isActive ? 1.06 : 1)
        .shadow(color: isActive ? stroke.opacity(0.35) : .clear, radius: 8)
    }
}

/// Dots travelling around the loop (blood, water, money), drawn at 30 fps only while the card is open.
private struct LoopFlow: View {
    let center: CGPoint
    let rx: CGFloat
    let ry: CGFloat
    let color: Color
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { t in
            let time = t.date.timeIntervalSinceReferenceDate
            // vector dots, not a Canvas (a Canvas re-rasterised 30×/s churned graphics memory for as long as the card was open)
            ZStack(alignment: .topLeading) {
                ForEach(0..<8, id: \.self) { i in
                    let a = (time * 0.35 + Double(i) / 8).truncatingRemainder(dividingBy: 1) * 2 * .pi - .pi / 2
                    Circle().fill(color).frame(width: 9, height: 9)
                        .position(x: center.x + rx * cos(a), y: center.y + ry * sin(a))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Clickable parts of a card: each reports its frame (in the card) so a click can zoom into it.
struct PartFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) { value.merge(nextValue()) { a, _ in a } }
}
extension View {
    func clickPart(_ label: String, pad: CGFloat = 4) -> some View {
        background(GeometryReader { g in
            Color.clear.preference(key: PartFramesKey.self, value: label.isEmpty ? [:] : [label: g.frame(in: .named("xcard")).insetBy(dx: -pad, dy: -pad)])
        })
    }
}
