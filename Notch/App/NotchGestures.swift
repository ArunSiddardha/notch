//
//  NotchGestures.swift
//  Swipe on the closed notch: two fingers sideways = next / previous track (once per swipe), up / down = volume
//  (the existing volume HUD shows it). Only while the notch is closed and the pointer is on it, so scrolling
//  inside the open panel works as before. A mouse wheel does volume only. Local event monitor: it sees only
//  events aimed at Notch's own window, never other apps'. Our own design.
//

import AppKit
import AudioToolbox
import CoreAudio

@MainActor
enum NotchGestures {
    enum Action: Equatable { case next, previous, volume(Float), none }

    private static var monitor: Any?
    private static var accX: CGFloat = 0, accY: CGFloat = 0
    private static var firedThisSwipe = false

    static var enabled: Bool { UserDefaults.standard.object(forKey: "notchGestures") as? Bool ?? true }

    static func install(window: NSWindow, closed: @escaping () -> Bool) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { e in
            MainActor.assumeIsolated {
                guard enabled, e.window === window, closed() else { return e }
                return handle(e) ? nil : e
            }
        }
    }

    /// true when the event was used.
    private static func handle(_ e: NSEvent) -> Bool {
        if e.momentumPhase != [] { return true }           // the glide after a swipe: swallow it, never a second skip
        if e.phase == .began || e.phase == .mayBegin { accX = 0; accY = 0; firedThisSwipe = false }
        let trackpad = e.hasPreciseScrollingDeltas
        // treat "natural" and classic scrolling the same: fingers left is always left
        let sign: CGFloat = e.isDirectionInvertedFromDevice ? 1 : -1
        let dx = e.scrollingDeltaX * sign * (trackpad ? 1 : 8), dy = e.scrollingDeltaY * sign * (trackpad ? 1 : 8)
        accX += dx; accY += dy
        let a = classify(accX: accX, accY: accY, trackpad: trackpad, fired: firedThisSwipe)
        switch a {
        case .next, .previous:
            firedThisSwipe = true; accX = 0; accY = 0
            Task { _ = await ModuleCenter.shared.run(a == .next ? "music.next" : "music.previous", args: "") }
        case .volume(let step):
            accY = 0
            nudgeVolume(step)
        case .none: break
        }
        if e.phase == .ended || e.phase == .cancelled { accX = 0; accY = 0; firedThisSwipe = false }
        // swallow the swipe's events so nothing behind the notch scrolls
        return a != .none || abs(accX) > 4 || abs(accY) > 4 || e.phase != []
    }

    /// Pure decision, so it can be tested: a sideways swipe past 60 pt (once per swipe) changes track; every 14 pt
    /// up or down moves the volume 4%. Sideways must clearly dominate, so a slightly diagonal scroll is volume.
    static func classify(accX: CGFloat, accY: CGFloat, trackpad: Bool, fired: Bool) -> Action {
        if trackpad, !fired, abs(accX) > 60, abs(accX) > abs(accY) * 2 {
            return accX < 0 ? .next : .previous          // fingers to the left: next, like flicking a card away
        }
        if abs(accY) > 14, abs(accY) > abs(accX) {
            return .volume(accY > 0 ? 0.04 : -0.04)       // fingers up: louder
        }
        return .none
    }

    private static func nudgeVolume(_ step: Float) {
        var dev = AudioDeviceID(0); var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &dev) == noErr else { return }
        var v = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                           mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var cur: Float32 = 0; size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(dev, &v, 0, nil, &size, &cur) == noErr else { return }
        var new = min(1, max(0, cur + step))
        AudioObjectSetPropertyData(dev, &v, 0, nil, size, &new)
    }
}
