//
//  PermissionHealth.swift
//  A quiet check every time Home is open: if something Notch needs is off, one plain sentence says what still
//  works and what won't, with one Fix button for that one thing. Nothing shows when all is well. "Not now" hides
//  that item for a day. macOS asks about Screen Recording again from time to time; we say so, it isn't an error.
//

import AppKit
import AVFoundation
import SwiftUI

struct PermissionHealthStrip: View {
    private struct Issue { let id, icon, title, detail, fix: String; let run: () -> Void }

    @State private var tick = 0
    private var issue: Issue? {
        _ = tick
        let force = ProcessInfo.processInfo.environment["NOTCH_HEALTH_DEMO"]
        if AppDelegate.devRun && force == nil { return nil }
        let all: [(Bool, Issue)] = [
            (force == "claude" || (force == nil && SubscriptionClient.cliPath == nil),
             Issue(id: "claude", icon: "sparkles", title: "Sign in to Claude to get answers",
                   detail: "Notch answers through your Claude plan. Set up opens Terminal, installs Claude Code and signs you in.",
                   fix: "Set up") { ImportSetupModel().installClaude() }),
            (force == "screen" || (force == nil && !CGPreflightScreenCaptureAccess()),
             Issue(id: "screen", icon: "eye.slash", title: "I can't see your screen",
                   detail: "macOS checks on this every so often. Choose Allow and I'll see again. Until then I answer in words.",
                   fix: "Fix") { PermissionHelper.shared.show(.screenRecording) }),
            (force == "keys" || (force == nil && !CGPreflightListenEventAccess() && !AXIsProcessTrusted()),
             Issue(id: "keys", icon: "keyboard", title: "The ⌃⌥ shortcut is off",
                   detail: "macOS hasn't allowed Notch to notice the shortcut. Turn Notch on in Input Monitoring and it starts working right away.",
                   fix: "Fix") { _ = CGRequestListenEventAccess(); NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!) }),
            (force == "hands" || (force == nil && !AXIsProcessTrusted()),
             Issue(id: "hands", icon: "hand.raised.slash", title: "I can't click or type for you",
                   detail: "Explaining and drawing still work. Turn this on when you want me to do things for you.",
                   fix: "Fix") { PermissionHelper.shared.show(.accessibility) }),
            (force == "mic" || (force == nil && AVCaptureDevice.authorizationStatus(for: .audio) == .denied),
             Issue(id: "mic", icon: "mic.slash", title: "The microphone is off",
                   detail: "Typing still works. Turn the mic on to talk to me.",
                   fix: "Fix") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!) }),
        ]
        return all.first { $0.0 && !Self.snoozed($0.1.id) }?.1
    }

    private static func snoozed(_ id: String) -> Bool {
        let t = UserDefaults.standard.double(forKey: "healthSnooze." + id)
        return t > 0 && Date().timeIntervalSince1970 - t < 86_400
    }

    var body: some View {
        Group {
            if let i = issue {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: i.icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(NotchStyle.amber)
                        .frame(width: 28, height: 28).background(Circle().fill(NotchStyle.amber.opacity(0.15)))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(i.title).font(.notch(13, .semibold)).foregroundStyle(.white)
                        Text(i.detail).font(.notch(11.5)).foregroundStyle(.white.opacity(0.6)).fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 6)
                    VStack(alignment: .trailing, spacing: 6) {
                        Button(i.fix) { i.run() }.buttonStyle(.borderedProminent).controlSize(.small)
                        Button("Not now") {
                            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "healthSnooze." + i.id)
                            withAnimation(NotchStyle.spring) { tick += 1 }
                        }
                        .buttonStyle(.plain).font(.notch(11, .medium)).foregroundStyle(.white.opacity(0.5))
                    }
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.06)))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(NotchStyle.amber.opacity(0.25), lineWidth: 1))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        // re-check while Home is open (a permission switched on in System Settings clears the strip by itself)
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in tick += 1 }
    }
}
