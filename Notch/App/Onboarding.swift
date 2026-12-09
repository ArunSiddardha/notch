//
//  Onboarding.swift
//  First run, inside the notch — no choices, first real answer in ~2 minutes.
//   0 hatch      a glow grows, "Hi, <name>. I'm Notch.", then settles into the island
//   1 mic        "Hold ⌃⌥ and say hi" — mic test + the lesson in one ("loud and clear")
//   2 screen     one card; drag-in helper beside System Settings if needed
//   3 hands      Accessibility, only if not already on; drag-in helper
//   4 bring in   "Bring your setup": memory, skills and usable API keys from Claude Code, Hermes, OpenClaw,
//                Codex and Gemini CLI, each with a switch; nothing imported without the click (ImportSetup.swift)
//   5 demo       Notch looks at what's open and shows one useful thing, live
//   6 try        three one-tap things to try. No pricing, no forms.
//  Everything that is already granted ticks and moves on by itself. Model, look and
//  voice are chosen automatically (smart routing, best natural voice).
//

import AppKit
import AVFoundation
import SwiftUI

@MainActor
final class OnboardingModel: ObservableObject {
    @Published var step: Int = {      // resume where setup was when Notch reopened itself
        let r = UserDefaults.standard.integer(forKey: "onboardResume"); UserDefaults.standard.removeObject(forKey: "onboardResume"); return r
    }()
    /// Screen step: a plain status line, and whether macOS needs Notch to reopen before it can see the screen.
    @Published var screenNote: String?
    @Published var needsReopen = false
    var askedScreen: Date?
    private var verifying = false, verified = false
    @Published var mic: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published var screen = CGPreflightScreenCaptureAccess()
    @Published var hands = AXIsProcessTrusted()
    @Published var heardHi = ""          // what the user said in the mic step
    @Published var hatched = false
    private var timer: Timer?

    /// Step 4: what the user's other agents already have.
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

    func startWatching() {
        timer?.invalidate()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    func stopWatching() { timer?.invalidate(); timer = nil }

    private func tick() {
        mic = AVCaptureDevice.authorizationStatus(for: .audio)
        let s = CGPreflightScreenCaptureAccess(), h = AXIsProcessTrusted()
        if s != screen { screen = s }
        if h != hands { hands = h }
        // auto-advance the moment a permission lands
        if step == 2 && screen && !verified && !verifying { verifyScreen() }
        if step == 2 && !screen, let a = askedScreen, Date().timeIntervalSince(a) > 12, !needsReopen {
            needsReopen = true
            screenNote = "Switched Notch on already? macOS shows it only after Notch reopens."
        }
        if step == 3 && hands { advance(after: 0.8) }
    }

    private var advancing = false
    func advance(after delay: Double = 0) {
        guard !advancing else { return }
        advancing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.advancing = false
            withAnimation(.spring(duration: 0.4, bounce: 0.15)) { self.step = self.nextStep(after: self.step) }
            if self.step == 5 { self.runDemo?() }
        }
    }

    /// One test screenshot through Notch's real capture path; nothing is kept.
    func verifyScreen() {
        verifying = true; screenNote = "Checking with one test screenshot…"
        Task { @MainActor in
            let ok = ((try? await CompanionScreenCaptureUtility.captureAllScreensAsJPEG())?.isEmpty == false)
            verifying = false; verified = ok
            if ok { screenNote = "I can see your screen. The test picture is already gone."; needsReopen = false; advance(after: 0.9) }
            else { screenNote = "I couldn't take a test screenshot. Quit & Reopen Notch, then it should work."; needsReopen = true }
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

    /// Skip steps that are already done (they flash a tick first).
    private func nextStep(after s: Int) -> Int {
        var n = s + 1
        if n == 2 && screen { n = 3 }
        if n == 3 && hands { n = 4 }
        return min(n, 6)
    }

    func askMic() {
        AVCaptureDevice.requestAccess(for: .audio) { _ in
            DispatchQueue.main.async { self.mic = AVCaptureDevice.authorizationStatus(for: .audio) }
        }
    }

    /// Called when the user speaks during the mic step.
    func heard(_ text: String) {
        guard step == 1 else { return }
        heardHi = text
        advance(after: 1.6)
    }
}

struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel
    let tryIt: (String) -> Void
    let finish: () -> Void
    private let mint = NotchStyle.mint

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 8)
            Group {
                switch model.step {
                case 0: hatch
                case 1: micStep
                case 2: VStack(spacing: 12) {
                    permission(icon: "eye.fill", ok: model.screen, title: "Let me see when you ask",
                               text: "I only look when you ask, one screenshot, then it's gone. Messages, Mail and passwords stay hidden.\nIf you skip this, I still answer in words, I just can't point at things.",
                               button: "Allow screen") { model.askedScreen = Date(); PermissionHelper.shared.show(.screenRecording) }
                    if let n = model.screenNote {
                        Text(n).font(.system(size: 13)).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
                            .frame(maxWidth: 420).fixedSize(horizontal: false, vertical: true).transition(.opacity)
                    }
                    if model.needsReopen { pill("Quit & Reopen") { model.reopen() } }
                }
                case 3: permission(icon: "hand.point.up.left.fill", ok: model.hands, title: "Let me click and type for you",
                                   text: "Only when you ask, and I say what I'll do first.\nIf you skip this, I can still explain and draw, but not click or type.",
                                   button: "Allow") { PermissionHelper.shared.show(.accessibility) }
                case 4: ImportSetupView(model: model.importer,
                                        onDone: { _ in model.advance(after: 1.6) },
                                        onSkip: { model.advance() })
                case 5: demo
                default: tryThings
                }
            }
            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 10)), removal: .opacity))
            .id(model.step)
            Spacer(minLength: 8)
            HStack {
                Spacer()
                Button(model.step >= 5 ? "Done" : "Skip setup") { finish() }
                    .buttonStyle(.plain).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.5))
            }
            .padding(.horizontal, 24).padding(.bottom, 16)
        }
        .onAppear {
            model.startWatching()
            // the hatch plays, then moves on by itself
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { withAnimation(.easeOut(duration: 1.2)) { model.hatched = true } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.4) { if model.step == 0 { model.advance() } }
        }
        .onDisappear { model.stopWatching() }
    }

    // MARK: Steps

    private var hatch: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle().fill(RadialGradient(colors: [mint.opacity(0.5), .clear], center: .center, startRadius: 0, endRadius: 90))
                    .frame(width: 180, height: 180)
                    .scaleEffect(model.hatched ? 1 : 0.2).opacity(model.hatched ? 1 : 0)
                Orb(size: model.hatched ? 72 : 10, active: true)
            }
            .frame(height: 150)
            VStack(spacing: 6) {
                Text("Hi, \(model.firstName).").font(.system(size: 26, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                    .opacity(model.hatched ? 1 : 0).animation(.easeOut(duration: 0.3).delay(1.0), value: model.hatched)
                Text("I'm Notch. I live up here.").font(.system(size: 15)).foregroundStyle(.white.opacity(0.7))
                    .opacity(model.hatched ? 1 : 0).animation(.easeOut(duration: 0.3).delay(1.5), value: model.hatched)
            }
        }
    }

    private var micStep: some View {
        let ok = model.mic == .authorized
        return VStack(spacing: 14) {
            ZStack {
                Circle().fill(Color.white.opacity(0.06)).frame(width: 96, height: 96)
                if !model.heardHi.isEmpty {
                    DoneTick(size: 60)
                        .transition(.scale.combined(with: .opacity))
                } else {
                    HStack(spacing: 6) {
                        KeyCap("⌃ control"); KeyCap("⌥ option")
                    }
                }
            }
            Text(model.heardHi.isEmpty ? (ok ? "Hold ⌃⌥ and say hi" : "Talk to me") : "loud and clear")
                .font(.system(size: 22, weight: .semibold, design: .rounded)).foregroundStyle(.white)
            Text(model.heardHi.isEmpty
                 ? (ok ? "Hold both keys, say anything, let go. That's how you talk to me, anywhere."
                       : "So you can just say what you need. I only listen while you hold the keys.")
                 : "“\(model.heardHi)”")
                .font(.system(size: 14)).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            if !ok {
                pill("Allow microphone") { model.askMic() }
            } else if model.heardHi.isEmpty {
                Button("Type instead") { model.advance() }
                    .buttonStyle(.plain).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.55))
            }
        }
        .animation(.spring(duration: 0.4, bounce: 0.3), value: model.heardHi)
    }

    private func permission(icon: String, ok: Bool, title: String, text: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 14) {
            ZStack {
                if ok { DoneTick(size: 56).transition(.scale.combined(with: .opacity)) }
                else {
                    Image(systemName: icon)
                        .font(.system(size: 24, weight: .semibold)).foregroundStyle(.black)
                        .frame(width: 56, height: 56)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white))
                }
            }
                .animation(.spring(duration: 0.35, bounce: 0.3), value: ok)
            Text(ok ? "Ready" : title).font(.system(size: 22, weight: .semibold, design: .rounded)).foregroundStyle(.white)
            Text(text).font(.system(size: 14)).foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center).frame(maxWidth: 420).fixedSize(horizontal: false, vertical: true)
            if !ok {
                HStack(spacing: 10) {
                    Button("Not now") { model.advance() }
                        .buttonStyle(.plain).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.55))
                    pill(button, action)
                }
            }
        }
    }

    private var demo: some View {
        VStack(spacing: 14) {
            Orb(size: 44, active: true)
            Text("Let me show you").font(.system(size: 22, weight: .semibold, design: .rounded)).foregroundStyle(.white)
            Text("I'm looking at what you have open right now. Watch your screen.")
                .font(.system(size: 14)).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
            Button("Next") { model.advance() }
                .buttonStyle(.plain).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.55))
        }
    }

    private var tryThings: some View {
        VStack(spacing: 12) {
            Text("You're all set, \(model.firstName)").font(.system(size: 22, weight: .semibold, design: .rounded)).foregroundStyle(.white)
            Text("Hold ⌃⌥ and talk, or try one of these:").font(.system(size: 13.5)).foregroundStyle(.white.opacity(0.65))
            if !model.claudeFound {
                Label("Answers need Claude Code signed in on this Mac. Home shows how.", systemImage: "exclamationmark.circle")
                    .font(.system(size: 12)).foregroundStyle(NotchStyle.amber)
            }
            VStack(spacing: 8) {
                ForEach(["Explain what's on my screen", "Teach me a shortcut for this app", "Start a 25-minute focus timer"], id: \.self) { q in
                    Button { tryIt(q) } label: {
                        HStack {
                            Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .bold))
                            Text(q).font(.system(size: 14, weight: .semibold))
                            Spacer()
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).frame(height: 38)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.09)))
                    }
                    .buttonStyle(PressableStyle())
                }
            }
            .frame(width: 340)
            Text("Esc stops me any time. The menu bar icon and ⌃⌥ open me without the mouse.")
                .font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).multilineTextAlignment(.center).frame(maxWidth: 380)
        }
    }

    // MARK: Pieces

    private func pill(_ t: String, _ a: @escaping () -> Void) -> some View {
        Button(action: a) {
            Text(t).font(.system(size: 14, weight: .semibold)).foregroundStyle(.black)
                .padding(.horizontal, 20).frame(height: 36)
                .background(Capsule().fill(Color.white))
        }
        .buttonStyle(PressableStyle()).keyboardShortcut(.defaultAction)
    }
}

private struct KeyCap: View {
    let label: String
    init(_ l: String) { label = l }
    var body: some View {
        Text(label).font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.white)
            .padding(.horizontal, 7).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.14)))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.white.opacity(0.2)))
    }
}
