//
//  AnswerSheet.swift
//  The written answer, on the user's screen: large type, filling in while it is written, draggable, × to close.
//  (The closed notch used to show three lines of it and "click to read", which nobody does.)
//  It sits on whichever side covers least of what Notch is drawing, and grows with its words.
//

import AppKit
import SwiftUI

struct AnswerSheet: View {
    let text: String
    let width: CGFloat
    let k: CGFloat

    var body: some View {
        RichAnswer(text: text, k: k, boxed: false)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(width: width, alignment: .topLeading)
    }

    /// Type size and frame that show the whole text: big first, then smaller, then wider. Never cut off.
    @MainActor static func fit(_ text: String, canvas: CGSize) -> (size: CGSize, k: CGFloat) {
        let room = canvas.height - 130
        let big = canvas.width >= 1800
        let base: CGFloat = big ? 560 : 460
        var last = (size: CGSize(width: base, height: room), k: CGFloat(1))
        for (w, k) in [(base, big ? 1.45 : 1.3), (base, 1.2), (base * 1.2, 1.2), (base * 1.35, 1.08), (base * 1.6, 1.0)] as [(CGFloat, CGFloat)] {
            let host = NSHostingController(rootView: AnswerSheet(text: text, width: w, k: k))
            let h = ceil(host.sizeThatFits(in: CGSize(width: w, height: 10_000)).height)
            last = (CGSize(width: w, height: min(h, room)), k)
            if h <= room { break }
        }
        return last
    }
}

struct AnswerSheetView: View {
    let el: OverlayElement
    private var k: CGFloat { CGFloat((el.spec["k"] as? Double) ?? 1.3) }
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        ScrollView(.vertical, showsIndicators: false) { AnswerSheet(text: el.body, width: el.rect.width, k: k) }
            .frame(width: el.rect.width, height: el.rect.height, alignment: .topLeading)
            .background(shape.fill(Color(white: 0.09).opacity(0.97)))         // solid: readable over any page
            .overlay(shape.stroke(Color.white.opacity(0.12), lineWidth: 0.5))
            .clipShape(shape)
            .shadow(color: .black.opacity(0.35), radius: 22, y: 10)
            .offset(x: el.rect.minX, y: el.rect.minY)
            .environment(\.colorScheme, .dark)
            .transition(.opacity)
    }
}

extension OverlayController {
    /// Put the written answer on the screen, or update it while it is still being written.
    func showAnswer(_ text: String) {
        guard !text.isEmpty else { return }
        let (size, k) = AnswerSheet.fit(text, canvas: model.canvas)
        if let i = model.elements.firstIndex(where: { $0.kind == .answer && $0.id == answerID }) {
            model.elements[i].body = text
            model.elements[i].spec = ["k": Double(k)]
            var r = model.elements[i].rect
            let right = r.midX > model.canvas.width / 2
            r = CGRect(x: right ? r.maxX - size.width : r.minX, y: r.minY, width: size.width, height: size.height)
            r.origin.y = max(40, min(r.minY, model.canvas.height - r.height - 20))
            model.elements[i].rect = r
            return
        }
        guard answerID == nil else { return }             // the user closed it: don't bring it back mid-answer
        model.elements.removeAll { $0.kind == .answer && !$0.pinned }
        var el = OverlayElement(kind: .answer, rect: answerFrame(size), title: "", body: text, items: [])
        el.spec = ["k": Double(k)]
        answerID = el.id
        withAnimation(.easeOut(duration: 0.2)) { model.elements.append(el) }
        keepAnswerUp()
    }

    /// Right side, unless Notch is drawing there and the left is freer.
    private func answerFrame(_ size: CGSize) -> CGRect {
        let y: CGFloat = 56, c = model.canvas
        var busy = model.elements.filter { $0.kind != .answer }.map(\.rect) + plannedRects
        if let a = avoidRect?() { busy.append(a) }
        func cost(_ r: CGRect) -> CGFloat { busy.reduce(0) { let x = $1.intersection(r); return $0 + (x.isNull ? 0 : x.width * x.height + 1) } }
        // judge by the height it will grow to, not the first line
        let tall = CGSize(width: size.width, height: max(size.height, min(520, c.height - 130)))
        let right = CGRect(origin: CGPoint(x: c.width - size.width - 24, y: y), size: tall)
        let left = CGRect(origin: CGPoint(x: 24, y: y), size: tall)
        return CGRect(origin: cost(left) < cost(right) ? left.origin : right.origin, size: size)
    }
}
