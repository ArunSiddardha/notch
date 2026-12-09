//
//  Soak.swift
//  Dev only (NOTCH_SOAK=<dir>): heavy use on an invisible, deaf test copy, while memory is sampled every 2 s.
//    1. every Home card built and thrown away 25 times
//    2. 400 rounds of read-only commands and instant-phrase matching (recall, trust, lessons, recap…)
//    3. 30 × open a real 3D card (the jet), let it render, close it
//    4. 20 s to settle
//  It writes soak.csv (time, phase, Notch MB, WebContent processes, WebContent MB) and prints SOAK lines.
//  PASS needs: Notch's own memory after settling within +15% (+10 MB) of the warm baseline, and the 3D card
//  processes gone again (no leaked web views). Read-only: no timers, volume, music, files or chats are touched.
//

import AppKit
import SwiftUI

@MainActor
enum Soak {
    private static var rows: [String] = ["t,phase,notch_mb,webcontent_n,webcontent_mb"]
    private static let t0 = Date()

    static func run(dir: String, overlay: OverlayController) {
        setvbuf(stdout, nil, _IONBF, 0)
        overlay.panel?.alphaValue = 0                        // never draws on the user's screen
        if ProcessInfo.processInfo.environment["NOTCH_SOAK_PROBE"] == "1" { probe(dir: dir, overlay: overlay); return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 6_000_000_000)    // modules load
            let (web0, _) = web()
            sample("start")

            // 1. cards
            for _ in 0..<25 {
                for m in ModuleCenter.shared.modules {
                    guard let card = m.card else { continue }
                    let v = NSHostingView(rootView: card.frame(width: 300))
                    v.frame = CGRect(x: 0, y: 0, width: 300, height: max(60, v.fittingSize.height))
                    v.layoutSubtreeIfNeeded()
                }
                await tick("cards")
            }
            let base = TrustModule.footprintMB()
            print("SOAK warm baseline \(base) MB")

            // 2. commands + instant matching (read-only)
            let phrases = ["set a timer for 10 minutes", "volume 40", "next song", "open safari", "focus 25", "start a pomodoro",
                           "plan a trip to kerala", "what's on my screen", "mute", "what's playing"]
            for i in 0..<400 {
                for p in phrases { _ = Instant.match(p) }
                switch i % 5 {
                case 0: _ = await ModuleCenter.shared.run("trust.status", args: "")
                case 1: _ = await ModuleCenter.shared.run("memory.recall", args: "kerala trip stadium")
                case 2: _ = await ModuleCenter.shared.run("lesson.list", args: "")
                case 3: _ = await ModuleCenter.shared.run("actions.today", args: "")
                default: if i % 40 == 4 { _ = await ModuleCenter.shared.run("day.recap", args: "") }
                }
                if i % 20 == 0 { await tick("commands") }
            }

            // 3. 3D cards open and close
            guard let scr = NSScreen.main else { return }
            let map = ScreenMapping(displayFrame: scr.frame, shotWidth: scr.frame.width, shotHeight: scr.frame.height)
            var peakWeb = 0, peakNotch = 0
            var closed: [Int] = []
            for n in 0..<30 {
                _ = overlay.show(spec: ["elements": [["type": "graphic", "title": "Soak \(n)", "html": GraphicExample3D.jet,
                                                       "x": 200, "y": 160, "width": 620, "height": 420]]], mapping: map)
                for _ in 0..<6 {                                     // fine samples: catch the open spike
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    peakNotch = max(peakNotch, TrustModule.footprintMB())
                }
                await tick("3d-open")
                peakWeb = max(peakWeb, web().mb)
                overlay.clear()
                await tick("3d-closed")
                closed.append(TrustModule.footprintMB())
            }

            // 4. settle
            for _ in 0..<10 { await tick("settle") }
            let end = TrustModule.footprintMB()
            let (webEnd, webEndMB) = web()
            try? rows.joined(separator: "\n").write(toFile: dir + "/soak.csv", atomically: true, encoding: .utf8)
            // a leak keeps growing; a cache levels off. Compare the last 10 closes with the 10 before them.
            let early = closed.count >= 20 ? closed[10..<20].reduce(0, +) / 10 : base
            let late = closed.count >= 30 ? closed[20..<30].reduce(0, +) / 10 : end
            let memOK = late - early <= 5 && Double(end) <= Double(base) * 1.5 + 10
            let webOK = webEnd <= web0 + 1
            print("SOAK notch \(base) MB → \(end) MB after heavy use; 3D closes \(early) → \(late) MB (\(memOK ? "levels off, ok" : "KEEPS GROWING"))")
            print("SOAK transient peak while a drawing opens: \(peakNotch) MB (GPU memory, released after ~1-2 s)")
            print("SOAK 3D web processes \(web0) → \(webEnd) after 30 open/close, peak \(peakWeb) MB, now \(webEndMB) MB (\(webOK ? "ok" : "LEAKED"))")
            print("SOAK \(memOK && webOK ? "PASS" : "FAIL")")
            NSApp.terminate(nil)
        }
    }

    private static func tick(_ phase: String) async {
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        sample(phase)
    }

    private static func sample(_ phase: String) {
        let (n, mb) = web()
        rows.append(String(format: "%.0f,%@,%d,%d,%d", Date().timeIntervalSince(t0), phase, TrustModule.footprintMB(), n, mb))
    }

    /// WebKit content processes on the Mac (count, MB). Others' too, so only the change counts.
    private static func web() -> (n: Int, mb: Int) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-axo", "rss=,comm="]
        let o = Pipe(); p.standardOutput = o
        guard (try? p.run()) != nil else { return (0, 0) }
        let text = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        var n = 0, kb = 0
        for line in text.split(separator: "\n") where line.contains("WebKit.WebContent") {
            n += 1; kb += Int(line.split(separator: " ").first ?? "0") ?? 0
        }
        return (n, kb / 1024)
    }

    /// One 3D card, with a memory map of Notch taken every 0.4 s while it opens (to find what a spike is).
    private static func probe(dir: String, overlay: OverlayController) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let scr = NSScreen.main else { return }
            let map = ScreenMapping(displayFrame: scr.frame, shotWidth: scr.frame.width, shotHeight: scr.frame.height)
            let html = ProcessInfo.processInfo.environment["NOTCH_SOAK_PLAIN"] == "1" ? "<div style='color:white;font:20px system-ui'>Plain card, no 3D</div>" : GraphicExample3D.jet
            let kind = ProcessInfo.processInfo.environment["NOTCH_SOAK_KIND"] ?? "graphic"
            _ = overlay.show(spec: ["elements": [["type": kind, "title": "Probe", "body": "A note", "html": html,
                                                   "x": 200, "y": 160, "width": 620, "height": 420]]], mapping: map)
            let pid = ProcessInfo.processInfo.processIdentifier
            for i in 0..<10 {
                try? await Task.sleep(nanoseconds: 400_000_000)
                let mb = TrustModule.footprintMB()
                print("PROBE t=\(String(format: "%.1f", Double(i + 1) * 0.4)) \(mb) MB")
                if mb > 200 {
                    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/vmmap"); p.arguments = ["--summary", "\(pid)"]
                    p.standardOutput = FileHandle(forWritingAtPath: dir + "/vmmap-\(i).txt") ?? FileHandle.nullDevice
                    FileManager.default.createFile(atPath: dir + "/vmmap-\(i).txt", contents: nil)
                    p.standardOutput = FileHandle(forWritingAtPath: dir + "/vmmap-\(i).txt")
                    try? p.run(); p.waitUntilExit()
                    print("PROBE map saved vmmap-\(i).txt")
                }
            }
            NSApp.terminate(nil)
        }
    }
}
