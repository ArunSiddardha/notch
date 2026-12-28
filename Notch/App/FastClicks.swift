//
//  FastClicks.swift
//  Optional, off for everyone until they switch it on: "Faster clicks" downloads a small open model (UI-Venus-1.5-2B,
//  Apache 2.0, 2.5 GB) that finds things on the screen by looking, on this Mac, so a click on an icon with no name
//  doesn't have to wait for Claude.
//
//  Notch never loads the model itself. A helper program (NotchClick, inside the app) starts when a click needs it and
//  ends after three quiet minutes, so the memory (about 4 GB while it works) is given back.
//
//  Order for "click X": the app's own control list, its menus, the words on screen, then this, then Claude.
//  It only clicks when all of these hold, else the ask goes to Claude as before:
//    - the model says the thing is on the screen, and then points at it (alone, it points at something 59 times out
//      of 60 even when the thing isn't there)
//    - what is under that point can be pressed
//    - neither the request nor what is under the point looks like sending, paying, deleting...
//  The picture goes to the helper through a pipe: never to disk, never off the Mac. Our own design.
//

import AppKit
import CryptoKit
import SwiftUI

@MainActor
final class FastClicks: NSObject, ObservableObject {
    static let shared = FastClicks()

    enum State: Equatable { case off, downloading(Double), checking, ready, failed(String) }
    @Published private(set) var state: State = .off

    static let minMemoryGB = 16.0
    static var memoryGB: Double { Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 }
    static var canRun: Bool { memoryGB >= minMemoryGB - 0.5 && helper != nil }
    static var helper: URL? {
        let u = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/NotchClick.app/Contents/MacOS/NotchClick")
        return FileManager.default.isExecutableFile(atPath: u.path) ? u : nil
    }

    /// One fixed version, with the fingerprint of every file: nothing else is ever accepted.
    private static let base = "https://huggingface.co/mlx-community/UI-Venus-1.5-2B-6bit/resolve/95e3994ac9d74fe047cf44c072f6569db62856e7/"
    private static let files: [(name: String, size: Int64, sha: String)] = [
        ("config.json", 2034, "306987badf0831b9dc2dab95cebdf985cbb2fdf7426e6d11fc8a29ff6dfc0046"),
        ("generation_config.json", 269, "1e241830b48b397cb0900101421df5450baddc7adf01e5fc86b5615865f3bae4"),
        ("chat_template.jinja", 5292, "3636d0f0bd6bef02654cdffdc447b79cb2cef8ab02cc75267345946291a489e4"),
        ("chat_template.json", 5499, "5c72a170d2a4a1a3bc5adad2e689ae28138a9700e5b8c96c0266331e86c0acce"),
        ("preprocessor_config.json", 390, "27225450ac9c6529872ee1924fcb0962ff5634834f817040f444118116f4e516"),
        ("processor_config.json", 1358, "019c52bb47be7c125889acfd4acca5cea2c3199671d32a473c02f710bff6e51b"),
        ("tokenizer.json", 11422650, "be75606093db2094d7cd20f3c2f385c212750648bd6ea4fb2bf507a6a4c55506"),
        ("tokenizer_config.json", 6200, "eb29d5b4084a1b88c2b2f653f8f3a3832fabbf00ba9751e494c45bf9c5475943"),
        ("model.safetensors.index.json", 82966, "33cca420e1d5e2189da197455d40f9443e6e9d40f131d81562bc891b3ea44939"),
        ("model.safetensors", 2464975767, "2882730dbeca4c0f68131c6f98f49943bf3cc08d063a66a963c3e500d8397c84"),
    ]
    private static var total: Int64 { files.reduce(0) { $0 + $1.size } }
    private static var folder: URL {
        if let f = ProcessInfo.processInfo.environment["NOTCH_CLICK_MODEL"] { return URL(fileURLWithPath: f, isDirectory: true) }     // tests only
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Notch/Models/UI-Venus-1.5-2B-6bit", isDirectory: true)
    }
    private static var doneMark: URL { folder.appendingPathComponent(".complete") }

    private override init() {
        super.init()
        if FileManager.default.fileExists(atPath: Self.doneMark.path) { state = .ready }
    }

    // MARK: switching it on and off

    private var work: Task<Void, Never>?

    func turnOn() {
        guard Self.canRun else { return }
        switch state { case .downloading, .checking, .ready: return; default: break }
        let free = (try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? 0
        guard free > Self.total + 5_000_000_000 else { state = .failed("Not enough free space: this needs 2.5 GB, and 5 GB left over."); return }
        state = .downloading(0)
        work = Task { [weak self] in
            do {
                try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
                var before: Int64 = 0
                for f in Self.files {
                    let to = Self.folder.appendingPathComponent(f.name)
                    if await Self.matches(to, f.sha) { before += f.size; continue }          // already here from an earlier try
                    let got = try await self?.fetch(f.name, startingAt: before)
                    guard let got else { return }
                    self?.state = .checking
                    guard await Self.matches(got, f.sha) else { try? FileManager.default.removeItem(at: got); throw Problem.damaged }
                    try? FileManager.default.removeItem(at: to)
                    try FileManager.default.moveItem(at: got, to: to)
                    before += f.size
                    self?.state = .downloading(Double(before) / Double(Self.total))
                }
                try Data().write(to: Self.doneMark)
                self?.state = .ready
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.state = .failed(error is Problem ? "The download arrived damaged. Try again." : "The download stopped. Check your connection and try again.")
            }
        }
    }

    /// Stops everything and deletes the model from this Mac.
    func turnOff() {
        work?.cancel(); work = nil
        download?.cancel(); download = nil
        stopHelper()
        if ProcessInfo.processInfo.environment["NOTCH_CLICK_MODEL"] == nil { try? FileManager.default.removeItem(at: Self.folder) }
        state = .off
    }

    private enum Problem: Error { case damaged }
    private nonisolated static func matches(_ u: URL, _ sha: String) async -> Bool {
        await Task.detached {
            guard let h = try? FileHandle(forReadingFrom: u) else { return false }
            defer { try? h.close() }
            var s = SHA256()
            while let d = try? h.read(upToCount: 8 << 20), !d.isEmpty { s.update(data: d); if Task.isCancelled { return false } }
            return s.finalize().map { String(format: "%02x", $0) }.joined() == sha
        }.value
    }

    private var download: URLSessionDownloadTask?
    private var progressWatch: NSKeyValueObservation?
    private func fetch(_ name: String, startingAt before: Int64) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            let t = URLSession.shared.downloadTask(with: URL(string: Self.base + name)!) { tmp, resp, err in
                guard let tmp, (resp as? HTTPURLResponse)?.statusCode == 200 else { cont.resume(throwing: err ?? URLError(.badServerResponse)); return }
                let keep = FileManager.default.temporaryDirectory.appendingPathComponent("notch-model-\(UUID().uuidString)")
                do { try FileManager.default.moveItem(at: tmp, to: keep); cont.resume(returning: keep) } catch { cont.resume(throwing: error) }
            }
            progressWatch = t.observe(\.countOfBytesReceived) { [weak self] t, _ in
                let p = Double(before + t.countOfBytesReceived) / Double(Self.total)
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    guard let self, case .downloading(let old) = self.state, p - old > 0.004 else { return }
                    self.state = .downloading(min(1, p))
                } }
            }
            download = t
            t.resume()
        }
    }

    // MARK: the helper program

    private var proc: Process?
    private var toHelper: FileHandle?
    private var lines: HelperLines?
    private var quit: DispatchWorkItem?
    private var busy = false

    /// The user has started talking: load the model now, so a click doesn't wait for it. Only on Macs with memory to spare.
    func wake() {
        guard state == .ready, !busy, Self.memoryGB >= 23, start() else { return }
        quitLater()
    }
    private func quitLater() {
        quit?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.stopHelper() }
        quit = w; DispatchQueue.main.asyncAfter(deadline: .now() + 180, execute: w)
    }

    private func start() -> Bool {
        if let p = proc, p.isRunning { return true }
        guard state == .ready, let exe = Self.helper else { return false }
        let p = Process(), i = Pipe(), o = Pipe()
        p.executableURL = exe; p.arguments = [Self.folder.path]
        p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
        _ = fcntl(i.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        guard (try? p.run()) != nil else { return false }
        proc = p; toHelper = i.fileHandleForWriting; lines = HelperLines(o.fileHandleForReading)
        return true
    }
    private func stopHelper() {
        quit?.cancel(); quit = nil
        try? toHelper?.close(); toHelper = nil; lines = nil
        if let p = proc, p.isRunning { p.terminate() }
        proc = nil
    }

    /// Where the thing is, as fractions of the picture; nil = not there, not sure, or too slow.
    func find(_ what: String, in png: Data) async -> CGPoint? {
        guard state == .ready, !busy else { return nil }
        busy = true; defer { busy = false }
        guard start(), let out = toHelper, let lines else { return nil }
        quitLater()
        guard var head = try? JSONSerialization.data(withJSONObject: ["cmd": String(what.prefix(200)), "bytes": png.count]) else { return nil }
        head.append(0x0A)
        let sent = await Task.detached { [head] in (try? out.write(contentsOf: head)) != nil && (try? out.write(contentsOf: png)) != nil }.value
        guard sent else { stopHelper(); return nil }
        // the first answer also waits for the model to load
        let by = Date().addingTimeInterval(8)
        while let l = await lines.next(before: by) {
            if l["ready"] != nil { continue }
            guard let x = l["x"] as? Double, let y = l["y"] as? Double else { return nil }
            return CGPoint(x: x, y: y)
        }
        stopHelper()                       // too slow or gone: start clean next time
        return nil
    }

    // MARK: the click

    /// Words that, on top of QuickClick.risky, are left to Claude here: this step can point at a button that has no name.
    private static let alsoRisky = ["trash", "bin", "garbage", "rubbish", "waste", "paper plane", "airplane", "plane icon", "cart", "checkmark", "phone", "hang up", "power", "discard", "clear", "block", "report", "leave", "unsubscribe", "cancel", "confirm", "accept", "agree", "approve", "install", "subscribe", "call", "share", "reply", "tweet", "like", "follow"]
    static func risky(_ s: String) -> Bool {
        let l = s.lowercased()
        return (QuickClick.risky + alsoRisky).contains { l.contains($0) }
    }

    /// "Clicked it." or nil: ask Claude.
    static func tryClick(_ what: String, allowedToLook: Bool) async -> String? {
        guard shared.state == .ready, allowedToLook, MacStep.canControlInput, !risky(what) else { return nil }
        guard let app = PersonalContext.visibleApp(), app.bundleIdentifier != Bundle.main.bundleIdentifier, !Privacy.isPrivate(app) else { return nil }
        let t0 = Date()
        guard let (png, frame, _) = await TextClick.captureFrontWindow(app), let f = await shared.find(what, in: png) else {
            log("FASTCLICK '\(what)': not there or not sure, \(ms(t0)) ms"); return nil
        }
        let p = CGPoint(x: frame.minX + f.x * frame.width, y: frame.minY + f.y * frame.height)
        // still the same window in the same place?
        guard PersonalContext.visibleApp()?.processIdentifier == app.processIdentifier, let now = LiveMarks.frontWindow(of: app.processIdentifier),
              abs(now.minX - frame.minX) + abs(now.minY - frame.minY) + abs(now.width - frame.width) < 4 else { return nil }
        guard let under = pressable(at: p, in: app.processIdentifier) else { log("FASTCLICK '\(what)': nothing to press there, \(ms(t0)) ms"); return nil }
        guard !risky(under) else { log("FASTCLICK '\(what)': '\(under)' looks risky, \(ms(t0)) ms"); return nil }
        MacStep.click(at: p)
        log("FASTCLICK '\(what)' -> '\(under)' at \(Int(p.x)),\(Int(p.y)), \(ms(t0)) ms")
        return under.isEmpty ? "Clicked it." : "Clicked \(under.prefix(40))."
    }

    /// The names of what is under the point, if it or something just around it can be pressed. nil = plain page.
    static func pressable(at p: CGPoint, in pid: pid_t) -> String? {
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.25)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(root, Float(p.x), Float(p.y), &hit) == .success, var el = hit else { return nil }
        func text(_ e: AXUIElement, _ k: String) -> String { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? (v as? String ?? "") : "" }
        var names: [String] = [], can = false
        for _ in 0..<5 {
            names += [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXIdentifierAttribute].map { text(el, $0) }
            let role = text(el, kAXRoleAttribute)
            if role == kAXStaticTextRole { names.append(text(el, kAXValueAttribute)) }
            var acts: CFArray?
            AXUIElementCopyActionNames(el, &acts)
            if (acts as? [String] ?? []).contains(kAXPressAction) || (QuickClick.clickableRoles.contains(role) && ![kAXStaticTextRole, kAXCellRole, kAXRowRole].contains(role)) { can = true; break }
            var up: AnyObject?
            guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &up) == .success, let u = up else { break }
            el = u as! AXUIElement
            if [kAXWindowRole, "AXWebArea", kAXScrollAreaRole].contains(text(el, kAXRoleAttribute)) { break }
        }
        return can ? (names.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? "") : nil
    }

    private static func ms(_ t: Date) -> Int { Int(Date().timeIntervalSince(t) * 1000) }
    private static func log(_ s: String) { if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print(s) } }
}

/// The helper's answers, one JSON object per line.
private final class HelperLines: @unchecked Sendable {
    private let lock = NSLock()
    private var ready: [[String: Any]] = [], buf = Data(), ended = false
    init(_ h: FileHandle) {
        h.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard let self else { h.readabilityHandler = nil; return }
            self.lock.withLock {
                if d.isEmpty { self.ended = true; h.readabilityHandler = nil; return }
                self.buf.append(d)
                while let i = self.buf.firstIndex(of: 0x0A) {
                    if let j = try? JSONSerialization.jsonObject(with: self.buf[self.buf.startIndex..<i]) as? [String: Any] { self.ready.append(j) }
                    self.buf = Data(self.buf[self.buf.index(after: i)...])
                }
            }
        }
    }
    func next(before: Date) async -> [String: Any]? {
        while Date() < before {
            let (l, end) = lock.withLock { (ready.isEmpty ? nil : ready.removeFirst(), ended) }
            if let l { return l }
            if end { return nil }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        return nil
    }
}

struct FastClicksSettings: View {
    @ObservedObject private var f = FastClicks.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Find buttons on this Mac")
                Spacer()
                switch f.state {
                case .off, .failed: Button("Download 2.5 GB") { f.turnOn() }.disabled(!FastClicks.canRun)
                case .downloading(let p): ProgressView(value: p).frame(width: 110); Button("Cancel") { f.turnOff() }
                case .checking: Text("Checking the download").foregroundStyle(.secondary); ProgressView().controlSize(.small)
                case .ready: Button("Turn off and delete") { f.turnOff() }
                }
            }
            Text(note).font(.notch(11)).foregroundStyle(.secondary)
        }
    }
    private var note: String {
        if !FastClicks.canRun { return "This needs a Mac with 16 GB of memory or more." }
        if case .failed(let why) = f.state { return why }
        return "Optional. A small open model (UI-Venus) finds icons and buttons without waiting for Claude. It runs only on this Mac and uses about 4 GB of memory while it works, given back after three minutes. When it isn't sure, Claude does the click as before."
    }
}
