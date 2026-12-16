//
//  TestBrowser.swift
//  Dev only (NOTCH_TEST_BROWSER=1 with NOTCH_TEST_IMAGE=<png>): pages Notch opens are rendered by a headless Chrome with
//  its own empty profile, and the test screenshot becomes that page. Multi-page lessons can be tested without
//  touching the user's browser or screen. Anything that would click or type is refused.
//

import AppKit

@MainActor
enum TestBrowser {
    private static var page: CGImage?
    private static var top = 0

    static func perform(_ s: MacStep) async -> (String, Bool)? {
        let env = ProcessInfo.processInfo.environment
        guard env["NOTCH_TEST_BROWSER"] == "1", let shot = env["NOTCH_TEST_IMAGE"] else { return nil }
        switch s.kind {
        case .open_url:
            print("BROWSER open \(s.value)")
            guard let u = URL(string: s.value), ["http", "https"].contains(u.scheme ?? "") else { return ("Can't open that.", true) }
            let tall = shot + ".tall.png"
            try? FileManager.default.removeItem(atPath: tall)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
            p.arguments = ["--headless", "--disable-gpu", "--hide-scrollbars", "--user-data-dir=\(shot).profile", "--window-size=1440,6000",
                           "--virtual-time-budget=6000", "--screenshot=\(tall)", u.absoluteString]
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return ("Couldn't open it.", true) }
            for _ in 0..<150 where p.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
            if p.isRunning { p.terminate() }
            guard let rep = FileManager.default.contents(atPath: tall).flatMap({ NSBitmapImageRep(data: $0) }) else { return ("Opened \(s.value), but the page is blank.", false) }
            page = rep.cgImage; top = 0
            write(shot)
            return ("Opened \(s.value) in Chrome.", false)
        case .scroll:
            top = max(0, min(5100, top + (s.value.lowercased().contains("up") ? -720 : 720)))
            print("BROWSER scroll to \(top)")
            write(shot)
            return ("Scrolled.", false)
        case .open_app: print("BROWSER open_app \(s.value)"); return ("Opened \(s.value).", false)
        case .read_page: return nil
        default: print("BROWSER refused \(s.summary)"); return ("Not allowed in this test.", true)
        }
    }

    private static func write(_ path: String) {
        guard let c = page?.cropping(to: CGRect(x: 0, y: top, width: 1440, height: 900)) else { return }
        try? NSBitmapImageRep(cgImage: c).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
