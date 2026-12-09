//
//  Memory.swift
//  Shared memory: Notch reads what the user's other agents already know
//  (Claude Code's memory files, Hermes Agent's and OpenClaw's), plus its own
//  notes, so all of them work from the same picture of the user.
//  Read locally; only a short summary goes into each request.
//

import Foundation

@MainActor
enum Memory {
    private static let home = FileManager.default.homeDirectoryForCurrentUser.path

    /// Notch's own notes (things the user asked it to remember).
    static var ownFile: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Notch", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("memory.md")
    }

    /// Claude Code memory folder for the home directory project, if it exists.
    static var claudeMemoryDir: String? {
        let slug = home.replacingOccurrences(of: "/", with: "-")
        let dir = "\(home)/.claude/projects/\(slug)/memory"
        return FileManager.default.fileExists(atPath: dir) ? dir : nil
    }

    static var hermesMemoryDir: String? {
        let dir = "\(home)/.hermes/memories"
        return FileManager.default.fileExists(atPath: dir) ? dir : nil
    }

    static var openClawUserFile: String? {
        let f = "\(home)/.openclaw/workspace/USER.md"
        return FileManager.default.fileExists(atPath: f) ? f : nil
    }

    /// Which sources were found (for Settings).
    static var sources: [String] {
        var s: [String] = []
        if claudeMemoryDir != nil { s.append("Claude Code") }
        if hermesMemoryDir != nil { s.append("Hermes") }
        if openClawUserFile != nil { s.append("OpenClaw") }
        if FileManager.default.fileExists(atPath: ownFile.path) { s.append("Notch") }
        return s
    }

    private static func read(_ path: String, limit: Int) -> String {
        guard let t = try? String(contentsOfFile: path, encoding: .utf8) else { return "" }
        return t.count > limit ? String(t.prefix(limit)) + "…" : t
    }

    /// Strip YAML frontmatter from a Claude memory file.
    private static func body(_ text: String) -> String {
        guard text.hasPrefix("---"), let end = text.range(of: "\n---", range: text.index(text.startIndex, offsetBy: 3)..<text.endIndex)
        else { return text }
        return String(text[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A compact summary for the system prompt (about 6 KB max).
    static func context() -> String {
        guard AppSettings.shared.useSharedMemory else { return "" }
        var parts: [String] = []
        // Notch's own notes first (newest kept), so what it learned is never cut by the 6 KB cap
        if let own = try? String(contentsOf: ownFile, encoding: .utf8), !own.isEmpty { parts.append("Notch notes (newest last):\n" + String(own.suffix(3000))) }
        if let dir = claudeMemoryDir,
           let files = try? FileManager.default.contentsOfDirectory(atPath: dir) {
            // Only "user" memories: who the user is and their standing preferences.
            var about: [String] = []
            for f in files.sorted() where f.hasSuffix(".md") && f != "MEMORY.md" {
                let t = read("\(dir)/\(f)", limit: 4000)
                if t.contains("type: user") { about.append(String(body(t).prefix(900))) }
            }
            if !about.isEmpty { parts.append("From Claude Code memory:\n" + about.joined(separator: "\n\n")) }
        }
        if let dir = hermesMemoryDir {
            let user = read("\(dir)/USER.md", limit: 1600)
            if !user.isEmpty { parts.append("From Hermes memory (about the user):\n" + user.replacingOccurrences(of: "§", with: "")) }
        }
        if let f = openClawUserFile {
            let user = read(f, limit: 1200)
            if !user.isEmpty { parts.append("From OpenClaw (about the user):\n" + user) }
        }
        let own = read(ownFile.path, limit: 1500)
        if !own.isEmpty { parts.append("Notch notes:\n" + own) }
        guard !parts.isEmpty else { return "" }
        let joined = parts.joined(separator: "\n\n")
        return "\nWhat you already know about the user (shared with their other assistants; use it quietly, don't recite it):\n"
            + String(joined.prefix(6000))
    }

    /// Save one fact the user asked to remember.
    static func remember(_ fact: String) {
        if AppDelegate.devRun { return }   // test copies never touch the user's real history, lessons or memory
        let line = "- \(fact.trimmingCharacters(in: .whitespacesAndNewlines)) (\(Self.today))\n"
        let url = ownFile
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    private static var today: String {
        let f = DateFormatter(); f.dateFormat = "d MMM yyyy"; return f.string(from: Date())
    }
}
