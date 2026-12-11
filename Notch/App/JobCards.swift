//
//  JobCards.swift
//  When a background agent finishes, a card slides out under the notch: what it made (a short summary), the files
//  with Open / Show in Finder, which apps it was allowed to use, and next steps that continue the same work.
//  It stays while the mouse is on it, tucks away after 20 s (the job stays in the Agents card), and never takes
//  focus from the user's app. Our own design.
//

import AppKit
import QuickLookThumbnailing
import SwiftUI

@MainActor
final class JobCards {
    static let shared = JobCards()
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?
    private let model = JobCardModel()
    /// Where the island's answer card ends (set by the app), so the finish card sits below it.
    var islandBottom: (() -> CGFloat?)?

    /// Show the finish card for a job (called from AgentsModule.onDone).
    func show(_ job: AgentJob, agents: AgentsModule) {
        model.job = job
        model.agents = agents
        model.onClose = { [weak self] in self?.hide() }
        model.onHover = { [weak self] inside in inside ? self?.hideTask?.cancel() : self?.scheduleHide(after: 8) }
        if panel == nil { panel = makePanel() }
        guard let panel, let screen = NSScreen.main else { return }
        let size = NSSize(width: 360, height: 10)
        panel.setContentSize(size)
        let host = NSHostingView(rootView: JobDoneCard(model: model))
        host.frame.size = host.fittingSize
        panel.contentView = host
        let h = host.fittingSize.height
        let f = screen.notchFrame
        var top = f.maxY - (screen.safeAreaInsets.top > 0 ? screen.safeAreaInsets.top : 24) - 10
        if let b = islandBottom?() { top = min(top, b - 12) }          // never under an open answer card
        panel.setFrame(NSRect(x: f.midX - 180, y: top - h, width: 360, height: h), display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { c in c.duration = 0.28; panel.animator().alphaValue = AppDelegate.hidden ? 0 : 1 }   // test copies stay invisible
        Sounds.play(job.state == .done ? .agentDone : .needsApproval)   // background: Full mode only, rate-limited
        scheduleHide(after: 20)
    }

    func hide() {
        hideTask?.cancel()
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup({ c in c.duration = 0.25; panel.animator().alphaValue = 0 },
                                            completionHandler: { panel.orderOut(nil) })
    }

    private func scheduleHide(after s: Double) {
        hideTask?.cancel()
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(s * 1e9))
            if !Task.isCancelled { self?.hide() }
        }
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.hidesOnDeactivate = false
        return p
    }
}

@MainActor
final class JobCardModel: ObservableObject {
    @Published var job: AgentJob?
    weak var agents: AgentsModule?
    var onClose: (() -> Void)?
    var onHover: ((Bool) -> Void)?
}

private struct JobDoneCard: View {
    @ObservedObject var model: JobCardModel
    private let mint = NotchStyle.mint          // done (IslandTone language)
    private let amber = NotchStyle.amber          // needs you

    var body: some View {
        if let j = model.job {
            VStack(alignment: .leading, spacing: 10) {
                // header: ✓ title · took 4 min · ×
                HStack(spacing: 9) {
                    Image(systemName: j.state == .done ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .symbolRenderingMode(.palette).foregroundStyle(.white, j.state == .done ? mint : amber)
                        .font(.notch(20))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(j.title).font(.notch(13, .semibold)).foregroundStyle(.white).lineLimit(1)
                        Text((j.state == .done ? "Done · took \(Self.took(j))" : "Didn't finish · \(Self.took(j))")
                             + (AppSettings.shared.showTokenUse ? j.usage.map { " · \(TokenUsage.k($0.total)) tokens" + ($0.cost > 0 ? String(format: " · ≈$%.2f", $0.cost) : "") } ?? "" : ""))
                            .font(.notch(11)).foregroundStyle(.white.opacity(0.5))
                    }
                    Spacer()
                    Button { model.onClose?() } label: {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.7))
                            .frame(width: 22, height: 22).background(Circle().fill(Color.white.opacity(0.1)))
                    }.buttonStyle(.plain).help("Close").accessibilityLabel("Close")
                }
                if !j.summary.isEmpty {
                    Text(j.summary).font(.notch(12)).foregroundStyle(.white.opacity(0.82))
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
                if let n = j.needs {
                    Label(n, systemImage: "hand.raised.fill").font(.system(size: 11, weight: .medium))
                        .foregroundStyle(amber).fixedSize(horizontal: false, vertical: true)
                }
                // files it made
                if !j.files.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(j.files.prefix(4), id: \.self) { f in
                            HStack(spacing: 8) {
                                FileThumb(url: f)
                                Text(f.lastPathComponent).font(.notch(12, .medium)).foregroundStyle(.white).lineLimit(1)
                                Spacer(minLength: 4)
                                Button("Open") { NSWorkspace.shared.open(f) }
                                    .buttonStyle(.plain).font(.notch(12, .semibold)).foregroundStyle(mint)
                                Button { NSWorkspace.shared.activateFileViewerSelecting([f]) } label: {
                                    Image(systemName: "folder").font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
                                }.buttonStyle(.plain).help("Show in Finder").accessibilityLabel("Show in Finder")
                            }
                            .padding(.horizontal, 8).frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.06)))
                        }
                    }
                }
                if !j.access.isEmpty {
                    Label("Used: \(j.access)", systemImage: "link").font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.4)).lineLimit(1)
                }
                // next steps: continue the same work in the same folder
                if !j.next.isEmpty, let agents = model.agents {
                    HStack(spacing: 6) {
                        ForEach(Array(j.next.prefix(2).enumerated()), id: \.offset) { i, s in
                            Button {
                                agents.start(s, in: j.folder, title: j.title)
                                model.onClose?()
                            } label: {
                                Text(s).font(.notch(12, .semibold)).lineLimit(1)
                                    .foregroundStyle(i == 0 ? .white : .white.opacity(0.9))
                                    .padding(.horizontal, 11).frame(height: 24)
                                    .background(NotchCut().fill(i == 0 ? NotchStyle.accent : Color.white.opacity(0.1)))
                            }.buttonStyle(.plain)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(12)
            .frame(width: 340, alignment: .leading)
            .notchGlass(cornerRadius: 16)
            .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
            .padding(10)
            .onHover { model.onHover?($0) }
        }
    }

    static func took(_ j: AgentJob) -> String {
        let s = Int((j.ended ?? Date()).timeIntervalSince(j.started))
        return s < 60 ? "\(s) s" : "\(s / 60) min"
    }
}

/// A real preview of the file (Quick Look: the page it built, the first slide, the image), falling back to its icon.
private struct FileThumb: View {
    let url: URL
    @State private var thumb: NSImage?
    var body: some View {
        Group {
            if let t = thumb {
                Image(nsImage: t).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 34, height: 26).clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(Color.white.opacity(0.15)))
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 24, height: 24).frame(width: 34)
            }
        }
        .task {
            let r = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 68, height: 52), scale: 2, representationTypes: .thumbnail)
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: r) { thumb = rep.nsImage }
        }
    }
}
