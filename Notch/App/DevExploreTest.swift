//
//  DevExploreTest.swift
//  Dev only (NOTCH_EXPLORE_TEST=<dir>): the real click-to-explore loop, off screen.
//  1. ask Claude a real question → the sketch diagram it returns
//  2. render it in a hidden window over a page, write it box by box, film frames
//  3. send a REAL mouse click to one box → CardChrome tap → DiagramHit → explore
//  4. ask the real zoom-in → it replaces the card in place, written box by box, film frames
//

import AppKit
import SwiftUI

@MainActor
enum DevExploreTest {
    static var window: NSWindow?
    static var host: NSView?

    static func run(dir: String, question: String) {
        setvbuf(stdout, nil, _IONBF, 0)
        let m = OverlayModel()
        m.canvas = CGSize(width: 1440, height: 900)
        let page = NSImage(contentsOfFile: ProcessInfo.processInfo.environment["NOTCH_EXPLORE_PAGE"] ?? "") ?? NSImage()
        let root = ZStack {
            Image(nsImage: page).resizable().frame(width: 1440, height: 900)
            OverlayView(model: m)
        }.frame(width: 1440, height: 900)
        let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
        let h = NSHostingView(rootView: root)
        w.contentView = h
        w.alphaValue = 0.01; w.orderBack(nil)
        window = w; host = h
        let rect = CGRect(x: 760, y: 150, width: 620, height: 460)
        var frame = 0
        func shot(_ name: String) {
            frame += 1
            Snapshot.save(h, dir + String(format: "/%02d-", frame) + name + ".png")
            print("EXPLORE shot \(name)")
        }

        Task { @MainActor in
            let t0 = Date()
            guard let d1 = await diagram(for: question, rect: rect) else { print("EXPLORE no diagram"); NSApp.terminate(nil); return }
            print("EXPLORE diagram 1 in \(Int(Date().timeIntervalSince(t0)))s: \(d1.title) | \(d1.nodes.map(\.label).joined(separator: " → "))")
            await write(d1, into: m, shot: shot)

            // the click: a real mouse event on the box, through the same chrome/gesture path the user hits
            m.explore = { id, label in
                print("EXPLORE clicked → \(label)")
                m.exploringID = id; m.exploringLabel = label
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    shot("click-ring-\(label.replacingOccurrences(of: " ", with: "_"))")
                    guard let old = m.elements.first(where: { $0.id == id }) else { return }
                    let t1 = Date()
                    guard var d2 = await diagram(for: Agent.zoomRequest(title: old.title, parts: old.nodes.map(\.label), part: label), rect: old.rect)
                    else { print("EXPLORE no zoom diagram"); NSApp.terminate(nil); return }
                    print("EXPLORE zoom diagram in \(Int(Date().timeIntervalSince(t1)))s: \(d2.title) | \(d2.nodes.map(\.label).joined(separator: " → "))")
                    d2.rect = old.rect
                    m.elements.removeAll { $0.id == id }
                    m.exploringID = nil; m.exploringLabel = nil
                    await write(d2, into: m, shot: shot)
                    NSApp.terminate(nil)
                }
            }
            let target = min(1, d1.nodes.count - 1)
            guard let box = DiagramHit.frames[d1.id]?[target].rect else { print("EXPLORE no hit map"); NSApp.terminate(nil); return }
            click(at: CGPoint(x: box.midX, y: box.midY), in: w)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if m.exploringID == nil && m.elements.count == 1 { print("EXPLORE click did not trigger explore") } }
        }
    }

    /// Write a diagram box by box (as the voice would), filming as it goes.
    static func write(_ el: OverlayElement, into m: OverlayModel, shot: (String) -> Void) async {
        m.diagramBeats[el.id] = -1
        m.elements.append(el)
        try? await Task.sleep(nanoseconds: 700_000_000)
        for k in 0..<el.nodes.count {
            m.diagramBeats[el.id] = k
            print("EXPLORE say[\(k)] \(el.nodes[k].label): \(el.nodes[k].say)")
            if k == 1 { try? await Task.sleep(nanoseconds: 350_000_000); shot("tracing-\(k)"); try? await Task.sleep(nanoseconds: 550_000_000) }
            else { try? await Task.sleep(nanoseconds: 900_000_000) }
            if k == 0 || k == el.nodes.count / 2 { shot("write-\(k)") }
        }
        m.diagramBeats[el.id] = el.nodes.count
        try? await Task.sleep(nanoseconds: 1_400_000_000)
        shot("done")
    }

    static func click(at p: CGPoint, in w: NSWindow) {
        let loc = CGPoint(x: p.x, y: w.frame.height - p.y)           // window coordinates are bottom-up
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let e = NSEvent.mouseEvent(with: type, location: loc, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                w.sendEvent(e)
            }
        }
        print("EXPLORE sent click at \(Int(p.x)),\(Int(p.y))")
    }

    /// Ask Claude (no screenshot) and turn its sketch diagram into an overlay element.
    static func diagram(for q: String, rect: CGRect) async -> OverlayElement? {
        guard let a = try? await SubscriptionClient.ask(model: "sonnet", system: Agent.subscriptionPromptForTests,
                                                        content: [["type": "text", "text": "(No screenshot; the screen is 1440x900 and mostly empty.) " + q]],
                                                        effort: "low") else { return nil }
        let all = (a.visual.map { [$0] } ?? []) + ((a.ui["elements"] as? [JSON]) ?? [])
        guard let j = all.first(where: { $0["type"] as? String == "diagram" }) else {
            print("EXPLORE answer had: \(all.map { $0["type"] as? String ?? "?" })"); return nil
        }
        var el = OverlayElement(kind: .diagram, rect: rect, title: j["title"] as? String ?? "", body: j["body"] as? String ?? "", items: [])
        el.nodes = (j["nodes"] as? [JSON] ?? []).compactMap { n in
            guard let id = (n["id"] as? String) ?? (n["label"] as? String) else { return nil }
            return .init(id: id, label: n["label"] as? String ?? id, detail: n["detail"] as? String ?? "", shape: n["shape"] as? String ?? "box", say: n["say"] as? String ?? "")
        }
        el.edges = (j["edges"] as? [JSON] ?? []).compactMap { d in
            guard let f = d["from"] as? String, let t = d["to"] as? String else { return nil }
            return .init(from: f, to: t, label: d["label"] as? String ?? "")
        }
        el.vertical = (j["direction"] as? String) == "down"
        el.look = "paper"
        return el
    }
}
