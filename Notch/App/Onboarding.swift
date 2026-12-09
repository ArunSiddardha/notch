//
//  Onboarding.swift
//  First run, inside the notch — first real answer in ~2 minutes.
//   0 hatch      a glow grows, "Hi, <name>. I'm Notch.", then settles into the island
//   1 setup      "Two things, then you're set": one card for the microphone (say hi, with a mic picker)
//                and one for the screen (Continue → System Settings, test picture, Quit & Reopen if needed).
//                Clicking and typing is NOT asked here: it's asked the first time it's needed, for that app.
//   2 bring in   "Bring your setup" (ImportSetup.swift), nothing imported without the click
//   3 demo       Notch looks at what's open and shows one useful thing, live
//   4 try        three one-tap things to try. No pricing, no forms.
//  Buttons say "Continue", never "Allow" (Apple HIG for screens shown before a system prompt). Never red.
//

import AppKit
import AVFoundation
import CoreAudio
import SwiftUI

@MainActor
final class OnboardingModel: ObservableObject {
    @Published var step: Int = {      // resume where setup was when Notch reopened itself
        let r = UserDefaults.standard.integer(forKey: "onboardResume"); UserDefaults.standard.removeObject(forKey: "onboardResume"); return min(r, 4)
    }()
    /// Screen card: a plain status line, and whether macOS needs Notch to reopen before it can see the screen.
    @Published var screenNote: String?
    @Published var needsReopen = false
    var askedScreen: Date?
    private var verifying = false
    @Published var verified = false
    @Published var mic: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published var screen = CGPreflightScreenCaptureAccess()
    @Published var heardHi = ""          // what the user said on the mic card
    @Published var hatched = false
    /// The setup screen is done when each card is either working or skipped.
    @Published var micSkipped = false
    @Published var screenSkipped = false
    /// Microphones on this Mac, and the one in use (the system default input, which dictation records from).
    @Published var mics: [MicDevice] = MicDevice.all()
    @Published var micInUse: MicDevice? = MicDevice.current()
    private var timer: Timer?

    /// Step 2: what the user's other agents already have.
    let importer = ImportSetupModel()

    /// Set by the app: run the live demo on the user's real screen.
    var runDemo: (() -> Void)?

    static var done: Bool {
        get { UserDefaults.standard.bool(forKey: "onboarded") }
        set { UserDefaults.standard.set(newValue, forKey: "onboarded") }
    }

    var claudeFound: Bool { SubscriptionClient.cliPath != nil }
    var firstName: String {
        let n = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        return n.isEmpty ? "there" : n
    }

    var micDone: Bool { !heardHi.isEmpty || micSkipped }
    var screenDone: Bool { (screen && verified) || screenSkipped }
    var setupDone: Bool { micDone && screenDone }

    func startWatching() {
        timer?.invalidate()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    func stopWatching() { timer?.invalidate(); timer = nil }

    private var lastMicScan = Date.distantPast
    private func tick() {
        let m = AVCaptureDevice.authorizationStatus(for: .audio)
        if m != mic { mic = m }
        let s = CGPreflightScreenCaptureAccess()
        if s != screen { screen = s }
        guard step == 1 else { return }
        // a headset plugged in mid-setup shows up in the picker
        if Date().timeIntervalSince(lastMicScan) > 2 { lastMicScan = Date(); refreshMics() }
        // tick the screen card the moment the permission lands
        if screen && !verified && !verifying { verifyScreen() }
        if !screen, let a = askedScreen, Date().timeIntervalSince(a) > 8, !needsReopen {
            needsReopen = true
            screenNote = "Switched Notch on already? macOS applies it after Notch reopens."
        }
        if setupDone { advance(after: 1.2) }
    }

    private var advancing = false
    func advance(after delay: Double = 0) {
        guard !advancing else { return }
        advancing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.advancing = false
            withAnimation(.spring(duration: 0.4, bounce: 0.15)) { self.step = min(self.step + 1, 4) }
            if self.step == 3 { self.runDemo?() }
        }
    }

    /// One test screenshot through Notch's real capture path; nothing is kept.
    func verifyScreen() {
        verifying = true; screenNote = "Checking with one test picture…"
        Task { @MainActor in
            let ok = ((try? await CompanionScreenCaptureUtility.captureAllScreensAsJPEG())?.isEmpty == false)
            verifying = false
            withAnimation(.spring(duration: 0.35, bounce: 0.3)) { verified = ok }
            if ok { screenNote = "I can see your screen. The test picture is already gone."; needsReopen = false }
            else { screenNote = "macOS needs Notch to reopen first. You'll land right back here."; needsReopen = true }
        }
    }
    /// macOS applies Screen Recording to a fresh launch: reopen Notch and come back to this step.
    func reopen() {
        UserDefaults.standard.set(step, forKey: "onboardResume")
        let cfg = NSWorkspace.OpenConfiguration(); cfg.createsNewApplicationInstance = true
        let url = Bundle.main.bundleURL
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, _ in }
            NSApp.terminate(nil)
        }
    }

    func askMic() {
        if mic == .denied || mic == .restricted {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
            return
        }
        AVCaptureDevice.requestAccess(for: .audio) { _ in
            DispatchQueue.main.async { self.mic = AVCaptureDevice.authorizationStatus(for: .audio); self.refreshMics() }
        }
    }

    func askScreen() { askedScreen = Date(); PermissionHelper.shared.show(.screenRecording) }

    func pickMic(_ m: MicDevice) { MicDevice.makeDefault(m); micInUse = MicDevice.current() ?? m }
    func refreshMics() {
        let a = MicDevice.all(), c = MicDevice.current()
        if a != mics { mics = a }
        if c != micInUse { micInUse = c }
    }

    /// Called when the user speaks during setup.
    func heard(_ text: String) {
        guard step == 1 else { return }
        if heardHi.isEmpty { Sounds.play(.permissionOK) }
        withAnimation(.spring(duration: 0.35, bounce: 0.3)) { heardHi = text }
    }
}

struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel
    let tryIt: (String) -> Void
    let finish: () -> Void
    private let brand = NotchStyle.brand

    var body: some View {
        VStack(spacing: 0) {
            if model.step > 0 { progress.padding(.top, 14).transition(.opacity) }
            Spacer(minLength: 8)
            Group {
                switch model.step {
                case 0: hatch
                case 1: setup
                case 2: ImportSetupView(model: model.importer,
                                        onDone: { _ in model.advance(after: 1.6) },
                                        onSkip: { model.advance() })
                case 3: demo
                default: tryThings
                }
            }
            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 10)), removal: .opacity))
            .id(model.step)
            Spacer(minLength: 8)
            HStack {
                Spacer()
                Button(model.step >= 3 ? "Done" : "Skip setup") { finish() }
                    .buttonStyle(.plain).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.5))
            }
            .padding(.horizontal, 24).padding(.bottom, 14)
        }
        .onAppear {
            model.startWatching()
            // the hatch plays, then moves on by itself
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                withAnimation(.easeOut(duration: 1.2)) { model.hatched = true }
                if model.step == 0 { Sounds.playHatchOnce() }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.4) { if model.step == 0 { model.advance() } }
        }
        .onDisappear { model.stopWatching() }
    }

    /// Four short dashes: setup · bring in · show · try. The current one is brand blue.
    private var progress: some View {
        HStack(spacing: 6) {
            ForEach(1..<5) { i in
                Capsule().fill(i <= model.step ? brand : Color.white.opacity(0.16))
                    .frame(width: 22, height: 3.5)
            }
        }
        .animation(.easeOut(duration: 0.3), value: model.step)
    }

    // MARK: Steps

    private var hatch: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle().fill(RadialGradient(colors: [brand.opacity(0.5), .clear], center: .center, startRadius: 0, endRadius: 90))
                    .frame(width: 180, height: 180)
                    .scaleEffect(model.hatched ? 1 : 0.2).opacity(model.hatched ? 1 : 0)
                Orb(size: model.hatched ? 72 : 10, active: true)
            }
            .frame(height: 150)
            VStack(spacing: 6) {
                Text("Hi, \(model.firstName).").font(.system(size: 26, weight: .semibold)).foregroundStyle(.white)
                    .opacity(model.hatched ? 1 : 0).animation(.easeOut(duration: 0.3).delay(1.0), value: model.hatched)
                Text("I'm Notch. I live up here.").font(.system(size: 15)).foregroundStyle(.white.opacity(0.7))
                    .opacity(model.hatched ? 1 : 0).animation(.easeOut(duration: 0.3).delay(1.5), value: model.hatched)
            }
        }
    }

    /// "Two things, then you're set": microphone and screen on one screen, as in the mockup.
    private var setup: some View {
        VStack(spacing: 12) {
            VStack(spacing: 5) {
                Text("Two things, then you're set").font(.system(size: 22, weight: .semibold)).foregroundStyle(.white)
                Text("Each does one job. Skip either and I still work, just with less.")
                    .font(.system(size: 13.5)).foregroundStyle(.white.opacity(0.62))
            }
            .padding(.bottom, 2)
            micCard
            screenCard
            Text("Clicking and typing for you comes later: I'll ask the first time you need it, for that one app.")
                .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.5))
                .multilineTextAlignment(.center).frame(maxWidth: 460)
        }
        .frame(width: 500)
    }

    private var micCard: some View {
        let allowed = model.mic == .authorized, heard = !model.heardHi.isEmpty
        return setupCard(active: !model.micDone) {
            cardIcon("mic.fill", done: heard)
        } content: {
            HStack(spacing: 8) {
                Text("Microphone").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                if heard {
                    Text("“\(model.heardHi)”").font(.system(size: 13)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                } else if model.micSkipped {
                    Text("Skipped: you can type instead").font(.system(size: 13)).foregroundStyle(.white.opacity(0.5))
                }
            }
            if !allowed && !heard && !model.micSkipped {
                Text(model.mic == .denied
                     ? "The microphone is switched off for Notch. Turn it on in Settings, or type instead."
                     : "Hold ⌃ control + ⌥ option and talk. I only listen while you hold the keys.")
                    .font(.system(size: 13)).foregroundStyle(.white.opacity(0.66)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 14) {
                    pill(model.mic == .denied ? "Open Settings" : "Continue", primary: true) { model.askMic() }
                    textButton("Type instead") { model.micSkipped = true }
                }
                .padding(.top, 2)
            } else if allowed || heard {
                HStack(spacing: 10) {
                    LevelBars(live: heard).frame(width: 34, height: 16)
                    micMenu
                    if !heard {
                        HStack(spacing: 5) { KeyCap("⌃"); KeyCap("⌥") }
                        Text("hold and say hi").font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.62))
                        Spacer(minLength: 0)
                        textButton("Type instead") { model.micSkipped = true }
                    }
                }
            }
        }
    }

    private var micMenu: some View {
        Menu {
            ForEach(model.mics) { m in
                Button { model.pickMic(m) } label: {
                    if m == model.micInUse { Label(m.name, systemImage: "checkmark") } else { Text(m.name) }
                }
            }
        } label: {
            Text("\(model.micInUse?.name ?? "Microphone")  ▾").lineLimit(1)
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.85))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        // the borderless menu ignores styling on its label, so the capsule goes around the menu itself
        .padding(.horizontal, 9).frame(height: 22)
        .background(Capsule().fill(Color.white.opacity(0.10)))
        .help("Choose which microphone Notch listens to")
    }

    private var screenCard: some View {
        let ok = model.screen && model.verified
        return setupCard(active: model.micDone && !model.screenDone) {
            cardIcon("rectangle.dashed.badge.record", done: ok)
        } content: {
            Text(ok ? "I can see your screen" : "See your screen, only when you ask")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
            if ok {
                Text("Every so often macOS asks if Notch can still see your screen. Choose Allow. That's normal.")
                    .font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.6)).fixedSize(horizontal: false, vertical: true)
            } else if model.screenSkipped {
                Text("Skipped: I'll answer in words. Turn it on later in Settings.")
                    .font(.system(size: 13)).foregroundStyle(.white.opacity(0.5))
            } else {
                Text(model.screenNote ?? "One picture per question, deleted right after. Messages, Mail and password apps are blacked out first. macOS may ask you to quit and reopen; you'll land right back here.")
                    .font(.system(size: 13)).foregroundStyle(.white.opacity(0.66)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 14) {
                    if model.needsReopen {
                        pill("Quit & Reopen", primary: model.micDone) { model.reopen() }
                    } else {
                        pill("Continue", primary: model.micDone) { model.askScreen() }
                    }
                    textButton("Not now, words only") { model.screenSkipped = true }
                }
                .padding(.top, 2)
            }
        }
    }

    private var demo: some View {
        VStack(spacing: 14) {
            Orb(size: 44, active: true)
            Text("Let me show you").font(.system(size: 22, weight: .semibold)).foregroundStyle(.white)
            Text(model.screen ? "I'm looking at what you have open right now. Watch your screen."
                              : "Ask me anything about the app in front of you and I'll explain it in words.")
                .font(.system(size: 14)).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
            textButton("Next") { model.advance() }
        }
    }

    private var tryThings: some View {
        VStack(spacing: 12) {
            Text("You're all set, \(model.firstName)").font(.system(size: 22, weight: .semibold)).foregroundStyle(.white)
            Text("Hold ⌃⌥ and talk, or try one of these:").font(.system(size: 13.5)).foregroundStyle(.white.opacity(0.65))
            if !model.claudeFound {
                Label("Answers need Claude Code signed in on this Mac. Home shows how.", systemImage: "exclamationmark.circle")
                    .font(.system(size: 12)).foregroundStyle(NotchStyle.brandLight)
            }
            VStack(spacing: 8) {
                ForEach(["Explain what's on my screen", "Teach me a shortcut for this app", "Start a 25-minute focus timer"], id: \.self) { q in
                    Button { tryIt(q) } label: {
                        HStack {
                            Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .bold)).foregroundStyle(NotchStyle.brandLight)
                            Text(q).font(.system(size: 14, weight: .semibold))
                            Spacer()
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).frame(height: 38)
                        .background { GlassControlBackground(shape: RoundedRectangle(cornerRadius: 12, style: .continuous)) }
                    }
                    .buttonStyle(PressableStyle())
                }
            }
            .frame(width: 340)
            Text("Esc stops me any time. ⌃⌥ opens me from anywhere.")
                .font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).multilineTextAlignment(.center).frame(maxWidth: 380)
        }
    }

    // MARK: Pieces

    /// One setup row: icon on the left, text and controls on the right, glass card. The card that needs the
    /// user next gets a faint blue edge; finished ones dim slightly.
    private func setupCard<I: View, C: View>(active: Bool, @ViewBuilder icon: () -> I, @ViewBuilder content: () -> C) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return HStack(alignment: .top, spacing: 14) {
            icon()
            VStack(alignment: .leading, spacing: 6) { content() }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .notchGlass(shape, fallback: Color.white.opacity(0.06))
        .overlay(shape.strokeBorder(brand.opacity(active ? 0.45 : 0), lineWidth: 1))
        .animation(.easeOut(duration: 0.25), value: active)
    }

    private func cardIcon(_ symbol: String, done: Bool) -> some View {
        ZStack {
            if done { DoneTick(size: 40).transition(.scale.combined(with: .opacity)) }
            else { NotchStyle.tile(symbol, size: 40).transition(.opacity) }
        }
        .frame(width: 40, height: 40)
        .animation(.spring(duration: 0.35, bounce: 0.3), value: done)
    }

    private func pill(_ t: String, primary: Bool = true, _ a: @escaping () -> Void) -> some View {
        Button(action: a) {
            Text(t).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(primary ? .black : .white)
                .padding(.horizontal, 18).frame(height: 32)
                .background {
                    if primary { Capsule().fill(Color.white) }
                    else { GlassControlBackground(shape: Capsule()) }
                }
        }
        .buttonStyle(PressableStyle())
        .modifier(DefaultActionIf(on: primary))
    }

    private func textButton(_ t: String, _ a: @escaping () -> Void) -> some View {
        Button(t, action: a).buttonStyle(.plain)
            .font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.58))
    }
}

/// ⏎ triggers only the button the user needs next.
private struct DefaultActionIf: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.keyboardShortcut(.defaultAction) } else { content }
    }
}

/// Small level bars next to the mic picker: still until Notch has heard you, then they breathe in blue.
private struct LevelBars: View {
    let live: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !live)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 2.5) {
                ForEach(0..<6) { i in
                    let h = live ? 0.35 + 0.65 * abs(sin(t * 3.1 + Double(i) * 0.9)) : [0.3, 0.5, 0.4, 0.6, 0.35, 0.45][i]
                    Capsule().fill(live ? NotchStyle.brandLight : Color.white.opacity(0.35))
                        .frame(width: 3, height: max(4, 16 * h))
                }
            }
        }
    }
}

private struct KeyCap: View {
    let label: String
    init(_ l: String) { label = l }
    var body: some View {
        Text(label).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 7).frame(minWidth: 22).frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.14)))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.white.opacity(0.2)))
    }
}

/// An audio input device, read through Core Audio. Picking one makes it the Mac's default input, which is what
/// Notch's dictation records from (and what Superwhisper-style "Change microphone" does in effect).
struct MicDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let name: String

    private static func addr(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func all() -> [MicDevice] {
        var a = addr(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in hasInput(id) ? name(id).map { MicDevice(id: id, name: $0) } : nil }
    }

    static func current() -> MicDevice? {
        var a = addr(kAudioHardwarePropertyDefaultInputDevice)
        var id = AudioDeviceID(0); var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return name(id).map { MicDevice(id: id, name: $0) }
    }

    static func makeDefault(_ m: MicDevice) {
        var a = addr(kAudioHardwarePropertyDefaultInputDevice)
        var id = m.id
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &id)
    }

    private static func hasInput(_ id: AudioDeviceID) -> Bool {
        var a = addr(kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return false }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, raw) == noErr else { return false }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) } > 0
    }

    private static func name(_ id: AudioDeviceID) -> String? {
        var a = addr(kAudioObjectPropertyName)
        var cf: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &cf) == noErr, let s = cf?.takeRetainedValue() else { return nil }
        return s as String
    }
}
