//
//  Uninstall.swift
//  "Remove Notch completely" in Settings. After one clear question it: stops agents, removes the login item,
//  moves everything Notch saved (chats, memory notes, lessons, routines, logs) and the app itself to the Trash
//  (so it can still be put back), deletes its saved API key and its settings, then quits. Skills Notch learned
//  (~/.claude/skills/notch-*) go to the Trash too, because other tools would keep using them otherwise.
//  Nothing is left running: Notch is one process. Our own design.
//

import AppKit
import ServiceManagement
import Security
import SwiftUI

@MainActor
enum NotchUninstaller {
    static func run() async {
        let a = await AskCard.shared.ask(title: "Remove Notch completely?",
                                         detail: "Chats, memory notes, lessons, routines, learned skills and the app go to the Trash. Your saved API key and settings are deleted. Notch then quits.",
                                         alwaysLabel: "Remove")
        guard a != .no else { return }
        ModuleCenter.shared.modules.compactMap { $0 as? AgentsModule }.first?.stopAll()
        try? await SMAppService.mainApp.unregister()
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Notch", isDirectory: true)
        var trash: [URL] = [support]
        let skills = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/skills", isDirectory: true)
        for n in (try? fm.contentsOfDirectory(atPath: skills.path)) ?? [] where n.hasPrefix("notch-") {
            trash.append(skills.appendingPathComponent(n))
        }
        for u in trash where fm.fileExists(atPath: u.path) { try? fm.trashItem(at: u, resultingItemURL: nil) }
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.feynixai.notch"] as CFDictionary)
        if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
        let app = Bundle.main.bundleURL
        if app.path.hasPrefix("/Applications") || app.path.contains("/Applications/") { try? fm.trashItem(at: app, resultingItemURL: nil) }
        NSApp.terminate(nil)
    }
}
