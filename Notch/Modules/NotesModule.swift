//
//  NotesModule.swift
//  Every sticky note Notch puts on the screen is also kept here, on Home, so
//  it's still there after the note is closed from the screen. Checklist items
//  can be ticked; a note can be shown on screen again or deleted. Saved on
//  this Mac only: ~/Library/Application Support/Notch/notes.json
//

import AppKit
import SwiftUI

struct SavedNote: Identifiable, Codable, Equatable {
    struct Item: Codable, Equatable { var text: String; var done = false }
    var id = UUID()
    var title: String
    var body: String
    var items: [Item]
    var created = Date()
}

@MainActor
final class NotesModule: NotchModule {
    let id = "notes"
    let title = "Notes"
    let symbol = "note.text"

    @Published private(set) var notes: [SavedNote] = []
    /// Set by the app: put a note back on the screen as a pinned sticky.
    var onShow: ((SavedNote) -> Void)?

    private let file: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Notch", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("notes.json")
    }()

    var livePriority: Int { 0 }
    var compactLeading: AnyView? { nil }
    var compactTrailing: AnyView? { nil }
    var card: AnyView? { AnyView(NotesCard(module: self)) }
    var quiet: Bool { notes.isEmpty }

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "notes.add", help: "Save a note on Home. args: 'Title: item one; item two; item three' (or just text).") { [weak self] a in
                guard let self else { return "" }
                let parts = a.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                let title = parts.count == 2 ? parts[0] : "Note"
                let rest = parts.count == 2 ? parts[1] : a
                let items = rest.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                self.save(title: title, body: items.count > 1 ? "" : rest, items: items.count > 1 ? items : [])
                return "Saved \"\(title)\" to your notes."
            },
            ModuleCommand(name: "notes.list", help: "List the saved notes.") { [weak self] _ in
                guard let self, !self.notes.isEmpty else { return "No notes yet." }
                return self.notes.map { n in n.title + (n.items.isEmpty ? "" : " (\(n.items.filter(\.done).count)/\(n.items.count) done)") }.joined(separator: ", ")
            },
            ModuleCommand(name: "notes.clear", help: "Delete all saved notes.") { [weak self] _ in
                self?.notes = []; self?.persist(); return "All notes deleted."
            },
        ]
    }

    func start() {
        if let d = try? Data(contentsOf: file), let n = try? JSONDecoder().decode([SavedNote].self, from: d) { notes = n }
    }

    /// Keep a sticky (same title + content isn't saved twice).
    func save(title: String, body: String, items: [String]) {
        let t = title.isEmpty ? "Note" : title
        if let i = notes.firstIndex(where: { $0.title == t && $0.body == body && $0.items.map(\.text) == items }) {
            let n = notes.remove(at: i); notes.insert(n, at: 0)
        } else {
            notes.insert(SavedNote(title: t, body: body, items: items.map { .init(text: $0) }), at: 0)
            if notes.count > 30 { notes.removeLast(notes.count - 30) }
        }
        persist(); objectWillChange.send()
    }

    func toggle(_ note: UUID, _ item: Int) {
        guard let i = notes.firstIndex(where: { $0.id == note }), notes[i].items.indices.contains(item) else { return }
        notes[i].items[item].done.toggle()
        persist()
    }

    func delete(_ note: UUID) { notes.removeAll { $0.id == note }; persist() }

    private func persist() {
        if let d = try? JSONEncoder().encode(notes) { try? d.write(to: file, options: .atomic) }
    }
}

private struct NotesCard: View {
    @ObservedObject var module: NotesModule
    @State private var open: UUID?

    var body: some View {
        NotchStyle.card {
            VStack(alignment: .leading, spacing: 10) {
                NotchStyle.heading("note.text", "Notes")
                if module.notes.isEmpty {
                    Text("Sticky notes Notch makes are kept here.")
                        .font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
                } else {
                    ForEach(module.notes.prefix(4)) { n in note(n) }
                    if module.notes.count > 4 {
                        Text("+\(module.notes.count - 4) more").font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.5))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func note(_ n: SavedNote) -> some View {
        let isOpen = open == n.id
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                // a tiny sticky swatch, so it reads as "the note from the screen"
                RoundedRectangle(cornerRadius: 3).fill(Color(nsColor: .systemYellow)).frame(width: 12, height: 12)
                Text(n.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                if !n.items.isEmpty {
                    Text("\(n.items.filter(\.done).count)/\(n.items.count)").font(NotchStyle.number(11.5, .medium)).foregroundStyle(.white.opacity(0.5))
                }
                Spacer(minLength: 4)
                Button { module.onShow?(n) } label: {
                    Image(systemName: "rectangle.on.rectangle").font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.plain).foregroundStyle(.white.opacity(0.7)).help("Show on screen")
                Button { module.delete(n.id) } label: {
                    Image(systemName: "trash").font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.plain).foregroundStyle(.white.opacity(0.5)).help("Delete note")
            }
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(NotchStyle.spring) { open = isOpen ? nil : n.id } }
            if isOpen {
                if n.items.isEmpty {
                    Text(n.body).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(Array(n.items.enumerated()), id: \.offset) { i, item in
                        Button { module.toggle(n.id, i) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: item.done ? "checkmark.square.fill" : "square")
                                    .font(.system(size: 12)).foregroundStyle(item.done ? NotchStyle.mint : .white.opacity(0.6))
                                Text(item.text).font(.system(size: 12.5)).strikethrough(item.done)
                                    .foregroundStyle(.white.opacity(item.done ? 0.5 : 0.85))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }
}
