//
//  MirrorModule.swift
//  "How do I look?" before a call: a small mirror slides out under the notch with the camera, flipped like a
//  real mirror, in a Liquid Glass frame. The camera runs only while the mirror is open (the green light shows
//  it) and stops when it closes: × , click elsewhere is not needed, it closes itself after 60 s. Camera
//  permission is asked the first time only. Nothing is recorded or saved. Our own design.
//

import AppKit
@preconcurrency import AVFoundation
import SwiftUI

@MainActor
final class MirrorModule: NotchModule {
    static weak var shared: MirrorModule?
    let id = "mirror"
    let title = "Mirror"
    let symbol = "person.crop.square"
    var livePriority: Int { 0 }
    var compactLeading: AnyView? { nil }
    var compactTrailing: AnyView? { nil }
    var card: AnyView? { nil }
    var quiet: Bool { true }
    func start() {}

    init() { Self.shared = self }

    var commands: [ModuleCommand] {
        [ModuleCommand(name: "mirror.show", help: "Show a small camera mirror under the notch so the user can check how they look (before a call). args: none.") { _ in
            await MirrorPanel.shared.toggle()
        }]
    }
}

@MainActor
final class MirrorPanel {
    static let shared = MirrorPanel()
    private var panel: NSPanel?
    private var session: AVCaptureSession?
    private var closeTask: Task<Void, Never>?

    @discardableResult
    func toggle() async -> String {
        if panel?.isVisible == true { close(); return "Mirror closed." }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else { return "Camera access wasn't allowed." }
        default:
            if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") { NSWorkspace.shared.open(u) }
            return "Notch isn't allowed to use the camera. I opened the setting: switch Notch on under Camera."
        }
        guard let cam = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: cam) else {
            return "No camera found."
        }
        let s = AVCaptureSession()
        s.sessionPreset = .medium                                  // a mirror doesn't need 4K; keeps memory low
        guard s.canAddInput(input) else { return "The camera is busy." }
        s.addInput(input)
        session = s
        show(MirrorView(session: s) { [weak self] in self?.close() })
        DispatchQueue.global(qos: .userInitiated).async { s.startRunning() }
        closeTask?.cancel()
        closeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            if !Task.isCancelled { self?.close() }
        }
        return "Here's your mirror. It closes by itself in a minute."
    }

    func close() {
        closeTask?.cancel()
        let s = session; session = nil
        DispatchQueue.global(qos: .userInitiated).async { s?.stopRunning() }     // the camera light goes off
        panel?.orderOut(nil)
        panel?.contentView = nil
    }

    private func show(_ v: MirrorView) {
        if panel == nil {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.level = .statusBar; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]; p.hidesOnDeactivate = false
            panel = p
        }
        guard let panel, let screen = NSScreen.main else { return }
        let host = NSHostingView(rootView: v)
        host.frame.size = host.fittingSize
        panel.contentView = host
        let s = host.fittingSize
        let top = screen.frame.maxY - (screen.safeAreaInsets.top > 0 ? screen.safeAreaInsets.top : 24) - 8
        panel.setFrame(NSRect(x: screen.frame.midX - s.width / 2, y: top - s.height, width: s.width, height: s.height), display: true)
        panel.orderFrontRegardless()
    }
}

private struct MirrorView: View {
    let session: AVCaptureSession
    let close: () -> Void
    var body: some View {
        ZStack(alignment: .topTrailing) {
            CameraPreview(session: session)
                .frame(width: 320, height: 200)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 24, height: 24).notchGlass(Circle(), interactive: true)
            }.buttonStyle(.plain).padding(8).help("Close the mirror").accessibilityLabel("Close the mirror")
        }
        .padding(6)
        .notchGlass(cornerRadius: 22)
        .padding(10)
    }
}

/// The live camera, flipped horizontally like a mirror.
private struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        let l = AVCaptureVideoPreviewLayer(session: session)
        l.videoGravity = .resizeAspectFill
        if let c = l.connection, c.isVideoMirroringSupported { c.automaticallyAdjustsVideoMirroring = false; c.isVideoMirrored = true }
        l.frame = v.bounds
        l.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        v.layer = l
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}
