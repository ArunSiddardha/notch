//
//  ShelfModule.swift
//  A file shelf in the notch: drop files, drag them back out, open, AirDrop.
//

import AppKit
import SwiftUI

@MainActor
final class ShelfModule: NotchModule {
    let id = "shelf"
    let title = "Shelf"
    let symbol = "tray.full"

    private static let defaultsKey = "shelfFiles"
    private(set) var files: [URL] = []
    private var recentlyAdded = 0
    private var resetTask: Task<Void, Never>?

    var livePriority: Int { recentlyAdded > 0 ? 2 : 0 }
    var compactLeading: AnyView? {
        guard recentlyAdded > 0 else { return nil }
        return AnyView(Image(systemName: "tray.and.arrow.down.fill")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white))
    }
    var compactTrailing: AnyView? {
        guard recentlyAdded > 0 else { return nil }
        return AnyView(Text("+\(recentlyAdded)")
            .font(NotchStyle.number(12, .semibold))
            .foregroundStyle(NotchStyle.mint))
    }
    var card: AnyView? { AnyView(ShelfCard(module: self)) }
    var quiet: Bool { files.isEmpty }

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "shelf.list", help: "List the files on the notch shelf.") { [weak self] _ in
                guard let self, !self.files.isEmpty else { return "The shelf is empty." }
                return "\(self.files.count) file(s): " + self.files.map(\.lastPathComponent).joined(separator: ", ")
            },
            ModuleCommand(name: "shelf.ask", help: "Open the chat with shelf files attached so the user can ask about them. args: optional file name fragment (default: all files).") { [weak self] args in
                guard let self, !self.files.isEmpty else { return "The shelf is empty." }
                let q = args.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let match = q.isEmpty ? self.files : self.files.filter { $0.lastPathComponent.lowercased().contains(q) }
                guard !match.isEmpty else { return "No shelf file matches \"\(q)\"." }
                ModuleCenter.shared.onAskAboutFiles?(match)
                return "Opened chat with \(match.count) file\(match.count == 1 ? "" : "s")"
            },
            ModuleCommand(name: "shelf.convert", help: "Convert a shelf file: photos to JPG or PNG, videos to MP4, a smaller 720p MP4 or audio only, PDFs to a smaller PDF. The copy goes next to the original. args: 'file name fragment | jpg|png|mp4|smaller mp4|audio|smaller pdf'.") { [weak self] a in
                guard let self else { return "" }
                let p = a.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                let q = p.first ?? ""
                guard let f = self.files.first(where: { q.isEmpty || $0.lastPathComponent.lowercased().contains(q) }) else { return "No shelf file like that." }
                let want = p.count > 1 ? p[1] : ""
                let opts = Converter.options(for: f)
                guard let o = opts.first(where: { want.contains("small") ? $0.id.contains("small") : want.contains("audio") ? $0.id == "m4a" : $0.id == want || $0.label.lowercased() == want }) ?? (want.isEmpty ? opts.first : nil)
                else { return "\(f.lastPathComponent) can be converted to: " + opts.map(\.label).joined(separator: ", ") }
                Converter.convertAndShow(f, o)
                return "Converting \(f.lastPathComponent) to \(o.label); it will appear on the shelf."
            },
            ModuleCommand(name: "shelf.clear", help: "Remove all files from the notch shelf (files themselves are not deleted).") { [weak self] _ in
                guard let self else { return "Unavailable." }
                let n = self.files.count
                self.clear()
                return n == 0 ? "The shelf was already empty." : "Cleared \(n) file(s) from the shelf."
            },
        ]
    }

    func start() {
        let paths = UserDefaults.standard.stringArray(forKey: Self.defaultsKey) ?? []
        files = paths.map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        objectWillChange.send()
    }

    /// Called by the app when files are dropped on the notch.
    func add(_ urls: [URL]) {
        var added = 0
        for var u in urls {
            if !u.isFileURL {
                guard let saved = Self.shelfSaveWebloc(u) else { continue }
                u = saved
            }
            guard !files.contains(u) else { continue }
            files.append(u)
            added += 1
        }
        guard added > 0 else { return }
        persist()
        recentlyAdded = added
        objectWillChange.send()
        resetTask?.cancel()
        resetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.recentlyAdded = 0
            self.objectWillChange.send()
        }
    }

    /// Saves a dropped http(s) link as a .webloc in Application Support so it lives on the shelf like a file.
    private static func shelfSaveWebloc(_ web: URL) -> URL? {
        guard let scheme = web.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = web.host else { return nil }
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("Notch/Shelf", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var raw = host + web.path
        if raw.hasSuffix("/") { raw.removeLast() }
        let bad = CharacterSet(charactersIn: "/:\\?*\"<>|").union(.controlCharacters)
        var name = raw.components(separatedBy: bad).filter { !$0.isEmpty }.joined(separator: "-")
        if name.count > 80 { name = String(name.prefix(80)) }
        if name.isEmpty { name = host }
        let dest = dir.appendingPathComponent(name + ".webloc")
        guard let data = try? PropertyListSerialization.data(fromPropertyList: ["URL": web.absoluteString],
                                                             format: .xml, options: 0) else { return nil }
        do { try data.write(to: dest, options: .atomic) } catch { return nil }
        return dest
    }

    func remove(_ url: URL) {
        files.removeAll { $0 == url }
        persist()
        objectWillChange.send()
    }

    func clear() {
        files.removeAll()
        persist()
        objectWillChange.send()
    }

    private func persist() {
        UserDefaults.standard.set(files.map(\.path), forKey: Self.defaultsKey)
    }
}

// MARK: - Views

private struct ShelfPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(NotchStyle.spring, value: configuration.isPressed)
    }
}

private struct ShelfItem: View {
    let url: URL
    let onRemove: () -> Void
    let onAsk: () -> Void
    @State private var hover = false

    var body: some View {
        VStack(spacing: 4) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 34, height: 34)
            Text(url.lastPathComponent)
                .font(.system(size: 10))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 58)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.white.opacity(hover ? 0.1 : 0)))
        .overlay(alignment: .topTrailing) {
            if hover {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.85), Color.black.opacity(0.6))
                }
                .buttonStyle(ShelfPressStyle())
                .transition(.scale.combined(with: .opacity))
            }
        }
        .contentShape(Rectangle())
        .onHover { h in withAnimation(NotchStyle.spring) { hover = h } }
        .onTapGesture { NSWorkspace.shared.open(url) }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .help(url.path)
        .contextMenu {
            Button("Ask about this") { onAsk() }
            Button("Open") { NSWorkspace.shared.open(url) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            let conv = Converter.options(for: url)
            if !conv.isEmpty {
                Menu("Convert to") { ForEach(conv) { o in Button(o.label) { Converter.convertAndShow(url, o) } } }
            }
            Divider()
            Button("Remove") { onRemove() }
        }
    }
}

private struct ShelfCard: View {
    @ObservedObject var module: ShelfModule

    var body: some View {
        NotchStyle.card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    NotchStyle.heading("tray.full", "Shelf")
                    Spacer()
                    if !module.files.isEmpty {
                        Button { ModuleCenter.shared.onAskAboutFiles?(module.files) } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "text.bubble").font(.system(size: 10, weight: .semibold))
                                Text("Ask").font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.white.opacity(0.14)))
                        }
                        .buttonStyle(ShelfPressStyle())
                        .help("Ask about these files")
                        Button { airDrop() } label: {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(NotchStyle.secondary)
                        }
                        .buttonStyle(ShelfPressStyle())
                        .help("AirDrop")
                        Button("Clear") { withAnimation(NotchStyle.spring) { module.clear() } }
                            .buttonStyle(ShelfPressStyle())
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(NotchStyle.mint)
                    }
                }
                if module.files.isEmpty {
                    Text("Drop files on the notch to keep them here")
                        .font(.system(size: 12))
                        .foregroundStyle(NotchStyle.secondary)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(module.files, id: \.self) { url in
                                ShelfItem(url: url, onRemove: {
                                    withAnimation(NotchStyle.spring) { module.remove(url) }
                                }, onAsk: {
                                    ModuleCenter.shared.onAskAboutFiles?([url])
                                })
                                .transition(.scale.combined(with: .opacity))
                            }
                        }
                    }
                }
            }
        }
        .animation(NotchStyle.spring, value: module.files)
    }

    private func airDrop() {
        guard let svc = NSSharingService(named: .sendViaAirDrop) else { return }
        if svc.canPerform(withItems: module.files) { svc.perform(withItems: module.files) }
    }
}
