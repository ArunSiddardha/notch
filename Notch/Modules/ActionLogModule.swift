//
//  ActionLogModule.swift
//  "Notch did 4 things today": every time Notch clicks, types, presses keys or opens something on the user's Mac,
//  one line is kept here: when, in which app, what. Typing can be undone from the card for 5 minutes (⌘Z in that
//  app, once per typed piece); after that the user may have typed over it, so the card says so instead of guessing.
//  Kept for 7 days in ~/Library/Application Support/Notch/actions.json. Silent: no voice, no chat lines.
//  Our own design.
//

import AppKit
import SwiftUI

struct ActionEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    var app: String
    var bundleID: String?
    var steps: [String]
    var typed: Int                 // typing steps that ⌘Z can take back
    var undone = false
}

@MainActor
final class ActionLogModule: NotchModule {
    static weak var shared: ActionLogModule?
    let id = "actions"
    let title = "Notch did"
    let symbol = "list.bullet.rectangle"
    @Published private(set) var entries: [ActionEntry] = []
    static let undoWindow: TimeInterval = 300

    init() { load(); Self.shared = self }

    var livePriority: Int { 0 }
    var compactLeading: AnyView? { nil }
    var compactTrailing: AnyView? { nil }
    var today: [ActionEntry] { entries.filter { Calendar.current.isDateInToday($0.date) } }
    var quiet: Bool { today.isEmpty }
    var card: AnyView? { AnyView(ActionLogCard(module: self)) }
    func start() {}

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "actions.today", help: "What Notch itself did on the user's Mac today (clicks, typing, keys, opened apps), newest first.") { [weak self] _ in
                guard let self, !self.today.isEmpty else { return "Notch hasn't done anything on the Mac today." }
                let f = DateFormatter(); f.dateFormat = "HH:mm"
                return self.today.prefix(20).map { "\(f.string(from: $0.date)) in \($0.app): \($0.steps.joined(separator: ", "))\($0.undone ? " (undone)" : "")" }.joined(separator: "\n")
            },
            ModuleCommand(name: "actions.undo", help: "Undo the typing Notch did most recently (only within 5 minutes).") { [weak self] _ in
                guard let self, let e = self.entries.first(where: { self.canUndo($0) }) else { return "Nothing Notch typed in the last 5 minutes to undo." }
                await self.undo(e); return "Undid the typing in \(e.app)."
            },
        ]
    }

    /// Called by the agent after a batch of steps ran on the Mac.
    func add(steps: [String], app: NSRunningApplication?, typed: Int) {
        guard !AppDelegate.devRun, !steps.isEmpty else { return }
        entries.insert(ActionEntry(app: app?.localizedName ?? "your Mac", bundleID: app?.bundleIdentifier, steps: steps, typed: typed), at: 0)
        let week = Date().addingTimeInterval(-7 * 86400)
        entries = Array(entries.filter { $0.date > week }.prefix(300))
        save()
    }

    func canUndo(_ e: ActionEntry) -> Bool {
        e.typed > 0 && !e.undone && Date().timeIntervalSince(e.date) < Self.undoWindow
            && e.bundleID.map { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty } == true
    }

    func undo(_ e: ActionEntry) async {
        guard canUndo(e), let id = e.bundleID, let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else { return }
        app.activate()
        try? await Task.sleep(nanoseconds: 300_000_000)
        for _ in 0..<e.typed { _ = MacStep.press("cmd+z"); try? await Task.sleep(nanoseconds: 150_000_000) }
        if let i = entries.firstIndex(where: { $0.id == e.id }) { entries[i].undone = true; save() }
    }

    func clear() { entries.removeAll(); save() }

    // MARK: storage

    private static var file: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Notch", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("actions.json")
    }
    private func load() {
        if let d = try? Data(contentsOf: Self.file), let v = try? JSONDecoder().decode([ActionEntry].self, from: d) { entries = v }
    }
    private func save() { try? JSONEncoder().encode(entries).write(to: Self.file, options: .atomic) }
}

/// Home card: today's actions, newest first, with Undo while it is still safe.
private struct ActionLogCard: View {
    @ObservedObject var module: ActionLogModule
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let list = module.today
            NotchStyle.card {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        NotchStyle.heading("list.bullet.rectangle", "Notch did today")
                        Spacer()
                        Text("\(list.count)").font(NotchStyle.number(12)).foregroundStyle(NotchStyle.secondary)
                    }
                    ForEach(list.prefix(4)) { e in
                        HStack(alignment: .top, spacing: 9) {
                            Text(Self.time(e.date)).font(NotchStyle.number(11, .regular)).foregroundStyle(NotchStyle.secondary).frame(width: 36, alignment: .leading)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(e.steps.joined(separator: ", ")).font(.system(size: 12.5)).foregroundStyle(.white.opacity(e.undone ? 0.45 : 0.88))
                                    .strikethrough(e.undone).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                Text(e.undone ? "in \(e.app) · undone" : "in \(e.app)").font(.system(size: 11)).foregroundStyle(NotchStyle.secondary)
                            }
                            Spacer(minLength: 4)
                            if module.canUndo(e) {
                                Button { Task { await module.undo(e) } } label: {
                                    Text("Undo").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white)
                                        .padding(.horizontal, 9).frame(height: 22).background(Capsule().fill(NotchStyle.accent))
                                }.buttonStyle(.plain).help("Takes back what Notch typed (⌘Z in \(e.app))")
                            }
                        }
                    }
                    if list.count > 4 {
                        Text("\(list.count - 4) earlier · ask \"what did you do today?\"").font(.system(size: 11.5)).foregroundStyle(NotchStyle.secondary)
                    }
                }
            }
        }
    }
    static func time(_ d: Date) -> String { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d) }
}
