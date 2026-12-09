//
//  LiveActivitiesModule.swift
//  Small moments that grow out of the notch for a few seconds, like the iPhone's Dynamic Island:
//    • plugged in      → "Charging · 64%", "full in 1 h 20 min"
//    • unplugged       → "On battery · 64%", "about 5 h left"
//    • low battery     → at 20% and again at 10% (once each per discharge), amber
//    • fully charged   → once, when it reaches 100% on power
//    • headphones in   → "AirPods Pro connected", with left / right / case battery when the Mac reports it
//  Event-driven only: macOS's power-source notification and the sound-output-changed notification. Nothing
//  polls. Silent: no sound, no voice. Our own design.
//

import AppKit
import CoreAudio
import IOKit.ps
import SwiftUI

@MainActor
final class LiveActivitiesModule: NotchModule {
    let id = "liveactivities"
    let title = "Live moments"
    let symbol = "sparkles"
    var livePriority: Int { 0 }
    var compactLeading: AnyView? { nil }
    var compactTrailing: AnyView? { nil }
    var card: AnyView? { nil }
    var quiet: Bool { true }

    private var last: Power?
    private var lowShown: Set<Int> = []
    private var fullShown = false
    private var lastOutput: AudioDeviceID = 0
    private var powerSource: CFRunLoopSource?

    struct Power: Equatable { var percent: Int; var onAC: Bool; var charging: Bool; var minutes: Int? }

    var enabled: Bool { UserDefaults.standard.object(forKey: "liveMoments") as? Bool ?? true }

    func start() {
        if AppDelegate.devRun && ProcessInfo.processInfo.environment["NOTCH_LIVE_MOMENTS"] == nil { return }
        last = Self.readPower()
        if let p = last { fullShown = p.onAC && p.percent >= 100; if !p.onAC { lowShown = Set([20, 10].filter { p.percent <= $0 }) } }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ raw in
            guard let raw else { return }
            let me = Unmanaged<LiveActivitiesModule>.fromOpaque(raw).takeUnretainedValue()
            DispatchQueue.main.async { MainActor.assumeIsolated { me.powerChanged() } }
        }, ctx)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
            powerSource = src
        }
        lastOutput = Self.defaultOutput()
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, DispatchQueue.main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.outputChanged() }
        }
        if ProcessInfo.processInfo.environment["NOTCH_LIVE_MOMENTS"] == "demo" { demo() }
    }

    var commands: [ModuleCommand] {
        [ModuleCommand(name: "moments.toggle", help: "Turn the little notch moments (charging, low battery, headphones connected) on or off. args: on | off.") { a in
            let on = !a.lowercased().contains("off")
            UserDefaults.standard.set(on, forKey: "liveMoments")
            return on ? "Notch will show charging, battery and headphone moments." : "Moments are off."
        }]
    }

    // MARK: power

    private func powerChanged() {
        guard let p = Self.readPower() else { return }
        defer { last = p }
        guard enabled, let old = last else { return }
        if p.onAC && !old.onAC {
            lowShown = []
            post(icon: "bolt.fill", title: "Charging · \(p.percent)%", body: p.minutes.map { "Full in \(Self.span($0))" } ?? "", key: "power")
        } else if !p.onAC && old.onAC {
            fullShown = false
            post(icon: "battery.75percent", title: "On battery · \(p.percent)%", body: p.minutes.map { "About \(Self.span($0)) left" } ?? "", key: "power")
        }
        if !p.onAC {
            for level in [20, 10] where p.percent <= level && !lowShown.contains(level) {
                lowShown.insert(level)
                post(icon: level == 10 ? "battery.0percent" : "battery.25percent", title: "Battery \(p.percent)%",
                     body: p.minutes.map { "About \(Self.span($0)) left · plug in soon" } ?? "Plug in soon",
                     key: "power", tint: NotchStyle.amber, high: true)
                break
            }
        }
        if p.onAC, p.percent >= 100, !fullShown {
            fullShown = true
            post(icon: "battery.100percent.bolt", title: "Fully charged", body: "", key: "power")
        }
    }

    static func readPower() -> Power? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0, mx = max(1, d[kIOPSMaxCapacityKey] as? Int ?? 100)
            let charging = d[kIOPSIsChargingKey] as? Bool ?? false
            let onAC = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            let t = (charging ? d[kIOPSTimeToFullChargeKey] : d[kIOPSTimeToEmptyKey]) as? Int
            return Power(percent: cur * 100 / mx, onAC: onAC, charging: charging, minutes: (t ?? -1) > 0 ? t : nil)
        }
        return nil
    }

    // MARK: headphones

    private func outputChanged() {
        let dev = Self.defaultOutput()
        defer { lastOutput = dev }
        guard enabled, dev != lastOutput, Self.isBluetooth(dev) else { return }
        let name = Self.name(of: dev) ?? "Headphones"
        let icon = name.localizedCaseInsensitiveContains("max") ? "airpodsmax"
            : name.localizedCaseInsensitiveContains("pro") ? "airpodspro"
            : name.localizedCaseInsensitiveContains("airpods") ? "airpods" : "headphones"
        post(icon: icon, title: "\(name) connected", body: "", key: "audio")
        // battery from the Bluetooth report (a second or two, off the main thread); the event updates in place
        DispatchQueue.global(qos: .utility).async {
            let b = Self.bluetoothBattery(named: name)
            guard !b.isEmpty else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.post(icon: icon, title: "\(name) connected", body: b, key: "audio") } }
        }
    }

    private static func defaultOutput() -> AudioDeviceID {
        var id = AudioDeviceID(0); var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id)
        return id
    }

    private static func isBluetooth(_ d: AudioDeviceID) -> Bool {
        var t: UInt32 = 0; var size = UInt32(MemoryLayout<UInt32>.size)
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(d, &a, 0, nil, &size, &t) == noErr else { return false }
        return t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE
    }

    private static func name(of d: AudioDeviceID) -> String? {
        var n: Unmanaged<CFString>?; var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var a = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(d, &a, 0, nil, &size, &n) == noErr else { return nil }
        return n?.takeRetainedValue() as String?
    }

    /// "L 80% · R 75% · Case 40%" from system_profiler's Bluetooth report, for the device with this name.
    nonisolated static func bluetoothBattery(named name: String) -> String {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler"); p.arguments = ["SPBluetoothDataType", "-json"]
        let o = Pipe(); p.standardOutput = o; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let data = o.fileHandleForReading.readDataToEndOfFile()       // read before waiting, or a full pipe blocks it
        p.waitUntilExit()
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let top = (j["SPBluetoothDataType"] as? [[String: Any]])?.first,
              let connected = top["device_connected"] as? [[String: Any]] else { return "" }
        for entry in connected {
            guard let (devName, info) = entry.first, devName == name, let d = info as? [String: Any] else { continue }
            var parts: [String] = []
            for (k, label) in [("device_batteryLevelLeft", "L"), ("device_batteryLevelRight", "R"),
                               ("device_batteryLevelCase", "Case"), ("device_batteryLevelMain", "")] {
                if let v = d[k] as? String { parts.append(label.isEmpty ? v : "\(label) \(v)") }
            }
            return parts.joined(separator: " · ")
        }
        return ""
    }

    // MARK: post

    private func post(icon: String, title: String, body: String, key: String, tint: Color? = nil, high: Bool = false) {
        var e = IslandEvent(icon: icon, app: key == "audio" ? "Sound" : "Battery", appBundle: nil, title: title, body: body,
                            actions: [], priority: high ? .high : .normal, sticky: false, privateApp: false)
        if let tint { e.tint = tint }
        IslandEvents.shared.post(e)
    }

    private static func span(_ m: Int) -> String { m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(m) min" }

    /// Dev: show each moment once, 6 s apart (for review on a test copy).
    private func demo() {
        let steps: [() -> Void] = [
            { self.post(icon: "bolt.fill", title: "Charging · 64%", body: "Full in 1 h 20 min", key: "power") },
            { self.post(icon: "battery.25percent", title: "Battery 20%", body: "About 48 min left · plug in soon", key: "power",
                        tint: NotchStyle.amber, high: true) },
            { self.post(icon: "airpodspro", title: "AirPods Pro connected", body: "L 80% · R 75% · Case 40%", key: "audio") },
        ]
        for (i, s) in steps.enumerated() { DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 6 + 2) { s() } }
    }
}
