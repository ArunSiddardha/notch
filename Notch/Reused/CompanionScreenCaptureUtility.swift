//
//  CompanionScreenCaptureUtility.swift
//  leanring-buddy
//
//  Standalone screenshot capture for the companion voice flow.
//  Decoupled from the legacy ScreenshotManager so the companion mode
//  can capture screenshots independently without session state.
//

import AppKit
import ScreenCaptureKit

struct CompanionScreenCapture {
    let imageData: Data
    let label: String
    let isCursorScreen: Bool
    let displayWidthInPoints: Int
    let displayHeightInPoints: Int
    let displayFrame: CGRect
    let screenshotWidthInPixels: Int
    let screenshotHeightInPixels: Int
    /// Notch: the same moment at one pixel per point (or better), for reading text and for finding marks again. A tall or
    /// very wide monitor is shrunk a lot for the model; small text is only readable here.
    let sharpData: Data
    let sharpWidth: Int
}

@MainActor
enum CompanionScreenCaptureUtility {

    /// Captures all connected displays as JPEG data, labeling each with
    /// whether the user's cursor is on that screen. This gives the AI
    /// full context across multiple monitors.
    static func captureAllScreensAsJPEG(excludingBundleIDs privateBundleIDs: Set<String> = []) async throws -> [CompanionScreenCapture] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)

        guard !content.displays.isEmpty else {
            throw NSError(domain: "CompanionScreenCapture", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "No display available for capture"])
        }

        let mouseLocation = NSEvent.mouseLocation

        // Exclude all windows belonging to this app so the AI sees
        // only the user's content, not our overlays or panels.
        let ownBundleIdentifier = Bundle.main.bundleIdentifier
        // Notch change: also drop windows of private apps (messages, mail,
        // password managers) so they never leave the Mac.
        let ownAppWindows = content.windows.filter { window in
            let id = window.owningApplication?.bundleIdentifier
            if id == ownBundleIdentifier, window.title == DemoStage.title { return false }   // the demo stage is "the user's screen"
            return id == ownBundleIdentifier || (id.map { privateBundleIDs.contains($0) } ?? false)
        }

        // Build a lookup from display ID to NSScreen so we can use AppKit-coordinate
        // frames instead of CG-coordinate frames. NSEvent.mouseLocation and NSScreen.frame
        // both use AppKit coordinates (bottom-left origin), while SCDisplay.frame uses
        // Core Graphics coordinates (top-left origin). On multi-display setups, the Y
        // origins differ for secondary displays, which breaks cursor-contains checks
        // and downstream coordinate conversions.
        var nsScreenByDisplayID: [CGDirectDisplayID: NSScreen] = [:]
        for screen in NSScreen.screens {
            if let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID {
                nsScreenByDisplayID[screenNumber] = screen
            }
        }

        // Sort displays so the cursor screen is always first
        let sortedDisplays = content.displays.sorted { displayA, displayB in
            let frameA = nsScreenByDisplayID[displayA.displayID]?.frame ?? displayA.frame
            let frameB = nsScreenByDisplayID[displayB.displayID]?.frame ?? displayB.frame
            let aContainsCursor = frameA.contains(mouseLocation)
            let bContainsCursor = frameB.contains(mouseLocation)
            if aContainsCursor != bContainsCursor { return aContainsCursor }
            return false
        }

        var capturedScreens: [CompanionScreenCapture] = []

        for (displayIndex, display) in sortedDisplays.enumerated() {
            // Use NSScreen.frame (AppKit coordinates, bottom-left origin) so
            // displayFrame is in the same coordinate system as NSEvent.mouseLocation
            // and the overlay window's screenFrame in BlueCursorView.
            let realFrame = nsScreenByDisplayID[display.displayID]?.frame
                ?? CGRect(x: display.frame.origin.x, y: display.frame.origin.y,
                          width: CGFloat(display.width), height: CGFloat(display.height))
            let isCursorScreen = realFrame.contains(mouseLocation)

            let filter = SCContentFilter(display: display, excludingWindows: ownAppWindows)

            let configuration = SCStreamConfiguration()
            // Notch change: in demo screen mode (NOTCH_DEMO_SCREEN) "the screen" is the MacBook-sized demo
            // rectangle, so the model sees only it and every mark it places lands inside it.
            var displayFrame = realFrame
            if let ns = nsScreenByDisplayID[display.displayID], ns.isDemoScreen {
                displayFrame = ns.notchFrame
                configuration.sourceRect = DemoScreen.sourceRect(in: realFrame)
            }
            let maxDimension = 1600
            let demo = displayFrame != realFrame
            let aspectRatio = demo ? displayFrame.width / displayFrame.height : CGFloat(display.width) / CGFloat(display.height)
            if demo ? displayFrame.width >= displayFrame.height : display.width >= display.height {
                configuration.width = maxDimension
                configuration.height = Int(CGFloat(maxDimension) / aspectRatio)
            } else {
                configuration.height = maxDimension
                configuration.width = Int(CGFloat(maxDimension) * aspectRatio)
            }

            let modelSize = CGSize(width: configuration.width, height: configuration.height)
            let sharper = max(1, displayFrame.width / modelSize.width)
            configuration.width = Int((modelSize.width * sharper).rounded()); configuration.height = Int((modelSize.height * sharper).rounded())
            let sharp = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            configuration.width = Int(modelSize.width); configuration.height = Int(modelSize.height)
            guard let sharpData = NSBitmapImageRep(cgImage: sharp).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { continue }
            var jpegData = sharpData
            if sharper > 1.01 {
                guard let c = CGContext(data: nil, width: configuration.width, height: configuration.height, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
                c.interpolationQuality = .high
                c.draw(sharp, in: CGRect(origin: .zero, size: modelSize))
                guard let small = c.makeImage(), let d = NSBitmapImageRep(cgImage: small).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { continue }
                jpegData = d
            }

            let screenLabel: String
            if sortedDisplays.count == 1 {
                screenLabel = "user's screen (cursor is here)"
            } else if isCursorScreen {
                screenLabel = "screen \(displayIndex + 1) of \(sortedDisplays.count) — cursor is on this screen (primary focus)"
            } else {
                screenLabel = "screen \(displayIndex + 1) of \(sortedDisplays.count) — secondary screen"
            }

            capturedScreens.append(CompanionScreenCapture(
                imageData: jpegData,
                label: screenLabel,
                isCursorScreen: isCursorScreen,
                displayWidthInPoints: Int(displayFrame.width),
                displayHeightInPoints: Int(displayFrame.height),
                displayFrame: displayFrame,
                screenshotWidthInPixels: configuration.width,
                screenshotHeightInPixels: configuration.height,
                sharpData: sharpData,
                sharpWidth: sharp.width
            ))
        }

        guard !capturedScreens.isEmpty else {
            throw NSError(domain: "CompanionScreenCapture", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: "Failed to capture any screen"])
        }

        return capturedScreens
    }
}
