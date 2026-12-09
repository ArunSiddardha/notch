//
//  TerminalAccess.swift
//  N47: code.send needs Automation permission for Notch → Terminal, but macOS never showed Arun the prompt
//  (the script just ran and failed silently, e.g. on a stored "no" from an older signing identity).
//  This asks macOS properly (AEDeterminePermissionToAutomateTarget with askUserIfNeeded), says what happened in
//  plain words, and opens Privacy & Security › Automation when the answer was "no". Our own design.
//

import AppKit
import CoreServices
import SwiftUI

enum TerminalAccess {
    static let bundleID = "com.apple.Terminal"

    /// Ask macOS (shows its prompt if it hasn't been answered). Blocks while the prompt is up: call off the main thread.
    nonisolated static func request() -> (ok: Bool, text: String) {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else {
            return (false, "Open Terminal first, then press Allow again (macOS only asks about apps that are running).")
        }
        var target = AEAddressDesc()
        let id = Array(bundleID.utf8)
        guard AECreateDesc(typeApplicationBundleID, id, id.count, &target) == noErr else { return (false, "Couldn't reach Terminal.") }
        defer { AEDisposeDesc(&target) }
        let r = AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, true)
        return describe(r)
    }

    nonisolated static func describe(_ r: OSStatus) -> (ok: Bool, text: String) {
        switch Int(r) {
        case Int(noErr): return (true, "Allowed. Notch can send messages to your Claude Code sessions in Terminal.")
        case -1743: return (false, "macOS has this turned off. In Privacy & Security › Automation, switch on Terminal under Notch.")
        case -1744: return (false, "macOS will ask the next time Notch sends a message.")
        case -600: return (false, "Open Terminal first, then press Allow again.")
        default: return (false, "macOS answered with error \(r).")
        }
    }

    static func openAutomationSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") { NSWorkspace.shared.open(u) }
    }
}

/// Settings › Claude Code: one row to allow Notch to type into Claude Code sessions in Terminal.
struct TerminalAccessRow: View {
    @State private var status = ""
    @State private var asking = false
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("Send messages to Claude Code in Terminal")
                Spacer(minLength: 8)
                Button(asking ? "Asking…" : "Allow…") {
                    asking = true
                    DispatchQueue.global(qos: .userInitiated).async {
                        let r = TerminalAccess.request()
                        DispatchQueue.main.async {
                            asking = false; status = r.text
                            if !r.ok && r.text.contains("Privacy & Security") { TerminalAccess.openAutomationSettings() }
                        }
                    }
                }
                .disabled(asking)
            }
            Text(status.isEmpty ? "Needed when you ask Notch to tell a Claude Code session something. macOS asks once." : status)
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}
