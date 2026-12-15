//
//  CaptureModule.swift
//  Notch's eyes and camera, as commands the AI can use mid-task:
//  - capture.screenshot: a picture of the window you're in (or the whole screen), saved where macOS saves screenshots
//  - capture.record: a short screen recording (a few seconds), saved the same way
//  - capture.copy_file: put a file on the clipboard, so ⌘V attaches it to an email or chat
//  - camera.look: one photo from the Mac's camera, shown to the AI in its next look (read a recipe you hold up)
//  Nothing is uploaded anywhere by these commands; the camera is used only when the user asks.
//

import AppKit
import AVFoundation
import SwiftUI

/// Pictures a command took for the AI to see in its next round (the camera photo).
@MainActor
enum SeenImages {
    static var queue: [(data: Data, mediaType: String, label: String)] = []
    /// Image blocks for the next request, emptied once used.
    static func take() -> [JSON] {
        defer { queue = [] }
        return queue.flatMap { item -> [JSON] in
            [["type": "image", "source": ["type": "base64", "media_type": item.mediaType, "data": item.data.base64EncodedString()]],
             ["type": "text", "text": item.label]]
        }
    }
}

@MainActor
final class CaptureModule: NotchModule {
    let id = "capture"
    let title = "Capture"
    let symbol = "camera.viewfinder"
    var livePriority: Int { recordingUntil.map { $0 > Date() ? 25 : 0 } ?? 0 }
    var compactLeading: AnyView? {
        guard livePriority > 0 else { return nil }
        return AnyView(Image(systemName: "record.circle").foregroundStyle(.red).font(.system(size: 13, weight: .semibold)))
    }
    var compactTrailing: AnyView? { nil }
    var card: AnyView? { nil }
    var quiet: Bool { true }
    var glanceLine: String? { livePriority > 0 ? "Recording the screen" : nil }
    func start() {}

    @Published private var recordingUntil: Date?

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "capture.screenshot",
                          help: "Take a screenshot and save it as a file (returns its path). args: 'window' (the window the user is working in, the default) or 'screen'. Use it to attach a picture of something to an email or chat: then capture.copy_file and paste with cmd+v.") { a in
                await Self.screenshot(whole: a.lowercased().contains("screen"))
            },
            ModuleCommand(name: "capture.record",
                          help: "Record the screen for a few seconds and save it as a .mov (returns its path when done). args: seconds (1-30, default 3), add 'window' to record only the window the user is in. Use for 'make a 3 second recording of this and attach it'.") { [weak self] a in
                guard let self else { return "" }
                return await self.record(a)
            },
            ModuleCommand(name: "capture.copy_file",
                          help: "Put a file on the clipboard so cmd+v pastes it as an attachment (Mail, Gmail, Slack, Messages). args: the file's full path (e.g. from capture.screenshot). Then click into the message body and press_keys cmd+v.") { a in
                Self.copyFile(a.trimmingCharacters(in: .whitespacesAndNewlines))
            },
            ModuleCommand(name: "camera.look",
                          help: "Take one photo with the Mac's camera and look at it in your next round, e.g. a recipe, note or object the user holds up. ONLY when the user asks you to look at something they are showing the camera, never otherwise. args: what to look for (optional).") { a in
                await Self.look(a)
            },
        ]
    }

    // MARK: Screenshot

    /// Where macOS saves screenshots (the user may have changed it), else the Desktop.
    static var saveFolder: URL {
        if let p = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"), !p.isEmpty {
            let u = URL(fileURLWithPath: (p as NSString).expandingTildeInPath, isDirectory: true)
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
    }

    static func fileName(_ kind: String, _ ext: String) -> URL {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return saveFolder.appendingPathComponent("\(kind) \(f.string(from: Date())).\(ext)")
    }

    /// The front window of the app the user is working in: its id and bounds (global, top-left origin).
    static func targetWindow() -> (id: CGWindowID, bounds: CGRect)? {
        guard let pid = MacStep.target?.processIdentifier ?? NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for w in list where (w[kCGWindowOwnerPID as String] as? pid_t) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            if r.width > 80 && r.height > 60 { return (id, r) }
        }
        return nil
    }

    static func screenshot(whole: Bool) async -> String {
        guard CGPreflightScreenCaptureAccess() else { return "Can't take screenshots: Screen Recording isn't allowed for Notch." }
        let out = fileName("Notch Screenshot", "png")
        var args = ["-x", "-t", "png"]
        if !whole, let w = targetWindow() { args += ["-o", "-l\(w.id)"] }
        args.append(out.path)
        let ok = await run("/usr/sbin/screencapture", args)
        return ok && FileManager.default.fileExists(atPath: out.path)
            ? "Saved the screenshot: \(out.path)" : "The screenshot failed."
    }

    // MARK: Screen recording

    func record(_ a: String) async -> String {
        guard CGPreflightScreenCaptureAccess() else { return "Can't record: Screen Recording isn't allowed for Notch." }
        let secs = max(1, min(30, Int(a.components(separatedBy: CharacterSet.decimalDigits.inverted).first { !$0.isEmpty } ?? "") ?? 3))
        let out = Self.fileName("Notch Recording", "mov")
        var args = ["-x", "-v", "-V", "\(secs)"]
        if a.lowercased().contains("window"), let w = Self.targetWindow() {
            let r = w.bounds.integral
            args += ["-R", "\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))"]
        }
        args.append(out.path)
        recordingUntil = Date().addingTimeInterval(Double(secs))
        let ok = await Self.run("/usr/sbin/screencapture", args, timeout: Double(secs) + 15)
        recordingUntil = nil
        return ok && FileManager.default.fileExists(atPath: out.path)
            ? "Recorded \(secs) s: \(out.path)" : "The recording failed."
    }

    // MARK: Clipboard

    static func copyFile(_ path: String) -> String {
        let p = (path as NSString).expandingTildeInPath
        guard !p.isEmpty, FileManager.default.fileExists(atPath: p) else { return "No file at \(path)." }
        let pb = NSPasteboard.general
        pb.clearContents()
        guard pb.writeObjects([URL(fileURLWithPath: p) as NSURL]) else { return "Couldn't put it on the clipboard." }
        return "On the clipboard: click into the message body, then press_keys cmd+v to attach \(URL(fileURLWithPath: p).lastPathComponent)."
    }

    // MARK: Camera

    static func look(_ what: String) async -> String {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else { return "Camera access wasn't allowed." }
        default: return "The camera is off for Notch (System Settings → Privacy & Security → Camera)."
        }
        guard let jpeg = await CameraSnap.take() else { return "Couldn't get a picture from the camera." }
        let label = "Photo from the Mac's camera, just taken" + (what.isEmpty ? "." : " (the user wants you to look at: \(what)).")
            + " The user is holding it up to show you; read or describe what's in it as needed."
        SeenImages.queue.append((jpeg, "image/jpeg", label))
        return "Took a photo with the camera; you'll see it in your next look."
    }

    // MARK: Helpers

    @discardableResult
    static func run(_ tool: String, _ args: [String], timeout: Double = 20) async -> Bool {
        await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: tool)
                p.arguments = args
                do { try p.run() } catch { c.resume(returning: false); return }
                let deadline = Date().addingTimeInterval(timeout)
                while p.isRunning && Date() < deadline { usleep(50_000) }
                if p.isRunning { p.terminate(); c.resume(returning: false); return }
                c.resume(returning: p.terminationStatus == 0)
            }
        }
    }
}

/// One still from the default camera: start, let exposure settle (~0.8 s), keep a frame, stop.
final class CameraSnap: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "notch.camera.snap")
    private var started = Date()
    private var done: ((Data?) -> Void)?

    static func take() async -> Data? {
        let s = CameraSnap()
        return await withCheckedContinuation { c in s.run { c.resume(returning: $0) } }
    }

    private func run(_ finish: @escaping (Data?) -> Void) {
        guard let cam = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: cam) else { finish(nil); return }
        session.sessionPreset = .high
        guard session.canAddInput(input) else { finish(nil); return }
        session.addInput(input)
        let out = AVCaptureVideoDataOutput()
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        out.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(out) else { finish(nil); return }
        session.addOutput(out)
        var once = false
        done = { [weak self] d in
            guard !once else { return }
            once = true
            self?.session.stopRunning()
            finish(d)
        }
        queue.async { [weak self] in
            guard let self else { return }
            self.started = Date()
            self.session.startRunning()
            // never hang: give up after 6 s
            self.queue.asyncAfter(deadline: .now() + 6) { [weak self] in self?.done?(nil) }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard Date().timeIntervalSince(started) > 0.8, let done, let px = CMSampleBufferGetImageBuffer(sb) else { return }
        let ci = CIImage(cvPixelBuffer: px)
        let ctx = CIContext()
        guard let cg = ctx.createCGImage(ci, from: ci.extent) else { done(nil); return }
        let rep = NSBitmapImageRep(cgImage: cg)
        done(rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]))
    }
}

/// plan.show / plan.check: a checklist of a longer task, top right, ticked off as Notch works.
@MainActor
final class PlanModule: NotchModule {
    let id = "plan"
    let title = "Plan"
    let symbol = "checklist"
    var livePriority: Int { 0 }
    var compactLeading: AnyView? { nil }
    var compactTrailing: AnyView? { nil }
    var card: AnyView? { nil }
    var quiet: Bool { true }
    var glanceLine: String? { nil }
    func start() {}
    weak var overlay: OverlayController?

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "plan.show",
                          help: "For a task of 3 or more distinct parts (a multi-app job, a build, an order): show the plan as a checklist on screen first. args: the items separated by ' | ', each 2-6 words, e.g. 'Open the recipe | Make the Notes list | Order the groceries'. Put it in the same batch as the first real step. Not for one-step asks.") { [weak self] a in
                let items = a.split(separator: "|").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                guard items.count >= 2 else { return "Give at least two items." }
                self?.overlay?.showPlan(Array(items.prefix(8)))
                return "Plan on screen (\(min(items.count, 8)) items). Tick each with plan.check N as you finish it."
            },
            ModuleCommand(name: "plan.check",
                          help: "Tick the plan off up to item N (1-based) once it's done, in the batch that finishes it. args: N.") { [weak self] a in
                guard let n = Int(a.trimmingCharacters(in: .whitespacesAndNewlines)) else { return "Give the item number." }
                self?.overlay?.checkPlan(through: n)
                return "Ticked through \(n)."
            },
        ]
    }
}
