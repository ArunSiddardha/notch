//
//  Guide.swift
//  Guided walkthroughs: one step at a time. The target is highlighted, the
//  buddy points at it, and a small bar under the menu bar shows the step with
//  "Do it for me", "Skip" and "Stop". We wait for the user's own click on the
//  target (that's how people learn), then look again and show the next step.
//

import AppKit
import SwiftUI

@MainActor
final class GuideModel: ObservableObject {
    @Published var index = 1
    @Published var instruction = ""
}

final class GuidePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class GuideController {
    enum Outcome { case userClicked, doIt, skip, stop }

    private let model = GuideModel()
    private var panel: GuidePanel?
    private var monitor: Any?
    private var keyMonitor: Any?
    private var continuation: CheckedContinuation<Outcome, Never>?

    /// Shows the step and waits for what the user does.
    /// - target: area on the display in points, top-left origin.
    func waitForStep(index: Int, instruction: String, target: CGRect, display: CGRect) async -> Outcome {
        model.index = index
        model.instruction = instruction
        showPanel(on: display)
        return await withCheckedContinuation { cont in
            continuation = cont
            // The user's own click on (or near) the target counts as doing the step.
            monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
                MainActor.assumeIsolated {
                    let m = NSEvent.mouseLocation
                    let p = CGPoint(x: m.x - display.minX, y: display.maxY - m.y)
                    if target.insetBy(dx: -14, dy: -14).contains(p) { self?.resolve(.userClicked) }
                }
            }
            keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
                if e.keyCode == 53 { MainActor.assumeIsolated { self?.resolve(.stop) } }   // Esc stops
            }
        }
    }

    func finish() {
        resolve(.stop)
        panel?.orderOut(nil)
        panel = nil
    }

    private func resolve(_ o: Outcome) {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        if let k = keyMonitor { NSEvent.removeMonitor(k); keyMonitor = nil }
        let c = continuation
        continuation = nil
        c?.resume(returning: o)
    }

    private func showPanel(on display: CGRect) {
        let size = CGSize(width: 560, height: 64)
        let frame = CGRect(x: display.midX - size.width / 2, y: display.maxY - 120, width: size.width, height: size.height)
        if panel == nil {
            let p = GuidePanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = .statusBar + 1
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.contentView = FirstClickHostingView(rootView: GuideBar(model: model) { [weak self] o in self?.resolve(o) })
            panel = p
        }
        panel?.setFrame(frame, display: true)
        panel?.orderFrontRegardless()
    }
}

struct GuideBar: View {
    @ObservedObject var model: GuideModel
    let act: (GuideController.Outcome) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text("\(model.index)")
                .font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Circle().fill(NotchStyle.mint))
            Text(model.instruction)
                .font(.system(size: 14, weight: .medium)).foregroundStyle(.white)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentTransition(.opacity)
            Button { act(.doIt) } label: { pill("Do it for me", primary: true) }.buttonStyle(PressableStyle())
            Button { act(.skip) } label: { pill("Skip", primary: false) }.buttonStyle(PressableStyle())
            Button { act(.stop) } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.8))
                    .frame(width: 28, height: 28).background(Circle().fill(Color.white.opacity(0.12)))
            }
            .buttonStyle(PressableStyle()).help("Stop (Esc)")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(
            Capsule().fill(.ultraThinMaterial).environment(\.colorScheme, .dark)
                .overlay(Capsule().fill(Color.black.opacity(0.6)))
                .overlay(Capsule().stroke(Color.white.opacity(0.14)))
        )
        .shadow(color: .black.opacity(0.35), radius: 16, y: 6)
        .padding(4)
        .animation(NotchStyle.spring, value: model.instruction)
    }
}
