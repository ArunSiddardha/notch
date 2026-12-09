//
//  ClipboardModule.swift
//  Clipboard history. Checks the pasteboard change count once a second (cheap).
//  Private by default: skips private apps, concealed/transient items, one-time
//  codes and card numbers. Images stay in memory only.
//

import AppKit
import SwiftUI

private struct ClipboardEntry: Identifiable {
    enum Kind { case text, url, image }
    let id: UUID
    var kind: Kind
    var text: String
    var image: NSImage?
    var pinned: Bool
}

private struct ClipboardSaved: Codable {
    var id: String
    var text: String
    var isURL: Bool
    var pinned: Bool
}

@MainActor
final class ClipboardModule: NotchModule {
    let id = "clipboard"
    let title = "Clipboard"
    let symbol = "doc.on.clipboard"
    var livePriority: Int { 0 }
    var compactLeading: AnyView? { nil }
    var compactTrailing: AnyView? { nil }

    private static let maxItems = 20
    private static let key = "clipboardHistory"
    private static let skipTypes: [String] = [
        "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "com.agilebits.onepassword",
    ]

    private var entries: [ClipboardEntry] = [] { didSet { objectWillChange.send() } }   // newest first
    private var flashID: UUID? { didSet { objectWillChange.send() } }
    private var lastCount = NSPasteboard.general.changeCount
    private var timer: Timer?

    var card: AnyView? { AnyView(ClipboardCard(module: self)) }

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "clipboard.list",
                          help: "List the last 5 text items copied to the clipboard, numbered. args: none") { [weak self] _ in
                self?.listCommand() ?? "Clipboard unavailable."
            },
            ModuleCommand(name: "clipboard.copy",
                          help: "Copy an item from clipboard history back to the clipboard. args: its number from clipboard.list (1-based)") { [weak self] a in
                self?.copyCommand(a) ?? "Clipboard unavailable."
            },
            ModuleCommand(name: "clipboard.clear",
                          help: "Clear the clipboard history (pinned items included). args: none") { [weak self] _ in
                self?.clear(all: true)
                return "Clipboard history cleared."
            },
        ]
    }

    func start() {
        load()
        lastCount = NSPasteboard.general.changeCount
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: Card API

    fileprivate var shown: [ClipboardEntry] {
        Array((entries.filter(\.pinned) + entries.filter { !$0.pinned }).prefix(5))
    }
    fileprivate var flashed: UUID? { flashID }

    fileprivate func copyBack(_ e: ClipboardEntry) {
        let pb = NSPasteboard.general
        pb.clearContents()
        switch e.kind {
        case .text, .url: pb.setString(e.text, forType: .string)
        case .image: if let i = e.image { pb.writeObjects([i]) }
        }
        lastCount = pb.changeCount
        withAnimation(NotchStyle.spring) { flashID = e.id }
        let id = e.id
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if self?.flashID == id { withAnimation(NotchStyle.spring) { self?.flashID = nil } }
        }
    }

    fileprivate func togglePin(_ id: UUID) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(NotchStyle.spring) { entries[i].pinned.toggle() }
        save()
    }

    fileprivate func remove(_ id: UUID) {
        withAnimation(NotchStyle.spring) { entries.removeAll { $0.id == id } }
        save()
    }

    fileprivate func clear(all: Bool) {
        withAnimation(NotchStyle.spring) {
            entries = all ? [] : entries.filter(\.pinned)
        }
        save()
    }

    // MARK: Watching

    private func poll() {
        let pb = NSPasteboard.general
        let c = pb.changeCount
        guard c != lastCount else { return }
        lastCount = c
        if Privacy.isPrivate(NSWorkspace.shared.frontmostApplication) { return }
        let types = Set((pb.types ?? []).map(\.rawValue))
        if Self.skipTypes.contains(where: types.contains) { return }

        if let raw = pb.string(forType: .string) {
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !s.isEmpty, !Self.looksSensitive(s) else { return }
            let clipped = String(s.prefix(4000))
            let kind: ClipboardEntry.Kind = Self.isURL(clipped) ? .url : .text
            var pinned = false
            if let i = entries.firstIndex(where: { $0.kind != .image && $0.text == clipped }) {
                pinned = entries[i].pinned
                entries.remove(at: i)
            }
            insert(ClipboardEntry(id: UUID(), kind: kind, text: clipped, image: nil, pinned: pinned))
        } else if let img = NSImage(pasteboard: pb), img.size.width > 0, img.size.height > 0 {
            insert(ClipboardEntry(id: UUID(), kind: .image, text: "", image: Self.thumbnail(img), pinned: false))
        }
    }

    private func insert(_ e: ClipboardEntry) {
        withAnimation(NotchStyle.spring) {
            entries.insert(e, at: 0)
            while entries.count > Self.maxItems, let i = entries.lastIndex(where: { !$0.pinned }) {
                entries.remove(at: i)
            }
        }
        save()
    }

    // MARK: Privacy filters

    private static func looksSensitive(_ s: String) -> Bool {
        if s.range(of: #"^\d{4,8}$"#, options: .regularExpression) != nil { return true }   // one-time codes
        if s.range(of: #"^[\d -]+$"#, options: .regularExpression) != nil {
            let digits = s.filter(\.isNumber).count
            if (13...19).contains(digits) { return true }                                      // card numbers
        }
        return false
    }

    private static func isURL(_ s: String) -> Bool {
        guard !s.contains(where: \.isWhitespace), let u = URL(string: s), let sc = u.scheme?.lowercased() else { return false }
        return (sc == "http" || sc == "https") && u.host != nil
    }

    private static func thumbnail(_ img: NSImage) -> NSImage {
        let maxSide: CGFloat = 200
        let s = img.size
        let k = min(1, maxSide / max(s.width, s.height))
        let size = NSSize(width: max(1, (s.width * k).rounded()), height: max(1, (s.height * k).rounded()))
        let out = NSImage(size: size)
        out.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        img.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1)
        out.unlockFocus()
        return out
    }

    // MARK: Persistence (text only)

    private func save() {
        let rows = entries.filter { $0.kind != .image }.map {
            ClipboardSaved(id: $0.id.uuidString, text: $0.text, isURL: $0.kind == .url, pinned: $0.pinned)
        }
        if let d = try? JSONEncoder().encode(rows) { UserDefaults.standard.set(d, forKey: Self.key) }
    }

    private func load() {
        guard entries.isEmpty,
              let d = UserDefaults.standard.data(forKey: Self.key),
              let rows = try? JSONDecoder().decode([ClipboardSaved].self, from: d) else { return }
        entries = rows.prefix(Self.maxItems).map {
            ClipboardEntry(id: UUID(uuidString: $0.id) ?? UUID(), kind: $0.isURL ? .url : .text,
                           text: $0.text, image: nil, pinned: $0.pinned)
        }
    }

    // MARK: Commands

    private var recentText: [ClipboardEntry] { Array(entries.filter { $0.kind != .image }.prefix(5)) }

    private func listCommand() -> String {
        let items = recentText
        if items.isEmpty { return "Clipboard history is empty." }
        return items.enumerated().map { "\($0.offset + 1). \(String($0.element.text.prefix(120)).replacingOccurrences(of: "\n", with: " "))" }
            .joined(separator: "\n")
    }

    private func copyCommand(_ args: String) -> String {
        let items = recentText
        guard let n = Int(args.trimmingCharacters(in: .whitespaces)), n >= 1, n <= items.count else {
            return items.isEmpty ? "Clipboard history is empty." : "Give a number from 1 to \(items.count)."
        }
        copyBack(items[n - 1])
        return "Copied item \(n) back to the clipboard."
    }
}

// MARK: - Views

private struct ClipboardIconButton: View {
    var symbol: String
    var label: String
    var on = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(on ? NotchStyle.mint : NotchStyle.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private struct ClipboardItemView: View {
    let entry: ClipboardEntry
    let copied: Bool
    let module: ClipboardModule

    var body: some View {
        HStack(spacing: 2) {
            Button { module.copyBack(entry) } label: {
                HStack(spacing: 8) {
                    leading
                    if copied {
                        Text("Copied")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(NotchStyle.mint)
                    } else {
                        content
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(copied ? "Copied" : "Copy again")
            ClipboardIconButton(symbol: entry.pinned ? "pin.fill" : "pin",
                                label: entry.pinned ? "Unpin" : "Pin", on: entry.pinned) { module.togglePin(entry.id) }
            ClipboardIconButton(symbol: "xmark", label: "Remove") { module.remove(entry.id) }
        }
        .transition(.opacity.combined(with: .scale(scale: 0.97)))
    }

    @ViewBuilder private var leading: some View {
        if copied {
            Image(systemName: "checkmark")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(NotchStyle.mint)
                .frame(width: 24, height: 24)
        } else if entry.kind == .image, let img = entry.image {
            Image(nsImage: img).resizable().scaledToFill()
                .frame(width: 24, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        } else {
            Image(systemName: entry.kind == .url ? "link" : "text.alignleft")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(NotchStyle.secondary)
                .frame(width: 24, height: 24)
        }
    }

    @ViewBuilder private var content: some View {
        if entry.kind == .image {
            Text("Image").font(.system(size: 12.5)).foregroundStyle(.white)
        } else {
            Text(entry.text.replacingOccurrences(of: "\n", with: " "))
                .font(.system(size: 12.5))
                .foregroundStyle(.white)
                .lineLimit(1).truncationMode(.tail)
        }
    }
}

private struct ClipboardCard: View {
    @ObservedObject var module: ClipboardModule
    /// What you copy can be private: it stays hidden until you ask to see it (safe when sharing your screen).
    @State private var reveal = false
    var body: some View {
        NotchStyle.card {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    NotchStyle.heading("doc.on.clipboard", "Clipboard")
                    Spacer()
                    Button { module.clear(all: false) } label: {
                        Text("Clear")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(NotchStyle.secondary)
                            .padding(.horizontal, 6)
                            .frame(minHeight: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear clipboard history")
                }
                let items = module.shown
                if !reveal && !items.isEmpty {
                    Button { withAnimation(NotchStyle.spring) { reveal = true } } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "eye.slash").font(.system(size: 11, weight: .semibold)).foregroundStyle(NotchStyle.secondary)
                            Text("\(items.count) copied item\(items.count == 1 ? "" : "s") · hidden").font(.system(size: 12.5)).foregroundStyle(NotchStyle.secondary)
                            Spacer()
                            Text("Show").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(NotchStyle.mint)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else if items.isEmpty {
                    Text("Nothing copied yet")
                        .font(.system(size: 13))
                        .foregroundStyle(NotchStyle.secondary)
                } else {
                    ForEach(items) { e in
                        ClipboardItemView(entry: e, copied: module.flashed == e.id, module: module)
                    }
                }
            }
            .animation(NotchStyle.spring, value: module.shown.map(\.id))
        }
    }
}
