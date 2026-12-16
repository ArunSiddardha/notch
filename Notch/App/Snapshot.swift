//
//  Snapshot.swift
//  Dev-only: NOTCH_SNAPSHOT=/dir saves the real notch and overlay windows to
//  PNGs through AppKit (no screen recording permission needed), then quits.
//

import AppKit
import SwiftUI

@MainActor
enum Snapshot {
    static func run(dir: String, overlay: OverlayController, notch: NotchController) {
        func save(_ view: NSView?, _ name: String) {
            guard let view, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            save(notch.window.contentView, "notch-expanded.png")
            save(overlay.panel?.contentView, "overlay.png")
            notch.ui.showSettings = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                save(notch.window.contentView, "notch-settings.png")
                notch.ui.showSettings = false
                notch.ui.expanded = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    save(notch.window.contentView, "notch-collapsed.png")
                    NSApp.terminate(nil)
                }
            }
        }
    }
}

extension Snapshot {
    /// NOTCH_STATES=/dir: walk through every island mode and save each one.
    static func states(dir: String, agent: Agent, notch: NotchController) {
        func save(_ name: String) {
            guard let v = notch.window.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
        }
        let steps: [(String, () -> Void)] = [
            ("1-idle", { }),
            ("2-hover", { notch.ui.hovering = true }),
            ("2b-glance", { notch.ui.glance = true }),
            ("3-listening", { notch.ui.glance = false; notch.ui.hovering = false; agent.phase = .listening
                              agent.liveTranscript = "how do I export this as a PDF"; notch.ui.audioLevel = 0.3 }),
            ("4-thinking", { agent.phase = .thinking }),
            ("4b-looking", { agent.lookingAt = "Chrome"; agent.islandNote = "Building it in 3D, 14 parts" }),
            ("4c-acting", { agent.lookingAt = nil; agent.islandNote = "Click Sign up, esc stops"; agent.phase = .acting }),
            ("4d-speaking", { agent.islandNote = nil; agent.phase = .idle; agent.speaking = true }),
            ("5-peek", { agent.phase = .idle
                         agent.lines.append(ChatLine(role: .assistant, text: "Click the green Code button, then choose Download ZIP at the bottom of the menu. I've highlighted it for you.")) }),
            ("6-expanded", { agent.speaking = false; notch.expand() }),
            ("7a-event", { notch.collapse()
                IslandEvents.shared.post(IslandEvent(icon: "message.fill", app: "Messages", appBundle: "com.apple.MobileSMS",
                    title: "Priya", body: "Landed in Kozhikode, see you at Paragon at 8?",
                    actions: [IslandAction(label: "Reply", primary: true) {}, IslandAction(label: "Later") {}])) }),
            ("7b-event-notch", { IslandEvents.shared.dismiss()
                IslandEvents.shared.post(IslandEvent(icon: "checkmark", app: "Notch", title: "North Kerala itinerary is ready",
                    body: "10 days, 7 stops, index.html", actions: [IslandAction(label: "Open", primary: true) {}])) }),
            ("7c-event-away", { IslandEvents.shared.dismiss()
                IslandEvents.shared.post(IslandEvent(icon: "moon.zzz.fill", app: "While you were away, 1 h 20 min", title: "3 things happened",
                    body: "Next: Standup in 25 min\nMessages 4, Mail 2\nAgents: 2 finished, 1 needs you\nDownloaded report.pdf")) }),
            ("7d-event-keys", { IslandEvents.shared.dismiss()
                IslandEvents.shared.post(TalkKeyHint.event(held: "⌃ Control + ⌘ Command", openSettings: {})) }),
            ("7e-settings", { IslandEvents.shared.dismiss(); notch.expand(); notch.ui.showSettings = true }),
            ("7-home", { notch.ui.showSettings = false; notch.ui.tab = .home }),
            ("8-chat", {
                agent.lines = [
                    ChatLine(role: .user, text: "Tell me about Anfield stadium"),
                    ChatLine(role: .assistant, text: "Here's Anfield, Liverpool's home since 1892, built as a 3D model."),
                    ChatLine(role: .assistant, text: "## Anfield at a glance\n1. **Opened 1884**, Liverpool FC's home since **1892**.\n2. Holds **61,276** after the 2024 Anfield Road stand.\n3. The **Kop** is the famous single-tier home end.\n- Pitch: 101 x 68 m\n- Record crowd: 61,905 (1952)", rich: true),
                    ChatLine(role: .status, text: "Drew a 3D model, 14 parts"),
                ]
                agent.nextSteps = ["Show the Kop in 3D", "Compare with Old Trafford", "How big is the pitch?"]
                notch.ui.tab = .chat
            }),
            ("8b-chat-long", {
                var ls: [ChatLine] = []
                for k in 1...6 {
                    ls.append(ChatLine(role: .user, text: "Question \(k): what should I see on day \(k) of the Kerala trip?"))
                    ls.append(ChatLine(role: .assistant, text: "Day \(k): a morning walk, lunch at a local place, and the evening by the water. This is answer \(k) of 6."))
                }
                ls.append(ChatLine(role: .assistant, text: "NEWEST MESSAGE: this is the last answer and must be visible when the notch opens."))
                agent.lines = ls; agent.nextSteps = []
                notch.collapse(); notch.expand(); notch.ui.tab = .chat
            }),
            ("8c-chat-large", { notch.setLarge(true) }),
        ]
        var t = 0.8
        for (name, change) in steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { change() }
            DispatchQueue.main.asyncAfter(deadline: .now() + t + 0.9) { save(name + ".png") }
            t += 1.2
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + t + 0.5) { NSApp.terminate(nil) }
    }
}

extension Snapshot {
    static func save(_ view: NSView?, _ path: String) {
        guard let v = view, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}

extension Snapshot {
    /// NOTCH_DIAGRAM_SNAP=/dir: draw two sample diagram cards off-screen (a 4-step chain and a trip route) and save them.
    static func diagrams(dir: String) {
        func make(_ title: String, _ body: String, _ nodes: [(String, String)], _ labels: [String]) -> OverlayElement {
            var el = OverlayElement(kind: .diagram, rect: CGRect(x: 20, y: 20, width: 660, height: 500), title: title, body: body, items: [])
            el.nodes = nodes.enumerated().map { OverlayElement.Node(id: "n\($0.offset)", label: $0.element.0, detail: $0.element.1) }
            el.edges = (0..<(nodes.count - 1)).map { OverlayElement.Edge(from: "n\($0)", to: "n\($0 + 1)", label: $0 < labels.count ? labels[$0] : "") }
            el.look = "paper"
            return el
        }
        let cards = [
            ("lead", make("A lead scored 98 is worth your outreach first", "High score plus details means act on this lead first.",
                          [("RevRag AI", "Bengaluru, seed stage"), ("Score 98", "Very strong fit"), ("Lead details", "Contacts, signals, notes"), ("Reach out", "Email or call first")],
                          ["rated", "backed by", "then"])),
            ("kerala", make("North Kerala in 10 days, south to north", "Coast, hills, then forts: Kozhikode to Bekal.",
                            [("Kozhikode", "Days 1-2, biryani, beach"), ("Wayanad", "Days 3-5, caves, dam, peak"), ("Kannur", "Days 6-8, Theyyam, forts"), ("Kasaragod", "Days 9-10, Bekal Fort")],
                            ["ghat road 2.5 h", "3 h drive", "train 1.5 h"])),
        ]
        var t = 0.5
        for (name, el) in cards {
            DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                let canvas = CGSize(width: 720, height: 560)
                let v = NSHostingView(rootView: DiagramPanel(el: el, screen: canvas).frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
                    .background(Color(white: 0.85)))
                v.frame = CGRect(origin: .zero, size: canvas)
                let w = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                w.contentView = v; w.alphaValue = 0.01; w.orderBack(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 7) { save(v, dir + "/" + name + ".png"); w.orderOut(nil) }
            }
            t += 8
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + t + 1) { NSApp.terminate(nil) }
    }
}
