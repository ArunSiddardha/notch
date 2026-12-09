//
//  UsageSoak.swift
//  Dev only (NOTCH_USAGE_SOAK=<dir>): which kind of ask keeps memory? Runs real asks through Agent.ask on an
//  invisible, silent test copy (the screenshot comes from NOTCH_TEST_IMAGE), in rounds by kind, and records
//  Notch's own phys_footprint before and after each ask and after each round settles:
//    screen ("What's on my screen?") · words (a short fact) · diagram (2D explanation) · 3D (live 3D model)
//  Then the overlay is cleared and it settles 20 s. Prints a table and writes usage-soak.csv.
//  PASS when nothing keeps more than 60 MB after the clear. Our own design.
//

import AppKit

@MainActor
enum UsageSoak {
    struct Row { let kind: String; let ask: String; let before: Int; let after: Int; let secs: Double }

    static func run(dir: String, agent: Agent, overlay: OverlayController) {
        setvbuf(stdout, nil, _IONBF, 0)
        overlay.panel?.alphaValue = 0
        let rounds: [(String, [String])] = [
            ("screen", ["What's on my screen?", "Summarise what's on my screen in one line", "What is the first day of this plan?"]),
            ("words", ["What does Theyyam mean?", "How far is Kozhikode from Wayanad?", "What is the capital of Kerala?"]),
            ("diagram", ["Explain how a transformer's attention works with a diagram", "Explain how a 12 V LED circuit works with a diagram"]),
            ("3d", ["Show me a heart in 3D", "Show me a jet engine in 3D"]),
        ]
        // NOTCH_USAGE_KINDS=words,3d limits the rounds; NOTCH_USAGE_VMMAP=1 saves a memory map at each peak and after each clear
        let only = Set((ProcessInfo.processInfo.environment["NOTCH_USAGE_KINDS"] ?? "").split(separator: ",").map(String.init))
        let maps = ProcessInfo.processInfo.environment["NOTCH_USAGE_VMMAP"] == "1"
        func vmmap(_ name: String) {
            guard maps else { return }
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/vmmap")
            p.arguments = ["--summary", "\(ProcessInfo.processInfo.processIdentifier)"]
            FileManager.default.createFile(atPath: dir + "/vmmap-\(name).txt", contents: nil)
            p.standardOutput = FileHandle(forWritingAtPath: dir + "/vmmap-\(name).txt"); p.standardError = FileHandle.nullDevice
            try? p.run(); p.waitUntilExit()
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 6_000_000_000)        // modules load
            let start = TrustModule.footprintMB()
            print("USAGE start \(start) MB")
            var rows: [Row] = []
            var afterRound: [(String, Int)] = []
            for (kind, asks) in rounds where only.isEmpty || only.contains(kind) {
                for (n, q) in asks.enumerated() {
                    let b = TrustModule.footprintMB(), t0 = Date()
                    agent.ask(q)
                    // wait until the ask is done (phase back to idle) or 150 s
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    while agent.phase != .idle && Date().timeIntervalSince(t0) < 150 { try? await Task.sleep(nanoseconds: 500_000_000) }
                    try? await Task.sleep(nanoseconds: 4_000_000_000)    // let drawing finish
                    let a = TrustModule.footprintMB()
                    if a - b > 150 || kind == "3d" { vmmap("\(kind)-\(n)-open") }
                    rows.append(Row(kind: kind, ask: q, before: b, after: a, secs: Date().timeIntervalSince(t0)))
                    print("USAGE \(kind) \(b) → \(a) MB (\(String(format: "%.0f", Date().timeIntervalSince(t0))) s): \(q)")
                }
                overlay.clear()
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                afterRound.append((kind, TrustModule.footprintMB()))
                vmmap("\(kind)-cleared")
                print("USAGE after \(kind) round + clear: \(afterRound.last!.1) MB")
            }
            overlay.clear()
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            let end = TrustModule.footprintMB()
            var csv = "kind,ask,before_mb,after_mb,secs\n"
            for r in rows { csv += "\(r.kind),\"\(r.ask)\",\(r.before),\(r.after),\(String(format: "%.0f", r.secs))\n" }
            for (k, m) in afterRound { csv += "\(k)-settled,,,\(m),\n" }
            csv += "end,,,\(end),\n"
            try? csv.write(toFile: dir + "/usage-soak.csv", atomically: true, encoding: .utf8)
            var prev = start
            for (k, m) in afterRound { print("USAGE kept by \(k): \(m - prev) MB"); prev = m }
            print("USAGE start \(start) MB → end \(end) MB (kept \(end - start) MB) \(end - start <= 60 ? "PASS" : "FAIL")")
            NSApp.terminate(nil)
        }
    }
}
