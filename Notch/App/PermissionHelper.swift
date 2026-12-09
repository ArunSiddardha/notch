//
//  PermissionHelper.swift
//  The easiest possible permission flow: open the exact System Settings pane, then
//  float a small card right next to the Settings window with Notch's icon that the
//  user simply DRAGS into the list ("pull it in"). Notch watches for the switch to
//  turn on, shows a tick, and closes the card by itself. No file browser.
//  macOS 27.3 and later: dragging into the list no longer works and the Accessibility list is now
//  "System & App Protection Override", so the card shows three numbered steps (click +, choose Notch,
//  switch it on) and suggests Choose Apps + Ask First instead of the whole Mac.
//

import AppKit
import SwiftUI

@MainActor
final class PermissionHelper {
    enum Kind {
        case accessibility, screenRecording
        var pane: String {
            switch self {
            case .accessibility: return "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
            case .screenRecording: return "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
            }
        }
        var title: String { self == .accessibility ? "Let Notch click and type" : "Let Notch see your screen" }
        /// The list's name as this macOS shows it. Checks the minor version: 27.0–27.2 and 27.3 differ.
        var listName: String {
            if self == .accessibility {
                if PermissionHelper.plusOnly { return "System & App Protection Override" }
                return ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 ? "Device Control and Data Access" : "Accessibility"
            }
            return "Screen & System Audio Recording"
        }
        var granted: Bool { self == .accessibility ? AXIsProcessTrusted() : CGPreflightScreenCaptureAccess() }
    }

    static let shared = PermissionHelper()
    /// macOS 27.3+: apps are added only with the + button (drag-in stopped working), and the prompt APIs
    /// no longer show anything useful, so Notch opens Settings directly.
    nonisolated static var plusOnly: Bool {
        if ProcessInfo.processInfo.environment["NOTCH_PLUS_ONLY"] == "1" { return true }
        return ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0))
    }
    private var panel: NSPanel?
    private var timer: Timer?
    private let model = HelperModel()

    /// Open Settings at the right list and show the drag-in card beside it. `done` runs when granted.
    func show(_ kind: Kind, preview: Bool = false, done: (() -> Void)? = nil) {
        if kind.granted && !preview { done?(); return }
        if Self.plusOnly {
            // nothing to prompt: Settings is the only way in
        } else if kind == .accessibility {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: false] as CFDictionary)
        } else {
            _ = CGRequestScreenCaptureAccess()
        }
        NSWorkspace.shared.open(URL(string: kind.pane)!)
        model.kind = kind
        model.granted = false
        // Wait a moment for System Settings to appear, then sit beside it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in self?.place() }
        timer?.invalidate()
        let t = Timer(timeInterval: 0.6, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if kind.granted && !preview {
                    self.model.granted = true
                    Sounds.play(.permissionOK)
                    self.timer?.invalidate(); self.timer = nil
                    done?()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { self.close() }
                } else {
                    self.place()   // keep beside Settings if the user moves it
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func close() {
        timer?.invalidate(); timer = nil
        panel?.orderOut(nil); panel = nil
    }

    /// Put the card just right of the System Settings window (or bottom-centre if it can't be found).
    private func place() {
        let size = CGSize(width: 300, height: PermissionHelper.plusOnly ? 220 : 190)
        var frame = CGRect(x: (NSScreen.main?.frame.midX ?? 800) - size.width / 2, y: 120, width: size.width, height: size.height)
        if let s = settingsWindowFrame() {
            let screen = NSScreen.screens.first { $0.frame.intersects(s) } ?? NSScreen.main!
            var x = s.maxX + 14
            if x + size.width > screen.frame.maxX - 8 { x = s.minX - size.width - 14 }
            frame.origin = CGPoint(x: max(screen.frame.minX + 8, x), y: s.minY + 24)
        }
        if panel == nil {
            let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.contentView = FirstClickHostingView(rootView: HelperCard(model: model) { [weak self] in self?.close() })
            panel = p
        }
        if panel?.frame.origin != frame.origin { panel?.setFrame(frame, display: true, animate: panel?.isVisible == true) }
        panel?.orderFrontRegardless()
    }

    /// System Settings' window, in AppKit (bottom-left) coordinates.
    private func settingsWindowFrame() -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        guard let w = list.first(where: { ($0[kCGWindowOwnerName as String] as? String) == "System Settings" && ($0[kCGWindowLayer as String] as? Int) == 0 }),
              let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let x = b["X"] ?? 0, y = b["Y"] ?? 0, width = b["Width"] ?? 0, height = b["Height"] ?? 0
        return CGRect(x: x, y: primaryH - y - height, width: width, height: height)
    }
}

@MainActor
final class HelperModel: ObservableObject {
    @Published var kind: PermissionHelper.Kind = .accessibility
    @Published var granted = false
}

private struct HelperCard: View {
    @ObservedObject var model: HelperModel
    let close: () -> Void
    @State private var nudge = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(model.granted ? "All set" : model.kind.title)
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.7))
                        .frame(width: 22, height: 22).background(Circle().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
            }
            if model.granted {
                HStack(spacing: 10) {
                    DoneTick(size: 30)
                    Text("Notch is switched on. You can close Settings.").font(.system(size: 13)).foregroundStyle(.white.opacity(0.85))
                }
                .transition(.scale.combined(with: .opacity))
            } else if PermissionHelper.plusOnly {
                VStack(alignment: .leading, spacing: 8) {
                    stepRow(1, "Click **+** under \(model.kind.listName)")
                    stepRow(2, "Choose **Notch** in Applications")
                    stepRow(3, model.kind == .accessibility ? "Pick **Choose Apps** and **Ask First**" : "Switch **Notch** on")
                }
                Label("I'll notice and carry on by myself", systemImage: "sparkles")
                    .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.55))
            } else {
                HStack(spacing: 14) {
                    DraggableAppIcon()
                        .frame(width: 64, height: 64)
                        .offset(x: nudge ? -8 : 0)
                        .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: nudge)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Drag me into the list")
                            .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.white)
                        Text("under \(model.kind.listName), then switch Notch on.")
                            .font(.system(size: 12)).foregroundStyle(.white.opacity(0.65))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Label("I'll notice and carry on by myself", systemImage: "sparkles")
                    .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.55))
            }
        }
        .padding(16)
        .frame(width: 300, height: PermissionHelper.plusOnly ? 220 : 190, alignment: .topLeading)
        .notchGlass(RoundedRectangle(cornerRadius: 22, style: .continuous), fallback: Color(white: 0.08).opacity(0.96))
        .animation(.spring(duration: 0.4, bounce: 0.25), value: model.granted)
        .onAppear { nudge = true }
    }

    private func stepRow(_ n: Int, _ text: LocalizedStringKey) -> some View {
        HStack(spacing: 10) {
            Text("\(n)").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                .frame(width: 22, height: 22).background(Circle().fill(NotchStyle.brand))
            Text(text).font(.system(size: 13)).foregroundStyle(.white.opacity(0.88))
            Spacer(minLength: 0)
        }
    }
}

/// Notch's app icon that can be dragged out as the app itself (System Settings accepts it in the list).
private struct DraggableAppIcon: NSViewRepresentable {
    func makeNSView(context: Context) -> DragIconView { DragIconView() }
    func updateNSView(_ v: DragIconView, context: Context) {}
}

final class DragIconView: NSView, NSDraggingSource {
    private let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)

    override func draw(_ dirtyRect: NSRect) { icon.draw(in: bounds) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func mouseDown(with e: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
        item.setDraggingFrame(bounds, contents: icon)
        beginDraggingSession(with: [item], event: e, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}
