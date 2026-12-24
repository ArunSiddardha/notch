//
//  DemoRecorder.swift
//  Dev only (env-gated): records the whole screen, with Notch's own sound, to an .mp4 using ScreenCaptureKit.
//  Notch already holds the Screen Recording permission, so demos are filmed from inside the app.
//    NOTCH_RECORD=/path/demo.mp4  NOTCH_RECORD_SECONDS=120
//    NOTCH_ASK_SCRIPT="2|first question;;40|second question"   (seconds after launch | question)
//

import AppKit
import ScreenCaptureKit

@available(macOS 15.0, *)
final class DemoRecorder: NSObject, SCStreamDelegate, SCRecordingOutputDelegate {
    static let shared = DemoRecorder()
    private var stream: SCStream?
    private var output: SCRecordingOutput?
    private var died = false

    func record(to url: URL, seconds: Double, quitAfter: Bool) async {
        do {
            // Notch's windows may not be on screen yet right after launch: look again for a few seconds.
            var content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            for _ in 0..<12 where !content.applications.contains(where: { $0.processID == ProcessInfo.processInfo.processIdentifier }) {
                try? await Task.sleep(nanoseconds: 500_000_000)
                content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            }
            // Demo screen mode (NOTCH_DEMO_SCREEN=1512x982): film the display the demo rectangle sits on.
            let demoID: CGDirectDisplayID? = await MainActor.run { DemoScreen.size == nil ? nil : DemoScreen.screen.flatMap(DemoScreen.displayID(of:)) }
            guard let display = content.displays.first(where: { demoID != nil && $0.displayID == demoID }) ?? content.displays.first
            else { print("REC no display"); return }
            let ns = await MainActor.run { NSScreen.screens.first(where: {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.displayID
            }) }
            let scale = ns?.backingScaleFactor ?? 2
            let cfg = SCStreamConfiguration()
            cfg.width = Int(CGFloat(display.width) * scale)
            cfg.height = Int(CGFloat(display.height) * scale)
            // ... and only the demo rectangle (a MacBook-sized screen at the top centre), at full pixel density.
            if let ns, let demo = await MainActor.run(body: { ns.isDemoScreen ? DemoScreen.sourceRect(in: ns.frame) : nil }) {
                cfg.sourceRect = demo
                cfg.width = Int((demo.width * scale).rounded())
                cfg.height = Int((demo.height * scale).rounded())
                print("REC demo screen \(Int(demo.width))x\(Int(demo.height)) pt at \(Int(demo.minX)),\(Int(demo.minY))")
            }
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            cfg.showsCursor = ProcessInfo.processInfo.environment["NOTCH_TYPEWRITER_DEMO"] == nil
            cfg.capturesAudio = true
            cfg.excludesCurrentProcessAudio = false
            // Only Notch's own windows (the demo stage, the notch, drawings and cards) and only Notch's own sound:
            // whatever else is open on this Mac never reaches the video.
            let filter: SCContentFilter
            if let me = content.applications.first(where: { $0.processID == ProcessInfo.processInfo.processIdentifier }) {
                filter = SCContentFilter(display: display, including: [me], exceptingWindows: [])
            } else {
                print("REC cannot find own app")
                if quitAfter { await MainActor.run { NSApp.terminate(nil) } }      // never leave a demo copy running
                return
            }
            // A stream can die mid-take (a system prompt, a display hiccup): start a new segment file and keep going,
            // so one glitch never costs the rest of the take (demo-x.mp4, demo-x-part2.mp4, ...).
            let deadline = Date().addingTimeInterval(seconds)
            var part = 1
            while Date() < deadline {
                let target = part == 1 ? url : URL(fileURLWithPath: url.deletingPathExtension().path + "-part\(part).mp4")
                let s = SCStream(filter: filter, configuration: cfg, delegate: self)
                let oc = SCRecordingOutputConfiguration()
                oc.outputURL = target
                oc.outputFileType = .mp4
                oc.videoCodecType = .hevc
                let o = SCRecordingOutput(configuration: oc, delegate: self)
                try s.addRecordingOutput(o)
                died = false
                try await s.startCapture()
                stream = s; output = o
                print(String(format: "REC started %dx%d → %@ at %.1fs", cfg.width, cfg.height, target.path, seconds - deadline.timeIntervalSinceNow))
                while Date() < deadline && !died { try? await Task.sleep(nanoseconds: 250_000_000) }
                if died { part += 1; try? await Task.sleep(nanoseconds: 800_000_000); continue }
                try await s.stopCapture()
                print("REC stopped")
            }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        } catch {
            print("REC failed: \(error.localizedDescription)")
        }
        if quitAfter { await MainActor.run { NSApp.terminate(nil) } }
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) { print("REC finished") }
    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) { print("REC error \(error.localizedDescription)") }
    func stream(_ stream: SCStream, didStopWithError error: Error) { print("REC stream stopped: \(error.localizedDescription)"); died = true }
}
