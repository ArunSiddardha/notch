//
//  RecapModule.swift
//  "What did I do today?" / "recap my day": one local summary built from what Notch already knows on this Mac:
//  meetings, time in apps, focus rounds, what the user asked Notch, what Notch did for them, and agent jobs.
//  Nothing extra is collected and nothing is sent anywhere except this text with the question. No card.
//  Our own design.
//

import SwiftUI

@MainActor
final class RecapModule: NotchModule {
    let id = "recap"
    let title = "Recap"
    let symbol = "text.badge.checkmark"
    var livePriority: Int { 0 }
    var compactLeading: AnyView? { nil }
    var compactTrailing: AnyView? { nil }
    var card: AnyView? { nil }
    var quiet: Bool { true }
    func start() {}

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "day.recap", help: "Everything Notch knows about the user's day so far (meetings, time per app, focus, what they asked, what Notch and its agents did). Use for 'what did I do today', 'recap my day', 'where did my time go', end-of-day notes or a standup. Summarise it; don't paste it.") { _ in
                await Self.recap()
            },
        ]
    }

    static func recap() async -> String {
        var parts: [String] = []
        func add(_ title: String, _ cmd: String) async {
            let out = await ModuleCenter.shared.run(cmd, args: "").trimmingCharacters(in: .whitespacesAndNewlines)
            let l = out.lowercased()
            let empty = out.isEmpty || l.hasPrefix("no ") || ["unknown command", "nothing", "hasn't", "access is off", "0 minutes in 0"].contains { l.contains($0) }
            if !empty { parts.append("\(title):\n\(out)") }
        }
        await add("Calendar today", "calendar.today")
        await add("Time in apps today", "track.today")
        await add("Focus", "focus.today")
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        let asked = ChatStore.shared.chats.filter { Calendar.current.isDateInToday($0.updated) }
        if !asked.isEmpty {
            // the same question asked again is one line with a count
            var seen: [String: (first: Date, n: Int)] = [:]
            for c in asked { let k = c.title.lowercased(); seen[k] = (min(seen[k]?.first ?? c.started, c.started), (seen[k]?.n ?? 0) + 1) }
            let lines = seen.sorted { $0.value.first < $1.value.first }.prefix(15).map { k, v in
                "\(f.string(from: v.first)) \(asked.first { $0.title.lowercased() == k }?.title ?? k)\(v.n > 1 ? " (×\(v.n))" : "")"
            }
            parts.append("Asked Notch today:\n" + lines.joined(separator: "\n"))
        }
        await add("Notch did on the Mac", "actions.today")
        await add("Background agents", "agent.list")
        return parts.isEmpty ? "Nothing recorded today yet." : parts.joined(separator: "\n\n")
    }
}
