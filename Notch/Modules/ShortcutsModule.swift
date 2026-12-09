//
//  ShortcutsModule.swift
//  The user's own Apple Shortcuts become things Notch can do: "add this to my Things inbox", "log water",
//  "turn on movie mode". That reaches every app that has Shortcuts actions (Obsidian, Things, Notion, Home,
//  Drafts…) with no extra connectors. Input goes in as text, the Shortcut's text output comes back to the answer.
//  A Shortcut runs without asking only after the user has said Run to it once in Notch (they can say "always").
//  Runs through /usr/bin/shortcuts; nothing runs in the background, nothing is polled. Our own design.
//

import AppKit
import SwiftUI

@MainActor
final class ShortcutsModule: NotchModule {
    let id = "shortcuts"
    let title = "Shortcuts"
    let symbol = "square.stack.3d.up"
    @Published private(set) var lastRun: (name: String, ok: Bool, at: Date)?
    private var cached: (names: [String], at: Date)?

    var livePriority: Int { 0 }
    var compactLeading: AnyView? { nil }
    var compactTrailing: AnyView? { nil }
    var card: AnyView? { nil }                      // nothing to show on Home; it works by voice
    var quiet: Bool { true }
    func start() {}

    /// Shortcuts the user allowed to run without asking each time.
    private var trusted: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "trustedShortcuts") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "trustedShortcuts") }
    }

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "shortcut.list", help: "List the user's Apple Shortcuts (their own automations for apps like Things, Notion, Obsidian, Home, Drafts). Check this before saying Notch can't do something in another app.") { [weak self] a in
                guard let self else { return "" }
                let names = await self.names()
                guard !names.isEmpty else { return "No Shortcuts on this Mac (or the Shortcuts app isn't set up)." }
                let q = a.trimmingCharacters(in: .whitespaces)
                let hits = q.isEmpty ? names : names.filter { $0.localizedCaseInsensitiveContains(q) || q.localizedCaseInsensitiveContains($0) }
                return (hits.isEmpty ? names : hits).prefix(80).joined(separator: "\n")
            },
            ModuleCommand(name: "shortcut.run", help: "Run one of the user's Apple Shortcuts. args: 'exact name' or 'exact name | text input'. Returns the Shortcut's text output. The first time a Shortcut runs, the user is asked on screen.") { [weak self] a in
                guard let self else { return "" }
                let p = a.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                guard let want = p.first, !want.isEmpty else { return "Say which Shortcut." }
                let names = await self.names()
                guard let name = names.first(where: { $0.caseInsensitiveCompare(want) == .orderedSame })
                        ?? names.first(where: { $0.localizedCaseInsensitiveContains(want) }) else {
                    return "No Shortcut called \(want). Use shortcut.list to see them."
                }
                let input = p.count > 1 ? p[1] : ""
                if !self.trusted.contains(name) {
                    switch await AskCard.shared.ask(title: "Run the Shortcut “\(name)”?",
                                                    detail: input.isEmpty ? "Notch hasn't run it before." : "With: \(input.prefix(120))") {
                    case .no: return "The user didn't want to run \(name)."
                    case .always: self.trusted.insert(name)
                    case .once: break
                    }
                }
                let (out, ok) = await Self.run(name, input: input)
                self.lastRun = (name, ok, Date())
                if !ok { return "\(name) didn't finish: \(out.isEmpty ? "no reason given" : out)" }
                return out.isEmpty ? "Ran \(name)." : "Ran \(name). Output:\n\(out.prefix(3000))"
            },
        ]
    }

    /// Names from `shortcuts list`, cached for 2 minutes (the list rarely changes).
    private func names() async -> [String] {
        if let c = cached, Date().timeIntervalSince(c.at) < 120 { return c.names }
        let (out, ok) = await Self.exec(["list"], timeout: 15)
        let n = ok ? out.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } : []
        cached = (n, Date())
        return n
    }

    nonisolated private static func run(_ name: String, input: String) async -> (String, Bool) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("notch-sc-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let outFile = tmp.appendingPathComponent("out.txt")
        var args = ["run", name, "--output-path", outFile.path, "--output-type", "public.plain-text"]
        if !input.isEmpty {
            let inFile = tmp.appendingPathComponent("in.txt")
            try? input.write(to: inFile, atomically: true, encoding: .utf8)
            args += ["--input-path", inFile.path]
        }
        let (err, ok) = await exec(args, timeout: 120)
        let out = (try? String(contentsOf: outFile, encoding: .utf8)) ?? ""
        return ok ? (out.trimmingCharacters(in: .whitespacesAndNewlines), true) : (err.trimmingCharacters(in: .whitespacesAndNewlines), false)
    }

    nonisolated private static func exec(_ args: [String], timeout: Double) async -> (String, Bool) {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
                p.arguments = args
                let o = Pipe(); p.standardOutput = o; p.standardError = o
                do { try p.run() } catch { cont.resume(returning: ("Shortcuts isn't available on this Mac.", false)); return }
                let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                let data = o.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit(); killer.cancel()
                cont.resume(returning: (String(decoding: data, as: UTF8.self), p.terminationStatus == 0))
            }
        }
    }
}

/// A small question card under the notch: Run once / Always / No. Non-activating (never takes focus);
/// answers No by itself after 45 s. Reusable by any module that needs a yes before doing something.
@MainActor
final class AskCard {
    enum Answer { case once, always, no }
    static let shared = AskCard()
    private var panel: NSPanel?
    private var pending: CheckedContinuation<Answer, Never>?

    func ask(title: String, detail: String, alwaysLabel: String = "Always") async -> Answer {
        if AppDelegate.devRun { return .no }                    // a test copy never asks (or acts) on the user's screen
        finish(.no)                                             // one question at a time
        return await withCheckedContinuation { c in
            pending = c
            show(AskView(title: title, detail: detail, alwaysLabel: alwaysLabel) { [weak self] a in self?.finish(a) })
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 45_000_000_000)
                self?.finish(.no)
            }
        }
    }

    private func finish(_ a: Answer) {
        guard let c = pending else { return }
        pending = nil
        c.resume(returning: a)
        panel?.orderOut(nil)
    }

    private func show(_ v: AskView) {
        if panel == nil {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.level = .statusBar; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]; p.hidesOnDeactivate = false
            panel = p
        }
        guard let panel, let screen = NSScreen.main else { return }
        let host = NSHostingView(rootView: v)
        host.frame.size = host.fittingSize
        panel.contentView = host
        let s = host.fittingSize
        let top = screen.frame.maxY - (screen.safeAreaInsets.top > 0 ? screen.safeAreaInsets.top : 24) - 10
        panel.setFrame(NSRect(x: screen.frame.midX - s.width / 2, y: top - s.height, width: s.width, height: s.height), display: true)
        panel.orderFrontRegardless()
    }
}

private struct AskView: View {
    let title: String
    let detail: String
    let alwaysLabel: String
    let answer: (AskCard.Answer) -> Void
    private let amber = NotchStyle.amber
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                Image(systemName: "hand.raised.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, amber)
                    .font(.system(size: 20))   // macOS density
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !detail.isEmpty {
                Text(detail).font(.system(size: 12)).foregroundStyle(.white.opacity(0.7)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                pill("Run", primary: true) { answer(.once) }
                pill(alwaysLabel, primary: false) { answer(.always) }
                Spacer(minLength: 0)
                pill("No", primary: false) { answer(.no) }
            }
        }
        .padding(12)
        .frame(width: 320, alignment: .leading)
        .notchGlass(cornerRadius: 16)
        .padding(10)
    }

    private func pill(_ t: String, primary: Bool, _ act: @escaping () -> Void) -> some View {
        GlassPill(title: t, primary: primary, action: act)
    }
}
