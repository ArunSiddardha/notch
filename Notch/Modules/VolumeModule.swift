//
//  VolumeModule.swift
//  Volume HUD in the notch. CoreAudio property listeners deliver changes as events (no polling).
//  Volume / mute change -> 1.6 s compact HUD; output device change -> device name for 1.6 s.
//

import AppKit
import CoreAudio
import SwiftUI

private enum VolumeCA {
    static let virtualMain: AudioObjectPropertySelector = 0x766D7663   // 'vmvc' VirtualMainVolume
    static let wildcard = AudioObjectPropertyElement(0xFFFFFFFF)

    static func addr(_ sel: AudioObjectPropertySelector,
                     scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeOutput,
                     element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: element)
    }

    static func defaultOutput() -> AudioDeviceID? {
        var a = addr(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        var dev = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let r = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &dev)
        return r == noErr && dev != kAudioObjectUnknown ? dev : nil
    }

    static func has(_ d: AudioDeviceID, _ a: AudioObjectPropertyAddress) -> Bool {
        var a = a
        return AudioObjectHasProperty(d, &a)
    }

    static func settable(_ d: AudioDeviceID, _ a: AudioObjectPropertyAddress) -> Bool {
        var a = a
        var s: DarwinBoolean = false
        return AudioObjectIsPropertySettable(d, &a, &s) == noErr && s.boolValue
    }

    static func float(_ d: AudioDeviceID, _ a: AudioObjectPropertyAddress) -> Float? {
        guard has(d, a) else { return nil }
        var a = a, v: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v) == noErr ? v : nil
    }

    static func setFloat(_ d: AudioDeviceID, _ a: AudioObjectPropertyAddress, _ v: Float) -> Bool {
        guard has(d, a), settable(d, a) else { return false }
        var a = a, x = Float32(v)
        return AudioObjectSetPropertyData(d, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &x) == noErr
    }

    static func uint(_ d: AudioDeviceID, _ a: AudioObjectPropertyAddress) -> UInt32? {
        guard has(d, a) else { return nil }
        var a = a, v: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v) == noErr ? v : nil
    }

    static func setUInt(_ d: AudioDeviceID, _ a: AudioObjectPropertyAddress, _ v: UInt32) -> Bool {
        guard has(d, a), settable(d, a) else { return false }
        var a = a, x = v
        return AudioObjectSetPropertyData(d, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &x) == noErr
    }

    static func volume(_ d: AudioDeviceID) -> Float? {
        if let v = float(d, addr(virtualMain)) { return v }
        if let v = float(d, addr(kAudioDevicePropertyVolumeScalar)) { return v }
        let ch = [1, 2].compactMap { float(d, addr(kAudioDevicePropertyVolumeScalar, element: AudioObjectPropertyElement($0))) }
        return ch.isEmpty ? nil : ch.reduce(0, +) / Float(ch.count)
    }

    static func setVolume(_ d: AudioDeviceID, _ v: Float) -> Bool {
        if setFloat(d, addr(virtualMain), v) { return true }
        if setFloat(d, addr(kAudioDevicePropertyVolumeScalar), v) { return true }
        var ok = false
        for c in [1, 2] where setFloat(d, addr(kAudioDevicePropertyVolumeScalar, element: AudioObjectPropertyElement(c)), v) { ok = true }
        return ok
    }

    static func muted(_ d: AudioDeviceID) -> Bool {
        if let v = uint(d, addr(kAudioDevicePropertyMute)) { return v != 0 }
        if let v = uint(d, addr(kAudioDevicePropertyMute, element: 1)) { return v != 0 }
        return false
    }

    static func setMuted(_ d: AudioDeviceID, _ m: Bool) -> Bool {
        let v: UInt32 = m ? 1 : 0
        if setUInt(d, addr(kAudioDevicePropertyMute), v) { return true }
        var ok = false
        for c in [1, 2] where setUInt(d, addr(kAudioDevicePropertyMute, element: AudioObjectPropertyElement(c)), v) { ok = true }
        return ok
    }

    static func name(_ d: AudioDeviceID) -> String {
        var a = addr(kAudioObjectPropertyName, scope: kAudioObjectPropertyScopeGlobal)
        var ref: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(d, &a, 0, nil, &size, &ref) == noErr, let r = ref else { return "Speakers" }
        return r.takeRetainedValue() as String
    }
}

private struct VolumeListener {
    let object: AudioObjectID
    var address: AudioObjectPropertyAddress
    let block: AudioObjectPropertyListenerBlock
}

private enum VolumeHUD: Equatable { case level, device(String) }

@MainActor
final class VolumeModule: NotchModule {
    let id = "volume"
    let title = "Volume"
    let symbol = "speaker.wave.2"

    private var device: AudioDeviceID?
    private var level: Float = 0 { didSet { objectWillChange.send() } }
    private var muted = false { didSet { objectWillChange.send() } }
    private var deviceName = "" { didSet { objectWillChange.send() } }
    private var hud: VolumeHUD? { didSet { objectWillChange.send() } }
    private var hideTask: Task<Void, Never>?
    private var deviceListeners: [VolumeListener] = []
    private var systemListener: VolumeListener?
    private var started = false

    // MARK: NotchModule

    var livePriority: Int { hud == nil ? 0 : 50 }

    var compactLeading: AnyView? {
        guard let hud else { return nil }
        let name: String
        switch hud {
        case .level: name = Self.levelSymbol(level: level, muted: muted)
        case .device(let n): name = Self.deviceSymbol(n)
        }
        return AnyView(Image(systemName: name)
            .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 22))
    }

    var compactTrailing: AnyView? {
        guard let hud else { return nil }
        switch hud {
        case .level:
            return AnyView(VolumeLevelBar(level: muted ? 0 : Double(level)))
        case .device(let n):
            return AnyView(Image(systemName: "checkmark.circle.fill").font(.system(size: 13, weight: .semibold))
                .symbolRenderingMode(.palette).foregroundStyle(.white, NotchStyle.blue).help("Connected: \(n)"))
        }
    }

    var card: AnyView? { nil }

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "volume.set", help: "Set the Mac output volume. args: a number 0 to 100") { [weak self] a in
                self?.setCommand(a) ?? "Volume unavailable."
            },
            ModuleCommand(name: "volume.mute", help: "Mute the Mac output. args: none") { [weak self] _ in
                self?.muteCommand(true) ?? "Volume unavailable."
            },
            ModuleCommand(name: "volume.unmute", help: "Unmute the Mac output. args: none") { [weak self] _ in
                self?.muteCommand(false) ?? "Volume unavailable."
            },
            ModuleCommand(name: "volume.get", help: "Report the output volume and device. args: none") { [weak self] _ in
                self?.getCommand() ?? "Volume unavailable."
            },
        ]
    }

    func start() {
        guard !started else { return }
        started = true
        // Listen for default output device changes.
        var a = VolumeCA.addr(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.outputDeviceChanged() }
        }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, DispatchQueue.main, block) == noErr {
            systemListener = VolumeListener(object: AudioObjectID(kAudioObjectSystemObject), address: a, block: block)
        }
        bindDevice(announce: false)
    }

    // MARK: CoreAudio plumbing

    private func unbindDevice() {
        for l in deviceListeners {
            var a = l.address
            AudioObjectRemovePropertyListenerBlock(l.object, &a, DispatchQueue.main, l.block)
        }
        deviceListeners = []
    }

    private func bindDevice(announce: Bool) {
        unbindDevice()
        device = VolumeCA.defaultOutput()
        guard let d = device else { return }
        deviceName = VolumeCA.name(d)
        level = VolumeCA.volume(d) ?? level
        muted = VolumeCA.muted(d)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.levelChanged() }
        }
        for sel in [VolumeCA.virtualMain, kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyMute] {
            var a = VolumeCA.addr(sel, element: VolumeCA.wildcard)
            if AudioObjectAddPropertyListenerBlock(d, &a, DispatchQueue.main, block) == noErr {
                deviceListeners.append(VolumeListener(object: d, address: a, block: block))
            }
        }
        if announce { show(.device(deviceName)) }
    }

    private func outputDeviceChanged() { bindDevice(announce: true) }

    private func levelChanged() {
        guard let d = device else { return }
        let v = VolumeCA.volume(d) ?? level
        let m = VolumeCA.muted(d)
        guard abs(v - level) > 0.0005 || m != muted else { return }
        level = v
        muted = m
        show(.level)
    }

    private func show(_ kind: VolumeHUD) {
        if OutputVolume.shared.sliderOnScreen { return }     // the slider in Now Playing already shows it
        hideTask?.cancel()
        hud = kind
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(NotchStyle.spring) { self?.hud = nil }
        }
    }

    // MARK: Symbols

    private static func levelSymbol(level: Float, muted: Bool) -> String {
        if muted || level <= 0.001 { return "speaker.slash.fill" }
        if level < 0.34 { return "speaker.wave.1.fill" }
        if level < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    private static func deviceSymbol(_ name: String) -> String {
        let n = name.lowercased()
        if n.contains("airpods pro") { return "airpodspro" }
        if n.contains("airpods max") { return "airpodsmax" }
        if n.contains("airpods") { return "airpods" }
        if n.contains("headphone") || n.contains("beats") || n.contains("buds") { return "headphones" }
        if n.contains("display") || n.contains("hdmi") || n.contains("tv") { return "display" }
        return "hifispeaker.fill"
    }

    // MARK: Commands

    private func setCommand(_ args: String) -> String {
        guard let d = device ?? VolumeCA.defaultOutput() else { return "No output device." }
        let digits = args.filter { $0.isNumber || $0 == "." }
        guard let n = Double(digits) else { return "Give a volume from 0 to 100." }
        let pct = min(100, max(0, Int(n.rounded())))
        guard VolumeCA.setVolume(d, Float(pct) / 100) else { return "\(deviceName) doesn't allow volume changes (fixed-level output)." }
        if pct > 0, VolumeCA.muted(d) { _ = VolumeCA.setMuted(d, false) }
        return "Volume set to \(pct)%."
    }

    private func muteCommand(_ mute: Bool) -> String {
        guard let d = device ?? VolumeCA.defaultOutput() else { return "No output device." }
        guard VolumeCA.setMuted(d, mute) else { return "\(deviceName) can't be \(mute ? "muted" : "unmuted") from here." }
        return mute ? "Muted." : "Unmuted."
    }

    private func getCommand() -> String {
        guard let d = device ?? VolumeCA.defaultOutput() else { return "No output device." }
        let v = Int(((VolumeCA.volume(d) ?? level) * 100).rounded())
        return "Volume \(v)%\(VolumeCA.muted(d) ? " (muted)" : ""), output: \(VolumeCA.name(d))."
    }
}

// MARK: - Views

private struct VolumeLevelBar: View {
    var level: Double
    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.25))
            Capsule().fill(Color.white)
                .frame(width: 70 * CGFloat(min(1, max(0, level))))
        }
        .frame(width: 70, height: 5)
        .animation(.easeOut(duration: 0.12), value: level)
        .accessibilityElement()
        .accessibilityLabel("Volume \(Int((level * 100).rounded())) percent")
    }
}
