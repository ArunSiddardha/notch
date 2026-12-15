//
//  Updater.swift
//  Automatic updates with Sparkle (MIT). Notch checks the signed feed at arunsiddardha.github.io/notch/appcast.xml
//  every 6 hours, downloads a new version in the background, checks its EdDSA signature and Apple's notarization,
//  and installs it when Notch next quits or relaunches. "Check for updates" in Settings checks now.
//  Not started for dev and test runs (Debug builds, NOTCH_* test hooks), so tests never update themselves.
//

import Foundation
import Sparkle

@MainActor
final class Updater: NSObject, ObservableObject {
    static let shared = Updater()
    private var controller: SPUStandardUpdaterController?
    @Published var automatic = true

    var isRunning: Bool { controller != nil }

    func start() {
        guard controller == nil else { return }
        let env = ProcessInfo.processInfo.environment
        #if DEBUG
        if env["NOTCH_UPDATER"] != "1" { return }
        #endif
        if env.keys.contains(where: { $0.hasPrefix("NOTCH_") && $0 != "NOTCH_UPDATER" && $0 != "NOTCH_LOG" }) { return }
        let c = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        controller = c
        automatic = c.updater.automaticallyDownloadsUpdates
    }

    /// Settings button: check now, with Sparkle's own window for the result.
    func checkNow() {
        if controller == nil { start() }
        controller?.checkForUpdates(nil)
    }

    func setAutomatic(_ on: Bool) {
        controller?.updater.automaticallyDownloadsUpdates = on
        controller?.updater.automaticallyChecksForUpdates = true
        automatic = on
    }
}
