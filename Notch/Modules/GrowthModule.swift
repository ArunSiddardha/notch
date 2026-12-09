//
//  GrowthModule.swift
//  Notch grows with the user. After a conversation has gone quiet, one small background pass (Haiku, about
//  $0.0003 and 2 s) reads it and keeps what will still matter next month:
//    • facts and preferences about the user  → saved to Notch's memory (used in every later answer)
//    • how they like answers                 → saved the same way, marked as style
//    • a procedure they'll likely repeat     → offered as a skill (saved only if they say Keep; agents then use it)
//    • something they keep asking for        → offered as a routine (only if they say Keep)
//    • a saved skill that got refined        → the lesson is added to that skill
//  Everything learned is shown on the Home card with × to forget it; nothing is hidden. Past chats can be
//  searched ("what did we decide about the Kerala trip?"). Off switch: "stop learning". Our own design.
//

import AppKit
import Combine
import SwiftUI

struct Learned: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var kind: String            // "fact" | "style"
    var date = Date()
    var from: String            // the chat it came from (title)
}

struct GrowthOffer: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: String            // "skill" | "routine"
    var name: String
    var detail: String          // skill: what it's for · routine: the brief
    var steps: [String] = []    // skill steps
    var when: String = ""       // routine schedule
    var date = Date()
}

@MainActor
final class GrowthModule: NotchModule {
    let id = "growth"
    let title = "Grows with you"
    let symbol = "leaf"
    @Published private(set) var learned: [Learned] = []
    @Published private(set) var offers: [GrowthOffer] = []
    @Published private(set) var skills: [String] = []           // names of skills Notch saved
    @Published private(set) var justLearned: String?            // shown briefly beside the notch
    private var distilled: [UUID: Date] = [:]                    // chat → its `updated` when last read
    private var dismissed: Set<String> = []                      // offers the user said no to (never re-offered)
    private var timer: Timer?
    private var busy = false
    /// Kept across restarts (an update or a relaunch must not reset the daily ceiling).
    private var runsToday: (day: String, count: Int) {
        get { (UserDefaults.standard.string(forKey: "growthRunsDay") ?? "", UserDefaults.standard.integer(forKey: "growthRunsCount")) }
        set { UserDefaults.standard.set(newValue.day, forKey: "growthRunsDay"); UserDefaults.standard.set(newValue.count, forKey: "growthRunsCount") }
    }

    var learning: Bool {
        get { UserDefaults.standard.object(forKey: "growthLearning") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "growthLearning"); objectWillChange.send() }
    }

    init() { load(); skills = Self.savedSkillNames() }

    var livePriority: Int { justLearned == nil ? 0 : 1 }
    var compactLeading: AnyView? {
        justLearned == nil ? nil : AnyView(Image(systemName: "leaf.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(NotchStyle.mint))
    }
    var compactTrailing: AnyView? {
        nil                                           // the leaf says it; the words show on hover
    }
    var quiet: Bool { learned.isEmpty && offers.isEmpty && skills.isEmpty }
    var card: AnyView? { AnyView(GrowthCard(module: self)) }

    func start() {
        timer?.invalidate()
        if AppDelegate.devRun { return }                  // test copies never learn from (or write to) the user's memory
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        t.tolerance = 20
        RunLoop.main.add(t, forMode: .common)
        timer = t
        // first chats seen on a fresh install are marked as read: learning starts from now, not from the archive
        if distilled.isEmpty && learned.isEmpty {
            for c in ChatStore.shared.chats { distilled[c.id] = c.updated }
            save()
        }
    }

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "memory.recall", help: "Search the user's past conversations with Notch (what was asked, decided or planned before). args: a few keywords.") { [weak self] a in
                self?.recall(a) ?? ""
            },
            ModuleCommand(name: "memory.learned", help: "List what Notch has learned about the user on its own (facts, preferences, skills).") { [weak self] _ in
                guard let self else { return "" }
                if self.learned.isEmpty && self.skills.isEmpty { return "Nothing learned yet." }
                var out = self.learned.prefix(25).enumerated().map { "\($0.offset + 1). \($0.element.text)" }
                if !self.skills.isEmpty { out.append("Skills: " + self.skills.joined(separator: ", ")) }
                return out.joined(separator: "\n")
            },
            ModuleCommand(name: "memory.forget", help: "Forget something Notch learned or was told to remember. args: its number from memory.learned, or words from it.") { [weak self] a in
                guard let self else { return "" }
                let t = a.trimmingCharacters(in: .whitespaces)
                if let n = Int(t), self.learned.indices.contains(n - 1) { let l = self.learned[n - 1]; self.forget(l); return "Forgot: \(l.text)" }
                if let l = self.learned.first(where: { $0.text.localizedCaseInsensitiveContains(t) }) { self.forget(l); return "Forgot: \(l.text)" }
                return Self.removeMemoryLines(containing: t) ? "Forgot it." : "Nothing like that in memory."
            },
            ModuleCommand(name: "memory.learning", help: "Turn Notch's learning from conversations on or off. args: on | off.") { [weak self] a in
                guard let self else { return "" }
                self.learning = !a.lowercased().contains("off")
                return self.learning ? "I'll keep learning from our conversations." : "Stopped learning. What I already know stays until you forget it."
            },
        ]
    }

    // MARK: learn

    /// Every minute: take one finished conversation (quiet for 3 min, at least one real exchange) and learn from it.
    private func tick() {
        guard learning, !busy, AppSettings.shared.useSharedMemory else { return }
        let today = Self.dayKey(Date())
        if runsToday.day != today { runsToday = (today, 0) }
        guard runsToday.count < 40 else { return }                    // a hard daily ceiling, whatever happens
        let quietFor: TimeInterval = 180
        guard let chat = ChatStore.shared.chats.first(where: { c in
            (distilled[c.id] ?? .distantPast) < c.updated
                && Date().timeIntervalSince(c.updated) > quietFor
                && c.lines.contains { $0.role == "user" } && c.lines.contains { $0.role == "assistant" }
        }) else { return }
        distilled[chat.id] = chat.updated
        save()
        // tiny exchanges ("what time is it") teach nothing; skip them without a call
        let userText = chat.lines.filter { $0.role == "user" }.map(\.text).joined(separator: " ")
        guard userText.count >= 25 else { return }
        busy = true
        runsToday.count += 1
        let input = prompt(for: chat)
        guard let cli = SubscriptionClient.cliPath else { busy = false; return }
        Task { @MainActor [weak self] in
            let out = await Self.ask(input, cli: cli)
            guard let self else { return }
            self.busy = false
            if let out { self.apply(out, from: chat) }
        }
    }

    private func prompt(for chat: SavedChat) -> String {
        var convo = ""
        for l in chat.lines.suffix(16) {
            convo += (l.role == "user" ? "USER: " : "NOTCH: ") + String(l.text.prefix(l.role == "user" ? 800 : 500)) + "\n"
        }
        let known = (try? String(contentsOf: Memory.ownFile, encoding: .utf8)) ?? ""
        let f = DateFormatter(); f.dateFormat = "d MMM"
        let history = ChatStore.shared.chats.filter { $0.id != chat.id }.prefix(40)
            .map { "\(f.string(from: $0.started)): \($0.title)" }.joined(separator: "\n")
        return """
        ALREADY KNOWN (don't repeat these):
        \(known.suffix(2500))

        SKILLS ALREADY SAVED: \(skills.isEmpty ? "none" : skills.joined(separator: ", "))
        OFFERS THE USER TURNED DOWN: \(dismissed.isEmpty ? "none" : dismissed.sorted().joined(separator: ", "))

        THEIR EARLIER ASKS (date: title):
        \(history.isEmpty ? "none" : history)

        THE CONVERSATION TO LEARN FROM:
        \(String(convo.suffix(9000)))
        """
    }

    nonisolated private static let system = """
    You are the learning step of Notch, a personal Mac assistant. Read one finished conversation and keep only what \
    will still help in a month. Be strict: most conversations teach nothing new, and empty arrays are the normal answer.
    facts: lasting facts about the user (where they live, family, work, diet, tools they use, goals, places they love). \
    Never one-off questions, never what Notch said, never guesses, never secrets (passwords, card numbers, health details \
    they didn't ask to be kept). Max 3, each one short sentence starting with "Lives", "Works", "Prefers" and so on (no "The user").
    style: how they want answers from now on, only if they said or clearly showed it (shorter, with a map, in Malayalam). Max 1.
    skill: only when the conversation worked out a multi-step way of doing something they'll likely do again \
    (a packing list routine, how they like trips planned, steps for their weekly report). Name it in 2-4 words; steps are \
    the concrete method. Otherwise null.
    skill_note: if the conversation refined a SAVED skill, the name and one-sentence lesson; otherwise null.
    routine: only when this ask repeats an earlier ask from at least 2 other days (see THEIR EARLIER ASKS) and could run \
    on a schedule: when written exactly like "every day at 8:00", "every weekday at 9:00" or "every monday at 18:00" (always "at" a 24-hour time), a short name, and a complete brief for a \
    background agent. Otherwise null. Never re-offer what they turned down.
    """

    nonisolated private static let schema = """
    {"type":"object","properties":{
    "facts":{"type":"array","items":{"type":"string"}},
    "style":{"type":"array","items":{"type":"string"}},
    "skill":{"type":["object","null"],"properties":{"name":{"type":"string"},"description":{"type":"string"},"steps":{"type":"array","items":{"type":"string"}}}},
    "skill_note":{"type":["object","null"],"properties":{"name":{"type":"string"},"lesson":{"type":"string"}}},
    "routine":{"type":["object","null"],"properties":{"when":{"type":"string"},"name":{"type":"string"},"brief":{"type":"string"}}}
    },"required":["facts","style"]}
    """

    /// One cheap, tool-less, MCP-less call. Runs at utility priority so it never competes with what the user is doing.
    nonisolated private static func ask(_ input: String, cli: String) async -> [String: Any]? {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: cli)
                p.arguments = ["-p", "--model", "haiku", "--system-prompt", system, "--json-schema", schema,
                               "--output-format", "json", "--tools", "", "--strict-mcp-config", "--setting-sources", "",
                               "--disable-slash-commands", "--no-session-persistence"]
                p.currentDirectoryURL = FileManager.default.temporaryDirectory
                p.qualityOfService = .utility
                let i = Pipe(), o = Pipe()
                p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(returning: nil); return }
                i.fileHandleForWriting.write(Data(input.utf8)); try? i.fileHandleForWriting.close()
                let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: killer)
                let data = o.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit(); killer.cancel()
                let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                if let j, let u = TokenUsage(result: j) {           // count it in Notch's token use, like every other call
                    DispatchQueue.main.async { MainActor.assumeIsolated { UsageLog.shared.recordBackground(kind: "learning", title: "Learning from a chat", usage: u) } }
                }
                nonisolated(unsafe) let out = j?["structured_output"] as? [String: Any]
                cont.resume(returning: out)
            }
        }
    }

    private func apply(_ out: [String: Any], from chat: SavedChat) {
        var newOnes: [String] = []
        for (key, kind) in [("facts", "fact"), ("style", "style")] {
            for raw in (out[key] as? [String] ?? []).prefix(3) {
                let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard t.count > 6, t.count < 220, !isKnown(t) else { continue }
                learned.insert(Learned(text: t, kind: kind, from: chat.title), at: 0)
                Memory.remember(kind == "style" ? "Answer style: \(t)" : t)
                newOnes.append(t)
            }
        }
        if let s = out["skill"] as? [String: Any], let name = (s["name"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty,
           !dismissed.contains(name.lowercased()), !skills.contains(where: { $0.caseInsensitiveCompare(Self.slug(name)) == .orderedSame }),
           !offers.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            let steps = (s["steps"] as? [String] ?? []).filter { !$0.isEmpty }
            if steps.count >= 2 { offers.append(GrowthOffer(kind: "skill", name: name, detail: s["description"] as? String ?? "", steps: Array(steps.prefix(12)))) }
        }
        if let n = out["skill_note"] as? [String: Any], let name = n["name"] as? String, let lesson = n["lesson"] as? String, !lesson.isEmpty {
            Self.addLesson(lesson, toSkill: name)
        }
        if let r = out["routine"] as? [String: Any], let name = r["name"] as? String, let when = (r["when"] as? String).map(Self.fixWhen),
           let brief = r["brief"] as? String, !name.isEmpty, !brief.isEmpty, RoutinesModule.next(after: Date(), for: when) != nil,
           !dismissed.contains(name.lowercased()), !offers.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            offers.append(GrowthOffer(kind: "routine", name: name, detail: brief, when: when))
        }
        if learned.count > 200 { learned = Array(learned.prefix(200)) }
        save()
        if let first = newOnes.first { flash(first) }
    }

    /// "every morning" → "every day at 8:00": the routine grammar needs a day and a time.
    private static func fixWhen(_ w: String) -> String {
        if RoutinesModule.next(after: Date(), for: w) != nil { return w }
        let l = w.lowercased()
        let time = l.contains("evening") || l.contains("night") ? "18:00" : l.contains("afternoon") ? "14:00" : l.contains("noon") ? "12:00" : "8:00"
        let days = l.contains("weekday") ? "weekday" : l.contains("weekend") ? "weekend"
            : ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"].first { l.contains($0) } ?? "day"
        return "every \(days) at \(time)"
    }

    private func flash(_ text: String) {
        justLearned = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            self?.justLearned = nil
        }
    }

    /// Plain word overlap against everything already known; good enough to stop repeats without another call.
    private func isKnown(_ t: String) -> Bool {
        let words = Self.words(t)
        guard !words.isEmpty else { return true }
        let known = ((try? String(contentsOf: Memory.ownFile, encoding: .utf8)) ?? "").components(separatedBy: "\n")
        return known.contains { line in
            let w = Self.words(line)
            return !w.isEmpty && Double(words.intersection(w).count) / Double(min(words.count, w.count)) >= 0.7
        }
    }

    private static func words(_ s: String) -> Set<String> {
        let stop: Set<String> = ["the", "a", "an", "and", "or", "to", "of", "in", "on", "for", "with", "is", "are", "user", "they", "their", "likes", "prefers", "answer", "style"]
        return Set(s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 2 && !stop.contains($0) })
    }

    // MARK: offers

    func keep(_ o: GrowthOffer) {
        offers.removeAll { $0.id == o.id }
        if o.kind == "skill" {
            if Self.writeSkill(o) { skills = Self.savedSkillNames(); flash("Skill: \(o.name)") }
        } else if let routines = ModuleCenter.shared.modules.compactMap({ $0 as? RoutinesModule }).first,
                  let add = routines.commands.first(where: { $0.name == "routine.add" }) {
            let args = "\(o.when) | \(o.name) | \(o.detail)"
            Task { _ = await add.run(args) }
        }
        save()
    }

    func dismiss(_ o: GrowthOffer) {
        offers.removeAll { $0.id == o.id }
        dismissed.insert(o.name.lowercased())
        save()
    }

    func forget(_ l: Learned) {
        learned.removeAll { $0.id == l.id }
        _ = Self.removeMemoryLines(containing: l.text)
        save()
    }

    // MARK: recall (local search over saved chats; nothing leaves the Mac)

    func recall(_ query: String) -> String {
        let terms = Self.words(query)
        guard !terms.isEmpty else { return "Say what to look for." }
        let f = DateFormatter(); f.dateFormat = "d MMM yyyy"
        let scored: [(SavedChat, Int, String)] = ChatStore.shared.chats.compactMap { c in
            var score = Self.words(c.title).intersection(terms).count * 3
            var best = ("", 0)
            for l in c.lines {
                let n = Self.words(l.text).intersection(terms).count
                score += n
                if n > best.1 { best = (l.text, n) }
            }
            return score > 0 ? (c, score, best.0) : nil
        }
        let top = scored.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.updated > $1.0.updated }.prefix(4)
        guard !top.isEmpty else { return "No past conversation about that." }
        return top.map { c, _, line in
            let ans = c.lines.last { $0.role == "assistant" }?.text ?? ""
            return "• \(f.string(from: c.started)) — \(c.title)\n  said: \(line.prefix(220))\n  last answer: \(ans.prefix(300))"
        }.joined(separator: "\n")
    }

    // MARK: skills: ~/.claude/skills/notch-<name>/SKILL.md, so Notch's agents and Claude Code both use them

    private static var skillsDir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/skills", isDirectory: true)
    }

    static func slug(_ name: String) -> String {
        "notch-" + name.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
    }

    static func savedSkillNames() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: skillsDir.path)) ?? []).filter { $0.hasPrefix("notch-") }.sorted()
    }

    private static func writeSkill(_ o: GrowthOffer) -> Bool {
        let dir = skillsDir.appendingPathComponent(slug(o.name), isDirectory: true)
        guard !FileManager.default.fileExists(atPath: dir.path) else { return false }     // never overwrite
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let desc = (o.detail.isEmpty ? o.name : o.detail).replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\"", with: "'")
        let md = """
        ---
        name: \(slug(o.name))
        description: "\(desc)"
        ---

        # \(o.name)

        Learned by Notch from the user's own conversations (\(Self.dayKey(Date()))). Follow this method when they ask for this again.

        \(o.steps.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"))

        ## Learned from use

        """
        return (try? md.write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)) != nil
    }

    private static func addLesson(_ lesson: String, toSkill name: String) {
        let s = name.hasPrefix("notch-") ? name : slug(name)
        let url = skillsDir.appendingPathComponent(s).appendingPathComponent("SKILL.md")
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        h.seekToEndOfFile(); h.write(Data("- \(lesson.replacingOccurrences(of: "\n", with: " ")) (\(dayKey(Date())))\n".utf8)); try? h.close()
    }

    func removeSkill(_ name: String) {
        // moved aside, not deleted, so a mistaken tap can be undone by hand
        let from = Self.skillsDir.appendingPathComponent(name)
        let aside = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Notch/removed-skills", isDirectory: true)
        try? FileManager.default.createDirectory(at: aside, withIntermediateDirectories: true)
        try? FileManager.default.moveItem(at: from, to: aside.appendingPathComponent("\(name)-\(Int(Date().timeIntervalSince1970))"))
        dismissed.insert(name.replacingOccurrences(of: "notch-", with: "").replacingOccurrences(of: "-", with: " "))
        skills = Self.savedSkillNames(); save()
    }

    // MARK: memory file edits

    @discardableResult
    static func removeMemoryLines(containing t: String) -> Bool {
        guard !t.isEmpty, let text = try? String(contentsOf: Memory.ownFile, encoding: .utf8) else { return false }
        let lines = text.components(separatedBy: "\n")
        let kept = lines.filter { !$0.localizedCaseInsensitiveContains(t) }
        guard kept.count != lines.count else { return false }
        try? kept.joined(separator: "\n").write(to: Memory.ownFile, atomically: true, encoding: .utf8)
        return true
    }

    static func dayKey(_ d: Date) -> String { let f = DateFormatter(); f.dateFormat = "d MMM yyyy"; return f.string(from: d) }

    var learnedThisWeek: Int { learned.filter { $0.date > Date().addingTimeInterval(-7 * 86400) }.count }

    // MARK: storage

    private struct Saved: Codable {
        var learned: [Learned]; var offers: [GrowthOffer]; var distilled: [UUID: Date]; var dismissed: [String]
    }
    private static var file: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Notch", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("growth.json")
    }
    private func load() {
        guard let d = try? Data(contentsOf: Self.file), let s = try? JSONDecoder().decode(Saved.self, from: d) else { return }
        learned = s.learned; offers = s.offers; distilled = s.distilled; dismissed = Set(s.dismissed)
    }
    private func save() {
        if AppDelegate.devRun { return }   // test copies never touch the user's real history, lessons or memory
        // keep the read-marks for chats that still exist
        let live = Set(ChatStore.shared.chats.map(\.id))
        distilled = distilled.filter { live.contains($0.key) }
        let s = Saved(learned: learned, offers: offers, distilled: distilled, dismissed: Array(dismissed))
        try? JSONEncoder().encode(s).write(to: Self.file, options: .atomic)
    }
}

/// Home card: how much Notch knows, what it offers to keep, and the latest things it learned (× to forget).
private struct GrowthCard: View {
    @ObservedObject var module: GrowthModule
    var body: some View {
        NotchStyle.card {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    NotchStyle.heading("leaf", "Grows with you")
                    Spacer()
                    Button(module.learning ? "Learning" : "Paused") { module.learning.toggle() }
                        .buttonStyle(.plain).font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(module.learning ? NotchStyle.mint : NotchStyle.secondary)
                        .help(module.learning ? "Notch learns from finished conversations. Tap to pause." : "Tap to let Notch learn again.")
                }
                Text(summary).font(.system(size: 11.5)).foregroundStyle(NotchStyle.secondary)
                ForEach(module.offers.prefix(2)) { o in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(o.kind == "skill" ? "Learn this as a skill?" : "Make this a routine?")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(NotchStyle.amber)
                        Text(o.kind == "skill" ? o.name : "\(o.name) · \(o.when)").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                        if !o.detail.isEmpty { Text(o.detail).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.7)).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
                        HStack(spacing: 6) {
                            Button { module.keep(o) } label: {
                                Text(o.kind == "skill" ? "Save skill" : "Add routine").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                                    .padding(.horizontal, 11).frame(height: 24).background(Capsule().fill(NotchStyle.accent))
                            }.buttonStyle(.plain)
                            Button { module.dismiss(o) } label: {
                                Text("No thanks").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
                                    .padding(.horizontal, 11).frame(height: 24).background(Capsule().fill(Color.white.opacity(0.1)))
                            }.buttonStyle(.plain)
                        }
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.05)))
                }
                ForEach(module.learned.prefix(3)) { l in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: l.kind == "style" ? "text.bubble" : "leaf.fill").font(.system(size: 10)).foregroundStyle(NotchStyle.mint).padding(.top, 2)
                        Text(l.text).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.88)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button { module.forget(l) } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(NotchStyle.secondary)
                        }.buttonStyle(.plain).help("Forget this").accessibilityLabel("Forget this")
                    }
                }
                if !module.skills.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles").font(.system(size: 10)).foregroundStyle(NotchStyle.mint)
                        Text(module.skills.map { $0.replacingOccurrences(of: "notch-", with: "").replacingOccurrences(of: "-", with: " ") }.joined(separator: " · "))
                            .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                    }
                }
            }
        }
    }

    private var summary: String {
        var parts = ["Knows \(module.learned.count) thing\(module.learned.count == 1 ? "" : "s")"]
        if !module.skills.isEmpty { parts.append("\(module.skills.count) skill\(module.skills.count == 1 ? "" : "s")") }
        if let n = LessonsModule.shared?.lessons.count, n > 0 { parts.append("\(n) lesson\(n == 1 ? "" : "s")") }
        parts.append("\(ChatStore.shared.chats.count) chats")
        let week = module.learnedThisWeek
        return parts.joined(separator: " · ") + (week > 0 ? " · +\(week) this week" : "")
    }
}
