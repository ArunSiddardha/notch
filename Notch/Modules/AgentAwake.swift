//
//  AgentAwake.swift
//  While a background agent runs, the Mac doesn't fall asleep half-way through its work; the screen may still
//  turn off. One system assertion is held while at least one agent runs, released the moment the last one ends
//  (done, failed or stopped; the release sits on the process-exit path, so every path lets go), and never held
//  longer than 4 hours in one go. Our own design.
//

import Foundation
import IOKit.pwr_mgt

@MainActor
enum AgentAwake {
    private static var holders: Set<UUID> = []
    private static var assertion: IOPMAssertionID = 0
    private static var since: Date?

    static func hold(_ id: UUID) {
        holders.insert(id)
        guard assertion == 0 else { return }
        var a: IOPMAssertionID = 0
        if IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                       "Notch: a background agent is working" as CFString, &a) == kIOReturnSuccess {
            assertion = a; since = Date()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 4 * 3600 * 1_000_000_000)
                if let s = since, Date().timeIntervalSince(s) >= 4 * 3600 - 5 { holders.removeAll(); let_go() }
            }
        }
    }

    static func release(_ id: UUID) {
        holders.remove(id)
        if holders.isEmpty { let_go() }
    }

    static var holding: Bool { assertion != 0 }

    private static func let_go() {
        guard assertion != 0 else { return }
        IOPMAssertionRelease(assertion); assertion = 0; since = nil
    }
}
