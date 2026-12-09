//
//  SystemModule.swift
//  Mac battery, Bluetooth device batteries (AirPods etc.) and a keep-awake switch.
//  Event-driven: IOKit power-source notifications, no polling. Bluetooth batteries are
//  re-read from the IORegistry every 5 min; system_profiler (AirPods detail) runs at most
//  every 5 min and only when the card appears or the AI asks for devices.
//

import AppKit
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import SwiftUI

private struct SystemBatteryInfo: Equatable {
    var percent: Int
    var charging: Bool
    var onAC: Bool
    var minutes: Int?        // to empty (on battery) or to full (charging)
    var charged: Bool
}

private struct SystemDevice: Identifiable, Equatable {
    var id: String { name }
    var name: String
    var percent: Int
    var detail: String?
    var symbol: String
}

private enum SystemLiveKind: Equatable { case plugged, low }

@MainActor
final class SystemModule: NotchModule {
    let id = "system"
    let title = "System"
    let symbol = "laptopcomputer"

    private var battery: SystemBatteryInfo? { didSet { if battery != oldValue { objectWillChange.send() } } }
    private var devices: [SystemDevice] = [] { didSet { if devices != oldValue { objectWillChange.send() } } }
    private var transient: SystemLiveKind? { didSet { objectWillChange.send() } }
    private var transientTask: Task<Void, Never>?
    private var keepAwakeUntil: Date?
    private var assertionID: IOPMAssertionID = 0
    private var awake = false { didSet { objectWillChange.send() } }
    private var awakeTimer: Timer?
    private var registryTimer: Timer?
    private var lowShown = false
    private var lastProfile = Date.distantPast
    private var profiling = false
    private var powerSource: CFRunLoopSource?
    private var started = false

    // MARK: NotchModule

    var livePriority: Int {
        switch transient {
        case .plugged: return 40
        case .low: return 35
        case nil: return awake ? 3 : 0
        }
    }

    var compactLeading: AnyView? {
        switch transient {
        case .plugged:
            return AnyView(Image(systemName: "bolt.fill")
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(NotchStyle.mint))
        case .low:
            return AnyView(Image(systemName: "battery.0percent")
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.red))
        case nil:
            guard awake else { return nil }
            return AnyView(Image(systemName: "cup.and.saucer.fill")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white))
        }
    }

    var compactTrailing: AnyView? {
        switch transient {
        case .plugged, .low:
            guard let b = battery else { return nil }
            let tint: Color = transient == .low ? .red : .white
            return AnyView(Text("\(b.percent)%")
                .font(.system(size: 13, weight: .medium, design: .rounded)).monospacedDigit()
                .foregroundStyle(tint).lineLimit(1))
        case nil:
            guard awake else { return nil }
            return AnyView(Text("Awake")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(NotchStyle.secondary).lineLimit(1))
        }
    }

    var card: AnyView? { AnyView(SystemCard(module: self)) }

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "system.battery",
                          help: "Report this Mac's battery percent, charging state and time remaining. args: none") { [weak self] _ in
                self?.batteryReport() ?? "System unavailable."
            },
            ModuleCommand(name: "system.devices",
                          help: "List connected Bluetooth devices (AirPods, keyboard, mouse) with battery percent. args: none") { [weak self] _ in
                guard let self else { return "System unavailable." }
                await self.profileIfNeeded(force: false)
                return self.devicesReport()
            },
            ModuleCommand(name: "system.keepawake",
                          help: "Keep the Mac and display awake. args: 'on', 'off', '30m' or '1h'") { [weak self] a in
                self?.keepAwakeCommand(a) ?? "System unavailable."
            },
        ]
    }

    func start() {
        guard !started else { return }
        started = true
        refreshBattery(initial: true)
        refreshRegistry()
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ raw in
            guard let raw else { return }
            let m = Unmanaged<SystemModule>.fromOpaque(raw).takeUnretainedValue()
            Task { @MainActor in m.refreshBattery(initial: false) }
        }, ctx)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
            powerSource = src
        }
        let t = Timer(timeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshRegistry() }
        }
        t.tolerance = 60
        RunLoop.main.add(t, forMode: .common)
        registryTimer = t
    }

    // MARK: Battery

    private static func readBattery() -> SystemBatteryInfo? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  (d["Type"] as? String) == "InternalBattery" else { continue }
            let cur = d["Current Capacity"] as? Int ?? 0
            let mx = max(1, d["Max Capacity"] as? Int ?? 100)
            let pct = Int((Double(cur) / Double(mx) * 100).rounded())
            let charging = d["Is Charging"] as? Bool ?? false
            let onAC = (d["Power Source State"] as? String) == "AC Power"
            let charged = d["Is Charged"] as? Bool ?? false
            let key = charging ? "Time to Full Charge" : "Time to Empty"
            let m = d[key] as? Int
            return SystemBatteryInfo(percent: min(100, max(0, pct)), charging: charging, onAC: onAC,
                                     minutes: (m ?? -1) > 0 ? m : nil, charged: charged)
        }
        return nil
    }

    private func refreshBattery(initial: Bool) {
        let new = Self.readBattery()
        battery = new
        guard let b = new, !initial else {
            if let b = new { lowShown = b.percent <= 10 && !b.onAC }
            return
        }
        // plugged in / low battery now grow out of the notch as live moments (LiveActivitiesModule)
        if b.percent <= 10, !b.onAC {
            if !lowShown { lowShown = true }
        } else {
            lowShown = false
        }
    }

    private func flash(_ kind: SystemLiveKind, seconds: Double) {
        transientTask?.cancel()
        withAnimation(NotchStyle.spring) { transient = kind }
        transientTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            withAnimation(NotchStyle.spring) { self?.transient = nil }
        }
    }

    fileprivate var batteryInfo: SystemBatteryInfo? { battery }

    fileprivate var batteryStatus: String {
        guard let b = battery else { return "" }
        func span(_ m: Int) -> String { m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(m) min" }
        if b.charging { return b.minutes.map { "Charging, \(span($0)) to full" } ?? "Charging" }
        if b.onAC { return b.charged || b.percent >= 99 ? "Fully charged" : "On power, not charging" }
        return b.minutes.map { "\(span($0)) remaining" } ?? "Calculating time left"
    }

    private func batteryReport() -> String {
        guard let b = battery else { return "This Mac has no battery." }
        return "Battery \(b.percent)%. \(batteryStatus)."
    }

    // MARK: Bluetooth devices

    private nonisolated static func symbol(for name: String, kind: String? = nil) -> String {
        let n = name.lowercased(), k = (kind ?? "").lowercased()
        if n.contains("airpods pro") { return "airpodspro" }
        if n.contains("airpods max") { return "airpodsmax" }
        if n.contains("airpods") { return "airpods" }
        if n.contains("keyboard") || k.contains("keyboard") { return "keyboard" }
        if n.contains("mouse") || k.contains("mouse") { return "magicmouse" }
        if n.contains("trackpad") || k.contains("trackpad") { return "trackpad" }
        return "headphones"
    }

    private func refreshRegistry() {
        var found: [SystemDevice] = []
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,
                                           IOServiceMatching("AppleDeviceManagementHIDEventService"), &it) == KERN_SUCCESS
        else { return }
        var s = IOIteratorNext(it)
        while s != 0 {
            let pct = IORegistryEntryCreateCFProperty(s, "BatteryPercent" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Int
            let name = IORegistryEntryCreateCFProperty(s, "Product" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String
            IOObjectRelease(s)
            if let p = pct, let n = name, (0...100).contains(p), !found.contains(where: { $0.name == n }) {
                found.append(SystemDevice(name: n, percent: p, detail: nil, symbol: Self.symbol(for: n)))
            }
            s = IOIteratorNext(it)
        }
        IOObjectRelease(it)
        // Keep richer system_profiler rows (AirPods L/R/case) for names the registry does not list.
        let rich = devices.filter { d in d.detail != nil && !found.contains(where: { $0.name == d.name }) }
        devices = Array((found + rich).prefix(4))
    }

    fileprivate func cardAppeared() {
        refreshRegistry()
        Task { await profileIfNeeded(force: false) }
    }

    private func profileIfNeeded(force: Bool) async {
        guard !profiling, force || Date().timeIntervalSince(lastProfile) >= 300 else { return }
        profiling = true
        lastProfile = Date()
        let rows = await Task.detached(priority: .utility) { SystemModule.runProfiler() }.value
        profiling = false
        var merged = rows
        for d in devices where !merged.contains(where: { $0.name == d.name }) { merged.append(d) }
        // Registry values are fresher for the same name; keep detail from the profiler.
        merged = merged.map { m in
            if let r = devices.first(where: { $0.name == m.name && $0.detail == nil }) {
                return SystemDevice(name: m.name, percent: r.percent, detail: m.detail, symbol: m.symbol)
            }
            return m
        }
        devices = Array(merged.prefix(4))
    }

    private nonisolated static func runProfiler() -> [SystemDevice] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        p.arguments = ["SPBluetoothDataType", "-json"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return [] }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20) { if p.isRunning { p.terminate() } }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sections = root["SPBluetoothDataType"] as? [[String: Any]] else { return [] }
        func pct(_ v: Any?) -> Int? {
            guard let s = v as? String else { return nil }
            return Int(s.trimmingCharacters(in: CharacterSet(charactersIn: "% ")))
        }
        var out: [SystemDevice] = []
        for sec in sections {
            for entry in (sec["device_connected"] as? [[String: Any]]) ?? [] {
                for (name, any) in entry {
                    guard let props = any as? [String: Any] else { continue }
                    let l = pct(props["device_batteryLevelLeft"]), r = pct(props["device_batteryLevelRight"])
                    let c = pct(props["device_batteryLevelCase"]), m = pct(props["device_batteryLevelMain"])
                    let main = m ?? [l, r].compactMap { $0 }.min()
                    guard let percent = main ?? c else { continue }
                    var parts: [String] = []
                    if let l { parts.append("L \(l)%") }
                    if let r { parts.append("R \(r)%") }
                    if let c { parts.append("Case \(c)%") }
                    out.append(SystemDevice(name: name, percent: percent,
                                            detail: parts.isEmpty ? nil : parts.joined(separator: "  "),
                                            symbol: symbol(for: name, kind: props["device_minorType"] as? String)))
                }
            }
        }
        return out
    }

    fileprivate var deviceList: [SystemDevice] { devices }

    private func devicesReport() -> String {
        if devices.isEmpty { return "No Bluetooth devices with a battery are connected." }
        return devices.map { "\($0.name): \($0.percent)%" + ($0.detail.map { " (\($0))" } ?? "") }.joined(separator: "; ")
    }

    // MARK: Keep awake

    fileprivate var isAwake: Bool { awake }
    fileprivate var awakeUntil: Date? { keepAwakeUntil }

    fileprivate func setKeepAwake(minutes: Int?) {
        stopKeepAwake()
        var aid: IOPMAssertionID = 0
        let r = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                            IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                            "Notch keep awake" as CFString, &aid)
        guard r == kIOReturnSuccess else { return }
        assertionID = aid
        withAnimation(NotchStyle.spring) {
            awake = true
            keepAwakeUntil = minutes.map { Date().addingTimeInterval(Double($0) * 60) }
        }
        if let m = minutes {
            let t = Timer(timeInterval: Double(m) * 60, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.stopKeepAwake() }
            }
            RunLoop.main.add(t, forMode: .common)
            awakeTimer = t
        }
    }

    fileprivate func stopKeepAwake() {
        awakeTimer?.invalidate(); awakeTimer = nil
        if assertionID != 0 { IOPMAssertionRelease(assertionID); assertionID = 0 }
        withAnimation(NotchStyle.spring) { awake = false; keepAwakeUntil = nil }
    }

    private func keepAwakeCommand(_ args: String) -> String {
        let a = args.trimmingCharacters(in: .whitespaces).lowercased()
        if a == "off" || a == "stop" || a == "false" { stopKeepAwake(); return "Keep awake is off." }
        if a.isEmpty || a == "on" || a == "true" { setKeepAwake(minutes: nil); return "Keeping the Mac awake until turned off." }
        if let m = Self.minutes(from: a), m > 0 {
            setKeepAwake(minutes: m)
            return "Keeping the Mac awake for \(m >= 60 && m % 60 == 0 ? "\(m / 60) h" : "\(m) min")."
        }
        return "Try 'on', 'off', '30m' or '1h'."
    }

    private static func minutes(from s: String) -> Int? {
        let digits = s.prefix { $0.isNumber || $0 == "." }
        guard let v = Double(digits) else { return nil }
        let unit = s.dropFirst(digits.count).trimmingCharacters(in: .whitespaces)
        return Int((unit.hasPrefix("h") ? v * 60 : v).rounded())
    }
}

// MARK: - Views

private struct SystemBatteryRing: View {
    var percent: Int
    var charging: Bool
    var size: CGFloat = 46
    private var tint: Color { charging ? NotchStyle.mint : (percent <= 10 ? .red : .white) }
    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.16), lineWidth: 4)
            Circle()
                .trim(from: 0, to: max(0.01, CGFloat(percent) / 100))
                .stroke(tint, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(NotchStyle.spring, value: percent)
            if charging {
                Image(systemName: "bolt.fill")
                    .font(.system(size: size * 0.3, weight: .bold)).foregroundStyle(NotchStyle.mint)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel("Battery \(percent) percent\(charging ? ", charging" : "")")
    }
}

private struct SystemMiniBar: View {
    var percent: Int
    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.16))
            Capsule().fill(percent <= 10 ? Color.red : Color.white)
                .frame(width: 34 * CGFloat(min(100, max(0, percent))) / 100)
        }
        .frame(width: 34, height: 4)
    }
}

private struct SystemDeviceRow: View {
    let device: SystemDevice
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: device.symbol)
                .font(.system(size: 15)).foregroundStyle(.white).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name).font(.system(size: 12.5)).foregroundStyle(.white).lineLimit(1)
                if let d = device.detail {
                    Text(d).font(NotchStyle.number(10.5, .regular))
                        .foregroundStyle(NotchStyle.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            SystemMiniBar(percent: device.percent)
            Text("\(device.percent)%")
                .font(.system(size: 12, weight: .medium, design: .rounded)).monospacedDigit()
                .foregroundStyle(.white).frame(minWidth: 34, alignment: .trailing)
        }
        .frame(minHeight: 28)
        .accessibilityElement(children: .combine)
    }
}

private struct SystemChip: View {
    var title: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                .padding(.horizontal, 12).frame(minHeight: 28)
                .background(Capsule().fill(Color.white.opacity(0.10)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Keep awake \(title)")
    }
}

private struct SystemCard: View {
    @ObservedObject var module: SystemModule
    var body: some View {
        NotchStyle.card {
            VStack(alignment: .leading, spacing: 12) {
                NotchStyle.heading(module.batteryInfo == nil ? "gearshape" : "battery.100", "System")
                if let b = module.batteryInfo {
                    HStack(spacing: 12) {
                        SystemBatteryRing(percent: b.percent, charging: b.charging)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(b.percent)%")
                                .font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                                .foregroundStyle(.white)
                            Text(module.batteryStatus)
                                .font(.system(size: 11.5)).foregroundStyle(NotchStyle.secondary).lineLimit(1)
                        }
                    }
                }
                let list = module.deviceList
                if !list.isEmpty {
                    VStack(spacing: 2) { ForEach(list) { SystemDeviceRow(device: $0) } }
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Image(systemName: "cup.and.saucer.fill")
                            .font(.system(size: 14)).foregroundStyle(module.isAwake ? NotchStyle.mint : .white)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Keep awake").font(.system(size: 12.5)).foregroundStyle(.white)
                            if module.isAwake {
                                Text(module.awakeUntil.map { "Until \($0.formatted(date: .omitted, time: .shortened))" } ?? "Until turned off")
                                    .font(NotchStyle.number(10.5, .regular)).foregroundStyle(NotchStyle.secondary)
                            }
                        }
                        Spacer(minLength: 4)
                        Toggle("Keep awake", isOn: Binding(
                            get: { module.isAwake },
                            set: { $0 ? module.setKeepAwake(minutes: nil) : module.stopKeepAwake() }))
                            .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(NotchStyle.mint)
                    }
                    .frame(minHeight: 28)
                    if !module.isAwake {
                        HStack(spacing: 6) {
                            SystemChip(title: "30 min") { module.setKeepAwake(minutes: 30) }
                            SystemChip(title: "1 h") { module.setKeepAwake(minutes: 60) }
                            SystemChip(title: "Until off") { module.setKeepAwake(minutes: nil) }
                        }
                        .transition(.opacity)
                    }
                }
            }
            .animation(NotchStyle.spring, value: module.isAwake)
            .animation(NotchStyle.spring, value: module.deviceList)
        }
        .onAppear { module.cardAppeared() }
    }
}
