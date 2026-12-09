//
//  LessonsModule.swift
//  Lessons: every explanation that had a visual (diagram, graphic, 3D model, explainer) is kept so it can be played
//  again, with the same drawing and the same spoken lines. The last 20 are kept automatically; pinned ones stay.
//  Privacy: only Notch's own drawing, the voice lines, the question and the written answer are stored, never a
//  screenshot and never marks drawn on the user's screen. Stored in ~/Library/Application Support/Notch/lessons/.
//  Our own design.
//

import AppKit
import SwiftUI

struct Lesson: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    var title: String
    var question: String
    var reply: String
    var answer: String
    var elementsJSON: Data           // the visual elements, as the model gave them
    var shotWidth: Double
    var shotHeight: Double
    var pinned = false
    var kind: String                  // "3D", "diagram", "graphic", "explainer"
}

@MainActor
final class LessonsModule: NotchModule {
    static weak var shared: LessonsModule?
    let id = "lessons"
    let title = "Lessons"
    let symbol = "play.rectangle.on.rectangle"
    @Published private(set) var lessons: [Lesson] = []
    private let replay: (Lesson, [[String: Any]]) -> Void

    /// `replay` draws the elements again on screen (the app passes the overlay's show with a mapping).
    init(replay: @escaping (Lesson, [[String: Any]]) -> Void) {
        self.replay = replay
        load()
        Self.shared = self
    }

    var livePriority: Int { 0 }
    var compactLeading: AnyView? { nil }
    var compactTrailing: AnyView? { nil }
    var card: AnyView? { lessons.isEmpty ? nil : AnyView(LessonsCard(module: self)) }
    func start() {}

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "lesson.list", help: "List the user's saved lessons (explanations they can replay).") { [weak self] _ in
                guard let self, !self.lessons.isEmpty else { return "No lessons yet." }
                return self.lessons.prefix(12).enumerated().map { "\($0.offset + 1). \($0.element.title) (\($0.element.kind), \(Self.when($0.element.date)))\($0.element.pinned ? " ★" : "")" }.joined(separator: "\n")
            },
            ModuleCommand(name: "lesson.replay", help: "Play a saved lesson again (the same drawing and voice). args: its number from lesson.list, or words from its title.") { [weak self] a in
                guard let self, let l = self.find(a) else { return "No lesson like that." }
                self.play(l); return "Replaying \(l.title)."
            },
            ModuleCommand(name: "lesson.pin", help: "Keep a lesson for good (or unpin). args: number or words from its title.") { [weak self] a in
                guard let self, let l = self.find(a) else { return "No lesson like that." }
                self.togglePin(l); return l.pinned ? "Unpinned \(l.title)." : "Pinned \(l.title)."
            },
        ]
    }

    // MARK: record (called by the app when an answer with a visual is finished)

    private static let visualKinds: Set<String> = ["diagram", "graphic", "explainer"]

    /// Keep an explanation as a lesson. `elements` are the answer's elements plus its visual slot; only Notch's own
    /// drawings are kept (marks on the user's screen make no sense without that screen, and it is never stored).
    func record(question: String, reply: String, answer: String, elements: [[String: Any]], shot: CGSize) {
        if AppDelegate.devRun { return }   // test copies never touch the user's real history, lessons or memory
        let keep = elements.filter { e in
            guard let t = e["type"] as? String, Self.visualKinds.contains(t) else { return false }
            if t == "graphic", (e["html"] as? String ?? "").contains("data-notch-pending") { return false }
            return (e["bare"] as? Bool) != true          // bare graphics are drawn on top of the user's screen
        }
        guard !keep.isEmpty, let data = try? JSONSerialization.data(withJSONObject: keep) else { return }
        let first = keep[0]
        let html = first["html"] as? String ?? ""
        let kind = html.contains("Kit3D") ? "3D" : (first["type"] as? String ?? "graphic")
        let t = (first["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? question
        let l = Lesson(title: String(t.prefix(70)), question: String(question.prefix(400)), reply: reply, answer: answer,
                       elementsJSON: data, shotWidth: Double(shot.width), shotHeight: Double(shot.height), kind: kind)
        // the same question asked again replaces its older lesson
        lessons.removeAll { !$0.pinned && $0.question.caseInsensitiveCompare(l.question) == .orderedSame }
        lessons.insert(l, at: 0)
        // keep the last 20 unpinned, all pinned
        var unpinned = 0
        lessons = lessons.filter { $0.pinned || { unpinned += 1; return unpinned <= 20 }() }
        save()
    }

    // MARK: play

    func play(_ l: Lesson) {
        guard var els = (try? JSONSerialization.jsonObject(with: l.elementsJSON)) as? [[String: Any]] else { return }
        // centre the main visual on today's screen (it was placed beside whatever was on screen back then)
        let W = l.shotWidth, H = l.shotHeight
        for i in els.indices {
            let w = (els[i]["width"] as? Double) ?? W * 0.45, h = (els[i]["height"] as? Double) ?? H * 0.45
            els[i]["x"] = max(0, (W - w) / 2) + Double(i) * 24
            els[i]["y"] = max(0, (H - h) / 2.4) + Double(i) * 24
        }
        replay(l, els)
    }

    func togglePin(_ l: Lesson) {
        guard let i = lessons.firstIndex(where: { $0.id == l.id }) else { return }
        lessons[i].pinned.toggle(); save()
    }
    func remove(_ l: Lesson) { lessons.removeAll { $0.id == l.id }; save() }

    private func find(_ a: String) -> Lesson? {
        let t = a.trimmingCharacters(in: .whitespaces)
        if let n = Int(t), lessons.indices.contains(n - 1) { return lessons[n - 1] }
        return lessons.first { $0.title.localizedCaseInsensitiveContains(t) || $0.question.localizedCaseInsensitiveContains(t) }
    }

    static func when(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(d) ? "'today' HH:mm" : Calendar.current.isDateInYesterday(d) ? "'yesterday' HH:mm" : "d MMM"
        return f.string(from: d)
    }

    // MARK: storage: one small JSON file

    private static var file: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Notch/lessons", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("lessons.json")
    }
    private func load() {
        if let d = try? Data(contentsOf: Self.file), let v = try? JSONDecoder().decode([Lesson].self, from: d) { lessons = v }
    }
    private func save() { if AppDelegate.devRun { return }; try? JSONEncoder().encode(lessons).write(to: Self.file, options: .atomic) }
}

/// Home card: recent lessons, pinned first. Tap to replay; ★ to keep; × to delete.
private struct LessonsCard: View {
    @ObservedObject var module: LessonsModule
    var body: some View {
        let list = module.lessons.filter(\.pinned) + module.lessons.filter { !$0.pinned }
        NotchStyle.card {
            VStack(alignment: .leading, spacing: 9) {
                NotchStyle.heading("play.rectangle.on.rectangle", "Lessons")
                ForEach(list.prefix(4)) { l in
                    HStack(spacing: 10) {
                        Button { module.play(l) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "play.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                    .frame(width: 22, height: 22).background(Circle().fill(NotchStyle.mint))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(l.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                                    Text("\(l.kind) · \(LessonsModule.when(l.date))").font(.system(size: 11.5)).foregroundStyle(NotchStyle.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Button { module.togglePin(l) } label: {
                            Image(systemName: l.pinned ? "star.fill" : "star").font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(l.pinned ? NotchStyle.mint : NotchStyle.secondary)
                        }.buttonStyle(.plain).help(l.pinned ? "Unpin" : "Keep this lesson").accessibilityLabel(l.pinned ? "Unpin" : "Keep this lesson")
                        Button { module.remove(l) } label: {
                            Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(NotchStyle.secondary)
                        }.buttonStyle(.plain).help("Delete lesson").accessibilityLabel("Delete lesson")
                    }
                }
                if list.count > 4 {
                    Text("\(list.count - 4) more · say \"replay the lesson about …\"").font(.system(size: 11.5)).foregroundStyle(NotchStyle.secondary)
                }
            }
        }
    }
}
