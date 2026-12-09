//
//  DownloadsModule.swift
//  Download progress in the notch, like iPhone. Watches ~/Downloads with a
//  file-system event source (no polling); refreshes sizes once a second only
//  while a download is actually in progress.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

private struct DownloadsEntry: Identifiable, Equatable {
    var id: String            // final file path (expected path while downloading)
    var name: String
    var url: URL              // current location on disk
    var bytes: Int64
    var total: Int64?
    var inProgress: Bool
    var date: Date

    var fraction: Double? {
        guard let t = total, t > 0 else { return nil }
        return min(1, max(0, Double(bytes) / Double(t)))
    }
}

@MainActor
final class DownloadsModule: NotchModule {
    let id = "downloads"
    let title = "Downloads"
    let symbol = "arrow.down.circle"

    private let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    nonisolated private static let tempExts: Set<String> = ["crdownload", "download", "part"]

    private var active: [DownloadsEntry] = [] { didSet { if active != oldValue { objectWillChange.send() } } }
    private var recent: [DownloadsEntry] = [] { didSet { if recent != oldValue { objectWillChange.send() } } }
    private var doneUntil: Date?
    private var lastDone: DownloadsEntry?

    private var source: DispatchSourceFileSystemObject?
    private var progressTimer: Timer?
    private var doneTimer: Timer?
    private var started = false

    // MARK: NotchModule

    var livePriority: Int {
        if let u = doneUntil, u > Date(), lastDone != nil { return 30 }
        return active.isEmpty ? 0 : 18
    }

    private var showingDone: Bool {
        if let u = doneUntil, u > Date(), lastDone != nil { return true }
        return false
    }

    var compactLeading: AnyView? {
        if showingDone, let d = lastDone {
            return AnyView(DownloadsFileIcon(path: d.url.path, size: 18))
        }
        guard let a = active.first else { return nil }
        return AnyView(DownloadsRing(progress: a.fraction, size: 18, line: 2, arrow: true))
    }

    var compactTrailing: AnyView? {
        if showingDone {
            return AnyView(Text("Done")
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(NotchStyle.mint).lineLimit(1))
        }
        guard let a = active.first else { return nil }
        let text: String
        if let f = a.fraction { text = "\(Int((f * 100).rounded()))%" }
        else { text = DownloadsFormat.size(a.bytes) }
        return AnyView(Text(text)
            .font(.system(size: 13, weight: .medium, design: .rounded))
            .monospacedDigit().foregroundStyle(.white).lineLimit(1))
    }

    var card: AnyView? { AnyView(DownloadsCard(module: self)) }
    var quiet: Bool { recent.isEmpty && livePriority == 0 }

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "downloads.list",
                          help: "List downloads in progress and recent downloads from the Downloads folder. args: none") { [weak self] _ in
                self?.listCommand() ?? "Downloads unavailable."
            },
            ModuleCommand(name: "downloads.open_last",
                          help: "Open the newest finished download. args: none") { [weak self] _ in
                guard let e = self?.newestDone else { return "No recent downloads." }
                NSWorkspace.shared.open(e.url)
                return "Opened \(e.name)."
            },
            ModuleCommand(name: "downloads.reveal_last",
                          help: "Show the newest finished download in Finder. args: none") { [weak self] _ in
                guard let e = self?.newestDone else { return "No recent downloads." }
                NSWorkspace.shared.activateFileViewerSelecting([e.url])
                return "Showing \(e.name) in Finder."
            },
        ]
    }

    /// Reading ~/Downloads can wait on macOS's folder-access prompt; on the main thread that froze launch (9 Dec).
    /// All folder reads happen on this queue; only the results touch the UI.
    nonisolated private static let io = DispatchQueue(label: "notch.downloads.io", qos: .utility)

    func start() {
        guard !started else { return }
        started = true
        let d = dir
        Self.io.async { [weak self] in
            let found = Self.read(d)
            let fd = open(d.path, O_EVTONLY)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { if fd >= 0 { close(fd) }; return }
                    if let found { self.apply(found, initial: true) }
                    guard fd >= 0 else { return }   // no access to Downloads: stay quiet
                    let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
                    s.setEventHandler { [weak self] in
                        Task { @MainActor in self?.scan(initial: false) }
                    }
                    s.setCancelHandler { close(fd) }
                    s.resume()
                    self.source = s
                }
            }
        }
    }

    // MARK: Card actions

    fileprivate var rows: [DownloadsEntry] { Array((active + recent).prefix(3)) }

    fileprivate func reveal(_ e: DownloadsEntry) {
        NSWorkspace.shared.activateFileViewerSelecting([e.url])
    }

    fileprivate func showAll() { NSWorkspace.shared.open(dir) }

    private var newestDone: DownloadsEntry? { recent.first }

    // MARK: Scanning

    private func scan(initial: Bool) {
        let d = dir
        Self.io.async { [weak self] in
            let found = Self.read(d)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { if let found { self?.apply(found, initial: initial) } }
            }
        }
    }

    /// The folder read, off the main thread: (in progress, finished in the last 2 h), newest first.
    nonisolated private static func read(_ dir: URL) -> (inProg: [DownloadsEntry], done: [DownloadsEntry])? {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return nil }
        let cutoff = Date().addingTimeInterval(-2 * 3600)
        var inProg: [DownloadsEntry] = []
        var done: [DownloadsEntry] = []
        for u in urls {
            let ext = u.pathExtension.lowercased()
            let vals = try? u.resourceValues(forKeys: Set(keys))
            let mod = vals?.contentModificationDate ?? .distantPast
            if Self.tempExts.contains(ext) {
                let final = dir.appendingPathComponent(u.deletingPathExtension().lastPathComponent)
                var bytes = Int64(vals?.fileSize ?? 0)
                var total: Int64?
                if ext == "download" {
                    let plist = NSDictionary(contentsOf: u.appendingPathComponent("Info.plist"))
                    if let so = plist?["DownloadEntryProgressBytesSoFar"] as? NSNumber { bytes = so.int64Value }
                    if let t = plist?["DownloadEntryProgressTotalToLoad"] as? NSNumber, t.int64Value > 0 { total = t.int64Value }
                }
                inProg.append(DownloadsEntry(id: final.path, name: final.lastPathComponent, url: u,
                                             bytes: bytes, total: total, inProgress: true, date: mod))
            } else if mod > cutoff {
                done.append(DownloadsEntry(id: u.path, name: u.lastPathComponent, url: u,
                                           bytes: Int64(vals?.fileSize ?? 0), total: nil, inProgress: false, date: mod))
            }
        }
        inProg.sort { $0.date > $1.date }
        done.sort { $0.date > $1.date }
        return (inProg, done)
    }

    private func apply(_ found: (inProg: [DownloadsEntry], done: [DownloadsEntry]), initial: Bool) {
        let fm = FileManager.default
        let inProg = found.inProg, done = found.done
        if !initial {
            let gone = active.filter { a in !inProg.contains { $0.id == a.id } }
            for g in gone {
                let finalURL = URL(fileURLWithPath: g.id)
                if fm.fileExists(atPath: finalURL.path) {
                    finished(done.first { $0.id == g.id } ?? DownloadsEntry(id: g.id, name: g.name, url: finalURL, bytes: g.bytes, total: nil, inProgress: false, date: Date()))
                } else if let fresh = done.first(where: { d in Date().timeIntervalSince(d.date) < 15 && !recent.contains(where: { r in r.id == d.id }) }) {
                    finished(fresh)   // browser renamed the file (e.g. "Unconfirmed 123")
                }
            }
        }
        withAnimation(NotchStyle.spring) {
            active = inProg
            recent = done
        }
        updateTimer()
    }

    private func finished(_ e: DownloadsEntry) {
        lastDone = e
        doneUntil = Date().addingTimeInterval(4)
        doneTimer?.invalidate()
        let t = Timer(timeInterval: 4.1, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.objectWillChange.send() }
        }
        RunLoop.main.add(t, forMode: .common)
        doneTimer = t
        objectWillChange.send()
    }

    private func updateTimer() {
        if !active.isEmpty, progressTimer == nil {
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.scan(initial: false) }
            }
            t.tolerance = 0.3
            RunLoop.main.add(t, forMode: .common)
            progressTimer = t
        } else if active.isEmpty {
            progressTimer?.invalidate(); progressTimer = nil
        }
    }

    private func listCommand() -> String {
        var lines: [String] = []
        for a in active {
            let p = a.fraction.map { "\(Int(($0 * 100).rounded()))%" } ?? DownloadsFormat.size(a.bytes)
            lines.append("Downloading \(a.name): \(p)")
        }
        for r in recent.prefix(5) { lines.append("\(r.name) (\(DownloadsFormat.size(r.bytes)), \(DownloadsFormat.ago(r.date)))") }
        return lines.isEmpty ? "No downloads in progress or in the last 2 hours." : lines.joined(separator: "; ")
    }
}

// MARK: - Formatting

private enum DownloadsFormat {
    static func size(_ b: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }
    private static let rel: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter(); f.unitsStyle = .short; return f
    }()
    static func ago(_ d: Date) -> String { rel.localizedString(for: d, relativeTo: Date()) }
}

// MARK: - Views

private struct DownloadsFileIcon: View {
    var path: String
    var size: CGFloat
    var inProgressName: String? = nil
    var body: some View {
        Image(nsImage: icon)
            .resizable().interpolation(.high)
            .frame(width: size, height: size)
    }
    private var icon: NSImage {
        if let n = inProgressName {
            let t = UTType(filenameExtension: (n as NSString).pathExtension) ?? .data
            return NSWorkspace.shared.icon(for: t)
        }
        return NSWorkspace.shared.icon(forFile: path)
    }
}

private struct DownloadsRing: View {
    var progress: Double?
    var size: CGFloat
    var line: CGFloat
    var arrow = false
    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.16), lineWidth: line)
            Circle()
                .trim(from: 0, to: max(0.02, progress ?? 0.25))
                .stroke(NotchStyle.mint, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 1), value: progress)
            if arrow {
                Image(systemName: "arrow.down")
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
    }
}

private struct DownloadsBar: View {
    var fraction: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.14))
                Capsule().fill(NotchStyle.accent).frame(width: max(3, g.size.width * fraction))
            }
        }
        .frame(height: 3)
    }
}

private struct DownloadsRow: View {
    let entry: DownloadsEntry
    let module: DownloadsModule

    var body: some View {
        Button {
            if !entry.inProgress { module.reveal(entry) }
        } label: {
            HStack(spacing: 10) {
                DownloadsFileIcon(path: entry.url.path, size: 28, inProgressName: entry.inProgress ? entry.name : nil)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1).truncationMode(.middle)
                    if entry.inProgress, let f = entry.fraction {
                        DownloadsBar(fraction: f)
                    }
                    Text(subtitle)
                        .font(NotchStyle.number(11, .regular))
                        .foregroundStyle(NotchStyle.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(entry.inProgress ? "Downloading \(entry.name)" : "Show \(entry.name) in Finder")
    }

    private var subtitle: String {
        if entry.inProgress {
            if let t = entry.total {
                return "\(DownloadsFormat.size(entry.bytes)) of \(DownloadsFormat.size(t))"
            }
            return "\(DownloadsFormat.size(entry.bytes)) so far"
        }
        return "\(DownloadsFormat.size(entry.bytes))  \u{00B7}  \(DownloadsFormat.ago(entry.date))"
    }
}

private struct DownloadsCard: View {
    @ObservedObject var module: DownloadsModule
    var body: some View {
        NotchStyle.card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    NotchStyle.heading("arrow.down.circle", "Downloads")
                    Spacer()
                    Button { module.showAll() } label: {
                        Text("Show all")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(NotchStyle.secondary)
                            .padding(.horizontal, 6)
                            .frame(minHeight: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open Downloads folder")
                }
                let rows = module.rows
                if rows.isEmpty {
                    Text("No recent downloads")
                        .font(.system(size: 13))
                        .foregroundStyle(NotchStyle.secondary)
                } else {
                    ForEach(rows) { e in DownloadsRow(entry: e, module: module) }
                }
            }
            .animation(NotchStyle.spring, value: module.rows)
        }
    }
}
