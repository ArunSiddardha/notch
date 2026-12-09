//
//  ImportSetup.swift
//  "Bring your setup": Notch finds what the user's other agents already have on this Mac (Claude Code, Hermes,
//  OpenClaw, Codex, Gemini CLI) and offers to use it: their memory, their skills, and API keys Notch can use.
//  Nothing is imported without the user's click, everything is read on the Mac, skills are linked (not copied),
//  and keys go to the Keychain. Login tokens are never taken from another app: only real API keys.
//  Used as a setup step and from Settings. Our own design.
//

import AppKit
import SwiftUI

struct AgentSetupSource: Identifiable, Equatable {
    let id: String          // "hermes"
    let name: String        // "Hermes"
    let tint: Color
    let memory: Bool
    let skills: Int
    var detail: String {
        var parts: [String] = []
        if memory { parts.append("memory") }
        if skills > 0 { parts.append("\(skills) skill\(skills == 1 ? "" : "s")") }
        return parts.isEmpty ? "found" : parts.joined(separator: " · ")
    }
}

struct FoundKey: Identifiable, Equatable {
    enum Kind: String { case anthropic, elevenlabs }
    var id: String { kind.rawValue + "|" + source }
    let kind: Kind
    let source: String
    let value: String
    var label: String { kind == .anthropic ? "Anthropic API key" : "ElevenLabs voice key" }
    var use: String { kind == .anthropic ? "a fallback when Claude Code isn't signed in" : "a natural cloud voice" }
    var masked: String { String(value.prefix(7)) + "…" + String(value.suffix(4)) }
}

@MainActor
final class ImportSetupModel: ObservableObject {
    @Published var scanning = true
    @Published var claudeSignedIn = false
    @Published var claudeInstalled = false
    @Published var claudeInstalling = false
    private var claudeWatch: Timer?

    /// Signed in = Claude Code has an account on this Mac (its own ~/.claude.json says so), or Notch has an API key.
    nonisolated static var claudeAccountFound: Bool {
        let p = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json").path
        guard let d = FileManager.default.contents(atPath: p), let t = String(data: d, encoding: .utf8) else { return false }
        return t.contains("\"oauthAccount\"")
    }

    func refreshClaude() {
        claudeInstalled = SubscriptionClient.cliPath != nil
        claudeSignedIn = claudeInstalled && (Self.claudeAccountFound || !(KeychainStore.read("anthropic-api-key") ?? "").isEmpty)
        if claudeSignedIn { claudeWatch?.invalidate(); claudeWatch = nil; claudeInstalling = false }
    }

    /// One click: Terminal installs Claude Code with Anthropic's own installer (if it isn't there), then opens it to sign in.
    func installClaude() {
        let cli = SubscriptionClient.cliPath ?? "$HOME/.local/bin/claude"
        let script = """
        #!/bin/zsh
        clear
        echo "Notch: setting up Claude Code (Anthropic's official installer)."
        echo
        if [ ! -x "\(cli)" ]; then curl -fsSL https://claude.ai/install.sh | bash || { echo; echo "Install failed. See https://docs.claude.com/en/docs/claude-code/setup"; exit 1; }; fi
        echo
        echo "Now sign in with your Claude account in the screen below."
        echo "When you see the Claude prompt, you're done: type /exit and close this window. Notch notices by itself."
        echo
        cd "$HOME" && "\(cli)"
        """
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Notch")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("Set up Claude.command")
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            NSWorkspace.shared.open(url)
        } catch {
            NSWorkspace.shared.open(URL(string: "https://docs.claude.com/en/docs/claude-code/setup")!)
        }
        claudeInstalling = true
        claudeWatch?.invalidate()
        claudeWatch = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshClaude() }
        }
    }
    @Published var sources: [AgentSetupSource] = []
    @Published var keys: [FoundKey] = []
    @Published var useMemory = true
    @Published var useSkills = true
    @Published var chosenKeys: Set<String> = []
    @Published var summary = ""

    var foundAnything: Bool { !sources.isEmpty || !keys.isEmpty }

    func scan() async {
        scanning = true
        let claudeMemory = Memory.claudeMemoryDir != nil
        let hermesMemory = Memory.hermesMemoryDir != nil
        let openClawMemory = Memory.openClawUserFile != nil
        let found: ([AgentSetupSource], [FoundKey]) = await Task.detached {
            let claudeSkills = Self.count(".claude/skills")
            var s: [AgentSetupSource] = []
            if claudeMemory || claudeSkills > 0 {
                s.append(.init(id: "claude", name: "Claude Code", tint: Color(red: 0.85, green: 0.47, blue: 0.34), memory: claudeMemory, skills: claudeSkills))
            }
            let others: [(String, String, Color, Bool, String)] = [
                ("hermes", "Hermes", Color(red: 0.55, green: 0.42, blue: 0.95), hermesMemory, ".hermes/skills"),
                ("openclaw", "OpenClaw", Color(red: 0.93, green: 0.36, blue: 0.33), openClawMemory, ".openclaw/skills"),
                ("codex", "Codex", Color(white: 0.85), false, ".codex/skills"),
                ("gemini", "Gemini CLI", Color(red: 0.32, green: 0.55, blue: 0.98), false, ".gemini/skills"),
                ("agents", "Shared agent skills", Color(red: 0.4, green: 0.8, blue: 0.6), false, ".agents/skills")]
            for (id, name, tint, mem, path) in others {
                let n = AgentsModule.skillFolders(under: path).count
                if mem || n > 0 { s.append(.init(id: id, name: name, tint: tint, memory: mem, skills: n)) }
            }
            return (s, Self.findKeys())
        }.value
        refreshClaude()
        sources = found.0
        // a key Notch already has is not offered again
        let haveAnthropic = KeychainStore.read("anthropic-api-key") ?? ""
        let haveVoice = (try? String(contentsOf: Self.voiceKeyURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        keys = found.1.filter { ($0.kind == .anthropic && $0.value != haveAnthropic) || ($0.kind == .elevenlabs && $0.value != haveVoice) }
        chosenKeys = Set(keys.map(\.id))
        useMemory = AppSettings.shared.useSharedMemory
        useSkills = AgentsModule.importAgentSkills
        scanning = false
    }

    /// Apply the user's choices. Returns a one-line summary.
    @discardableResult
    func apply() -> String {
        AppSettings.shared.useSharedMemory = useMemory
        UserDefaults.standard.set(useSkills, forKey: "notch.import.agentSkills")
        var done: [String] = []
        if useMemory, sources.contains(where: \.memory) { done.append("memory from " + sources.filter(\.memory).map(\.name).joined(separator: ", ")) }
        let skillTotal = sources.filter { $0.id != "claude" }.map(\.skills).reduce(0, +)
        if useSkills, skillTotal > 0 { done.append("\(skillTotal) skills") }
        for k in keys where chosenKeys.contains(k.id) {
            switch k.kind {
            case .anthropic:
                if AppSettings.shared.anthropicKey != k.value { AppSettings.shared.anthropicKey = k.value }
            case .elevenlabs:
                try? FileManager.default.createDirectory(at: Self.voiceKeyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? k.value.write(to: Self.voiceKeyURL, atomically: true, encoding: .utf8)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.voiceKeyURL.path)
            }
            done.append(k.label)
        }
        summary = done.isEmpty ? "Nothing brought in. You can do it later in Settings." : "Brought in: " + done.joined(separator: ", ") + "."
        return summary
    }

    // MARK: finding things (off the main thread)

    nonisolated static func count(_ relative: String) -> Int { AgentsModule.skillFolders(under: relative).count }

    nonisolated static var voiceKeyURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Notch/voice.key")
    }

    /// API keys Notch can use, from the other agents' own env files. Only real API keys: an Anthropic key must start with
    /// sk-ant-api (login and OAuth tokens belong to the app that made them and are never taken).
    nonisolated static func findKeys() -> [FoundKey] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let files: [(String, String)] = [("Hermes", "\(home)/.hermes/.env"), ("OpenClaw", "\(home)/.openclaw/.env"),
                                         ("OpenClaw", "\(home)/.openclaw/service-env/.env")]
        var out: [FoundKey] = []
        for (source, path) in files {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            for raw in text.components(separatedBy: .newlines) {
                var line = raw.trimmingCharacters(in: .whitespaces)
                guard !line.hasPrefix("#") else { continue }
                if line.hasPrefix("export ") { line.removeFirst(7) }
                guard let e = line.firstIndex(of: "=") else { continue }
                let name = line[..<e].trimmingCharacters(in: .whitespaces)
                var value = line[line.index(after: e)...].trimmingCharacters(in: .whitespaces)
                if value.count >= 2, let f = value.first, (f == "\"" || f == "'"), value.last == f { value = String(value.dropFirst().dropLast()) }
                guard value.count >= 20, !value.contains(" ") else { continue }
                var kind: FoundKey.Kind?
                if name == "ANTHROPIC_API_KEY", value.hasPrefix("sk-ant-api") { kind = .anthropic }
                if ["ELEVENLABS_API_KEY", "ELEVEN_API_KEY", "XI_API_KEY"].contains(name) { kind = .elevenlabs }
                if let k = kind, !out.contains(where: { $0.kind == k && $0.value == value }) {
                    out.append(FoundKey(kind: k, source: source, value: value))
                }
            }
        }
        return out
    }
}

/// The "Bring your setup" card: what was found, a switch per part, one button.
struct ImportSetupView: View {
    @ObservedObject var model: ImportSetupModel
    var primary = "Bring them in"
    let onDone: (String) -> Void
    let onSkip: () -> Void
    private let mint = NotchStyle.mint

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 6) {
                Image(systemName: "square.and.arrow.down.on.square.fill")
                    .font(.system(size: 22, weight: .semibold)).foregroundStyle(.black)
                    .frame(width: 52, height: 52)
                    .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(.white))
                Text("Bring your setup").font(.system(size: 22, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                Text(model.scanning ? "Looking for your other agents on this Mac…"
                     : model.foundAnything ? "I can use what your other agents already know, so you don't start from zero."
                     : "No other agents found. You can bring them in later from Settings.")
                    .font(.system(size: 13.5)).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
                    .frame(maxWidth: 420).fixedSize(horizontal: false, vertical: true)
            }
            if !model.scanning { claudeCard.frame(width: 440) }
            if model.scanning {
                ProgressView().controlSize(.small).tint(.white).padding(.vertical, 18)
            } else if model.foundAnything {
                ScrollView {
                    VStack(spacing: 8) {
                        if !model.sources.isEmpty {
                            group {
                                ForEach(model.sources) { s in
                                    row(id: s.id, title: s.name, detail: s.detail)
                                }
                                Divider().overlay(Color.white.opacity(0.08))
                                toggleRow("Use their memory", "Read here; only a short summary goes with a question", $model.useMemory)
                                toggleRow("Let my agents use their skills", "Linked, not copied; duplicates skipped", $model.useSkills)
                            }
                        }
                        if !model.keys.isEmpty {
                            group {
                                ForEach(model.keys) { k in
                                    keyRow(k)
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 340)
                .frame(width: 440)
                .fixedSize(horizontal: false, vertical: true)
                Text("Nothing leaves this Mac. Keys go to your Keychain. Change any of this in Settings.")
                    .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.45))
            }
            if !model.summary.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    DoneTick(size: 16)
                    Text(model.summary)
                }
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(mint)
                    .frame(maxWidth: 440).fixedSize(horizontal: false, vertical: true).transition(.opacity)
            }
            if !model.scanning && model.summary.isEmpty {
                HStack(spacing: 10) {
                    Button(model.foundAnything ? "Not now" : "Next") { onSkip() }
                        .buttonStyle(.plain).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.55))
                    if model.foundAnything {
                        Button {
                            let s = withAnimation(.easeOut(duration: 0.2)) { model.apply() }
                            onDone(s)
                        } label: {
                            Text(primary).font(.system(size: 14, weight: .semibold)).foregroundStyle(.black)
                                .padding(.horizontal, 20).frame(height: 36).background(Capsule().fill(Color.white))
                        }
                        .buttonStyle(PressableStyle()).keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .task { if model.scanning || model.sources.isEmpty && model.keys.isEmpty { await model.scan() } }
    }

    // MARK: pieces

    /// Claude is what answers: show it first, ready or one click away.
    private var claudeCard: some View {
        HStack(spacing: 10) {
            // the Claude icon itself, with the tick tucked on its corner once it's connected
            AgentIcon(id: "claude", size: 30)
                .overlay(alignment: .bottomTrailing) {
                    if model.claudeSignedIn {
                        DoneTick(size: 15).background(Circle().fill(Color(white: 0.1)).padding(-1.5))
                            .offset(x: 5, y: 4).transition(.scale.combined(with: .opacity))
                    }
                }
                .saturation(model.claudeSignedIn ? 1 : 0.7)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.claudeSignedIn ? "Claude is connected" : model.claudeInstalled ? "Sign in to Claude" : "Connect Claude")
                    .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.white)
                Text(model.claudeSignedIn ? "Answers use your own Claude plan."
                     : model.claudeInstalling ? "Finish in the Terminal window. This updates by itself."
                     : "Notch answers through your Claude plan. One click sets it up.")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            if model.claudeInstalling && !model.claudeSignedIn {
                ProgressView().controlSize(.small).tint(.white)
            } else if !model.claudeSignedIn {
                Button { model.installClaude() } label: {
                    Text(model.claudeInstalled ? "Sign in" : "Set up").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.black)
                        .padding(.horizontal, 14).frame(height: 28).background(Capsule().fill(Color.white))
                }
                .buttonStyle(PressableStyle())
            }
        }
        .padding(.horizontal, 12).frame(minHeight: 52)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(model.claudeSignedIn ? mint.opacity(0.35) : Color.white.opacity(0.08), lineWidth: 0.5))
        .animation(.easeOut(duration: 0.2), value: model.claudeSignedIn)
    }

    private func group<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 0) { content() }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 0.5))
    }

    private func row(id: String, title: String, detail: String) -> some View {
        HStack(spacing: 10) {
            AgentIcon(id: id)
            Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.white)
            Spacer()
            Text(detail).font(.system(size: 12)).foregroundStyle(.white.opacity(0.55))
        }
        .padding(.horizontal, 12).frame(height: 38)
    }

    private func toggleRow(_ title: String, _ note: String, _ on: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                Text(note).font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
            }
            Spacer(minLength: 8)
            Toggle("", isOn: on).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(mint)
        }
        .padding(.horizontal, 12).frame(height: 42)
    }

    private func keyRow(_ k: FoundKey) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "key.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(.black)
                    .frame(width: 26, height: 26).background(Circle().fill(NotchStyle.amber))
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(k.label) from \(k.source)").font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                    Text("\(k.masked) · for \(k.use)").font(.system(size: 11, design: .monospaced)).foregroundStyle(.white.opacity(0.5))
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(get: { model.chosenKeys.contains(k.id) },
                                     set: { if $0 { model.chosenKeys.insert(k.id) } else { model.chosenKeys.remove(k.id) } }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(mint)
        }
        .padding(.horizontal, 12).frame(height: 44)
    }
}

/// Settings: run "Bring your setup" again (new agents installed, a new key added).
struct BringInSettingsRow: View {
    @State private var open = false
    @StateObject private var model = ImportSetupModel()
    var body: some View {
        if open {
            ImportSetupView(model: model, primary: "Bring in",
                            onDone: { _ in DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { open = false } },
                            onSkip: { open = false })
                .padding(.vertical, 8)
        } else {
            Button {
                model.summary = ""; model.scanning = true; open = true
            } label: {
                Label("Bring in memory, skills and keys from Claude Code, Hermes, OpenClaw, Codex, Gemini…", systemImage: "square.and.arrow.down.on.square")
            }
        }
    }
}

// MARK: - Agent icons

/// The icon of an agent we import from: the real app icon when the app is installed (Claude),
/// otherwise an original glossy squircle with a drawn mark (a wing for Hermes, a claw for OpenClaw).
struct AgentIcon: View {
    let id: String
    var size: CGFloat = 26

    private static let claudeApp: NSImage? = {
        for p in ["/Applications/Claude.app", "\(NSHomeDirectory())/Applications/Claude.app"]
        where FileManager.default.fileExists(atPath: p) { return NSWorkspace.shared.icon(forFile: p) }
        return nil
    }()

    private var colors: (Color, Color) {
        switch id {
        case "claude": return (Color(red: 0.93, green: 0.56, blue: 0.40), Color(red: 0.74, green: 0.33, blue: 0.22))
        case "hermes": return (Color(red: 0.98, green: 0.80, blue: 0.42), Color(red: 0.84, green: 0.55, blue: 0.16))
        case "openclaw": return (Color(red: 1.0, green: 0.45, blue: 0.38), Color(red: 0.76, green: 0.16, blue: 0.20))
        case "codex": return (Color(white: 0.34), Color(white: 0.10))
        case "gemini": return (Color(red: 0.45, green: 0.66, blue: 1.0), Color(red: 0.36, green: 0.36, blue: 0.92))
        default: return (Color(red: 0.49, green: 0.96, blue: 0.82), Color(red: 0.16, green: 0.62, blue: 0.56))
        }
    }

    var body: some View {
        if id == "claude", let img = Self.claudeApp {
            Image(nsImage: img).resizable().interpolation(.high).frame(width: size * 1.18, height: size * 1.18)
                .frame(width: size, height: size)
        } else {
            let r = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            ZStack {
                r.fill(LinearGradient(colors: [colors.0, colors.1], startPoint: .top, endPoint: .bottom))
                r.fill(LinearGradient(colors: [.white.opacity(0.32), .clear], startPoint: .top, endPoint: .center))
                    .padding(1).mask(r)
                mark.foregroundStyle(.white).shadow(color: .black.opacity(0.25), radius: 0.6, y: 0.5)
            }
            .overlay(r.strokeBorder(.white.opacity(0.28), lineWidth: 0.6))
            .frame(width: size, height: size)
        }
    }

    @ViewBuilder private var mark: some View {
        let g = size * 0.56
        switch id {
        case "claude": Image(systemName: "chevron.forward.2").font(.system(size: size * 0.42, weight: .heavy))
        case "hermes": WingMark().frame(width: g, height: g)
        case "openclaw": ClawMark().frame(width: g, height: g)
        case "codex": Image(systemName: "chevron.left.forwardslash.chevron.right").font(.system(size: size * 0.36, weight: .bold))
        case "gemini": Image(systemName: "sparkle").font(.system(size: size * 0.5, weight: .semibold))
        default: Image(systemName: "square.stack.3d.up.fill").font(.system(size: size * 0.42, weight: .semibold))
        }
    }
}

/// A fanned wing: four rounded feathers spreading from one shoulder.
private struct WingMark: View {
    var body: some View {
        Canvas { ctx, s in
            let w = s.width, h = s.height
            let o = CGPoint(x: w * 0.16, y: h * 0.70)
            for (len, deg) in [(0.92, -38.0), (0.78, -22.0), (0.62, -6.0), (0.46, 10.0)] {
                let t = h * 0.17
                let r = CGRect(x: 0, y: -t / 2, width: w * len, height: t)
                var c = ctx
                c.translateBy(x: o.x, y: o.y)
                c.rotate(by: .degrees(deg))
                c.fill(Path(roundedRect: r, cornerRadius: t / 2), with: .foreground)
            }
            ctx.fill(Path(ellipseIn: CGRect(x: o.x - h * 0.14, y: o.y - h * 0.14, width: h * 0.28, height: h * 0.28)), with: .foreground)
        }
    }
}

/// A crab's pincer: a round palm with two curved, tapering jaws held open.
private struct ClawMark: View {
    var body: some View {
        Canvas { ctx, s in
            let w = s.width, h = s.height
            func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * w, y: y * h) }
            // a jaw: a horn from a wide base on the palm to a sharp tip, bent by one control point
            func jaw(_ b1: CGPoint, _ b2: CGPoint, _ tip: CGPoint, _ c1: CGPoint, _ c2: CGPoint) -> Path {
                var p = Path(); p.move(to: b1); p.addQuadCurve(to: tip, control: c1); p.addQuadCurve(to: b2, control: c2); p.closeSubpath(); return p
            }
            ctx.fill(jaw(P(0.22, 0.52), P(0.50, 0.46), P(0.92, 0.10), P(0.32, 0.06), P(0.62, 0.30)), with: .foreground)   // upper jaw
            ctx.fill(jaw(P(0.50, 0.58), P(0.40, 0.80), P(0.94, 0.46), P(0.72, 0.48), P(0.78, 0.74)), with: .foreground)   // lower jaw
            ctx.fill(Path(ellipseIn: CGRect(x: 0.10 * w, y: 0.44 * h, width: 0.44 * w, height: 0.44 * h)), with: .foreground) // palm
        }
    }
}

// MARK: - Done tick

/// The one "done" mark used across setup: a glossy mint disc with a hand-weighted check that draws itself in.
struct DoneTick: View {
    var size: CGFloat = 22
    @State private var drawn: CGFloat = 0

    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [Color(red: 0.62, green: 1.0, blue: 0.88), Color(red: 0.18, green: 0.74, blue: 0.60)],
                                         startPoint: .top, endPoint: .bottom))
            Circle().fill(LinearGradient(colors: [.white.opacity(0.45), .clear], startPoint: .top, endPoint: .center)).padding(size * 0.06)
            Circle().strokeBorder(.white.opacity(0.35), lineWidth: max(0.5, size * 0.03))
            CheckPath().trim(from: 0, to: drawn)
                .stroke(Color(red: 0.02, green: 0.17, blue: 0.13), style: StrokeStyle(lineWidth: size * 0.11, lineCap: .round, lineJoin: .round))
                .padding(size * 0.27)
        }
        .frame(width: size, height: size)
        .shadow(color: Color(red: 0.2, green: 0.9, blue: 0.7).opacity(0.35), radius: size * 0.18)
        .onAppear {
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { drawn = 1 }
            else { withAnimation(.easeOut(duration: 0.32).delay(0.05)) { drawn = 1 } }
        }
    }
}

/// A check with a short down-stroke and a long rise, like a pen tick.
private struct CheckPath: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + r.width * 0.02, y: r.minY + r.height * 0.54))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.36, y: r.minY + r.height * 0.86))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.98, y: r.minY + r.height * 0.16))
        return p
    }
}
