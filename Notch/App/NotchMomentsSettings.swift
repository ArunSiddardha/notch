//
//  NotchMomentsSettings.swift
//  Settings for everything that grows out of the notch, in one place:
//    • notifications in the notch (on/off)
//    • for each chat and mail app installed: show the message text, or only "New message" (default: hidden)
//      Password managers are never shown and have no switch.
//    • moments: charging and headphones, meetings, "while you were away"
//  Plain words, Apple's own switches. Our own design.
//

import AppKit
import SwiftUI

struct NotchMomentsSettings: View {
    @AppStorage("notchNotifications") private var notifications = true
    @AppStorage("liveMoments") private var live = true
    @AppStorage("meetingMoments") private var meetings = true
    @AppStorage("awaySummary") private var away = true
    @State private var reveal: Set<String> = IslandEvents.revealApps

    /// Private apps that can show text (chat and mail), installed on this Mac, one row per app name.
    private var apps: [(name: String, ids: [String], url: URL)] {
        let passwordish = ["1Password", "Bitwarden", "Keychain Access", "Passwords", "LastPass", "Dashlane"]
        var byName: [String: (ids: [String], url: URL)] = [:]
        for (id, name) in Privacy.privateApps where !passwordish.contains(name) {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { continue }
            byName[name, default: ([], url)].ids.append(id)
        }
        return byName.map { ($0.key, $0.value.ids, $0.value.url) }.sorted { $0.name < $1.name }
    }

    var body: some View {
        Toggle("Show notifications in the notch", isOn: $notifications)
        if notifications {
            ForEach(apps, id: \.name) { a in
                Toggle(isOn: Binding(get: { a.ids.contains { reveal.contains($0) } }, set: { on in
                    if on { reveal.formUnion(a.ids) } else { reveal.subtract(a.ids) }
                    IslandEvents.revealApps = reveal
                })) {
                    HStack(spacing: 8) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: a.url.path)).resizable().frame(width: 18, height: 18)
                        Text("\(a.name): show message text")
                    }
                }
            }
            Text("Off means the notch says only \u{201C}New message\u{201D} for that app. Password managers are never shown.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        Toggle("Charging, battery and headphones", isOn: $live)
        Toggle("Meetings: Join 2 minutes before", isOn: $meetings)
        Toggle("\u{201C}While you were away\u{201D} when you come back", isOn: $away)
    }
}
