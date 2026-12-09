//
//  RemindersModule.swift
//  Today's and overdue reminders from the Reminders app (EventKit).
//  Access is requested lazily, never at launch.
//

import AppKit
import EventKit
import SwiftUI

private struct RemindersItem: Identifiable, Equatable {
    let id: String
    var title: String
    var due: Date?
    var hasTime: Bool
}

private enum RemindersAccess { case unknown, granted, denied }

@MainActor
final class RemindersModule: NotchModule {
    let id = "reminders"
    let title = "Reminders"
    let symbol = "checklist"

    private let store = EKEventStore()
    fileprivate private(set) var items: [RemindersItem] = [] { didSet { objectWillChange.send() } }
    fileprivate private(set) var access: RemindersAccess = .unknown { didSet { objectWillChange.send() } }
    private var alertTitle: String? { didSet { objectWillChange.send() } }
    private var alertUntil = Date.distantPast
    private var alerted = Set<String>()
    private var poller: Timer?
    private var observer: NSObjectProtocol?
    private var requesting = false

    // MARK: NotchModule

    var livePriority: Int { alertTitle != nil && Date() < alertUntil ? 15 : 0 }

    var compactLeading: AnyView? {
        guard alertTitle != nil else { return nil }
        return AnyView(Image(systemName: "bell.fill")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(NotchStyle.mint))
    }

    var compactTrailing: AnyView? {
        guard let t = alertTitle else { return nil }
        return AnyView(Text(t)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .lineLimit(1)
            .frame(maxWidth: 90, alignment: .trailing))
    }

    var card: AnyView? { AnyView(RemindersCard(module: self)) }
    var quiet: Bool { items.isEmpty }

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "reminder.add",
                          help: "Add a reminder. args: free text with an optional time, e.g. 'call mum at 5pm', 'tomorrow 9am pay rent', 'stretch in 20 min'") { [weak self] a in
                await self?.addCommand(a) ?? "Reminders unavailable."
            },
            ModuleCommand(name: "reminder.list",
                          help: "List today's and overdue reminders that are not done. args: none") { [weak self] _ in
                await self?.listCommand() ?? "Reminders unavailable."
            },
            ModuleCommand(name: "reminder.complete",
                          help: "Mark a reminder done. args: a word or phrase from its title") { [weak self] a in
                await self?.completeCommand(a) ?? "Reminders unavailable."
            },
        ]
    }

    func start() {
        // Never asks for access here. Only watches if the user already granted it.
        refreshStatus()
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.reload() }
        }
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.poll() }
        }
        RunLoop.main.add(t, forMode: .common)
        poller = t
        if access == .granted { Task { await reload() } }
    }

    // MARK: Access

    private func refreshStatus() {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: access = .granted
        case .denied, .restricted, .writeOnly: access = .denied
        default: access = .unknown
        }
    }

    @discardableResult
    fileprivate func ensureAccess() async -> Bool {
        refreshStatus()
        if access == .granted { return true }
        if access == .denied || requesting { return false }
        requesting = true
        let ok = (try? await store.requestFullAccessToReminders()) ?? false
        requesting = false
        access = ok ? .granted : .denied
        if ok { await reload() }
        return ok
    }

    fileprivate func openSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders") {
            NSWorkspace.shared.open(u)
        }
    }

    // MARK: Data

    private func endOfToday() -> Date {
        let cal = Calendar.current
        return cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: Date())) ?? Date().addingTimeInterval(86400)
    }

    private func fetchDue() async -> [RemindersItem] {
        let pred = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: endOfToday(), calendars: nil)
        let rows: [RemindersItem] = await withCheckedContinuation { cont in
            store.fetchReminders(matching: pred) { found in
                let out = (found ?? []).map { r -> RemindersItem in
                    let comps = r.dueDateComponents
                    return RemindersItem(id: r.calendarItemIdentifier,
                                         title: r.title ?? "Untitled",
                                         due: comps.flatMap { Calendar.current.date(from: $0) },
                                         hasTime: comps?.hour != nil)
                }
                cont.resume(returning: out)
            }
        }
        return rows.sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
    }

    fileprivate func reload() async {
        refreshStatus()
        guard access == .granted else { return }
        let rows = await fetchDue()
        withAnimation(NotchStyle.spring) { items = Array(rows.prefix(5)) }
        checkDue(rows)
    }

    private func poll() async {
        if alertTitle != nil, Date() >= alertUntil { alertTitle = nil }
        refreshStatus()
        guard access == .granted else { return }
        let rows = await fetchDue()
        items = Array(rows.prefix(5))
        checkDue(rows)
    }

    private func checkDue(_ rows: [RemindersItem]) {
        let n = Date()
        for r in rows where r.hasTime {
            guard let d = r.due, d <= n, n.timeIntervalSince(d) < 120, !alerted.contains(r.id) else { continue }
            alerted.insert(r.id)
            alertTitle = r.title
            alertUntil = n.addingTimeInterval(60)
            objectWillChange.send()
            return
        }
    }

    fileprivate func complete(id: String) async {
        guard await ensureAccess(),
              let r = store.calendarItem(withIdentifier: id) as? EKReminder else { return }
        r.isCompleted = true
        try? store.save(r, commit: true)
        if alertTitle == r.title { alertTitle = nil }
        await reload()
    }

    @discardableResult
    fileprivate func add(_ text: String) async -> (title: String, due: Date?, hasTime: Bool)? {
        guard await ensureAccess() else { return nil }
        let p = RemindersParse.parse(text)
        guard !p.title.isEmpty, let cal = store.defaultCalendarForNewReminders() else { return nil }
        let r = EKReminder(eventStore: store)
        r.calendar = cal
        r.title = p.title
        let c = Calendar.current
        if let d = p.due {
            r.dueDateComponents = c.dateComponents([.year, .month, .day, .hour, .minute], from: d)
            r.addAlarm(EKAlarm(absoluteDate: d))
        } else {
            r.dueDateComponents = c.dateComponents([.year, .month, .day], from: Date())
        }
        do { try store.save(r, commit: true) } catch { return nil }
        await reload()
        return (p.title, p.due, p.due != nil)
    }

    // MARK: Commands

    private func addCommand(_ args: String) async -> String {
        let text = args.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "Tell me what to remind you about." }
        if !(await ensureAccess()) { return "I don't have access to Reminders. Allow it in System Settings, Privacy, Reminders." }
        guard let r = await add(text) else { return "Couldn't save that reminder." }
        if let d = r.due { return "Added \"\(r.title)\" for \(RemindersParse.describe(d))." }
        return "Added \"\(r.title)\" for today."
    }

    private func listCommand() async -> String {
        if !(await ensureAccess()) { return "I don't have access to Reminders." }
        let rows = await fetchDue()
        if rows.isEmpty { return "Nothing due today. You are all caught up." }
        return rows.map { r in
            guard let d = r.due else { return r.title }
            return "\(r.title) (\(r.hasTime ? RemindersParse.describe(d) : "today"))"
        }.joined(separator: "; ")
    }

    private func completeCommand(_ args: String) async -> String {
        let q = args.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return "Which reminder? Give a word from its title." }
        if !(await ensureAccess()) { return "I don't have access to Reminders." }
        let rows = await fetchDue()
        guard let hit = rows.first(where: { $0.title.lowercased().contains(q) }) else {
            return "No due reminder matches \"\(q)\"."
        }
        await complete(id: hit.id)
        return "Marked \"\(hit.title)\" as done."
    }
}

// MARK: - Natural date parsing

private enum RemindersParse {
    static func parse(_ raw: String) -> (title: String, due: Date?) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var due: Date?
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)

        if let rel = try? NSRegularExpression(pattern: #"\bin\s+(\d+)\s*(minutes?|mins?|hours?|hrs?|days?|h|m)\b"#, options: .caseInsensitive),
           let m = rel.firstMatch(in: text, range: full) {
            let v = Double(ns.substring(with: m.range(at: 1))) ?? 0
            let u = ns.substring(with: m.range(at: 2)).lowercased()
            let secs = u.hasPrefix("d") ? v * 86400 : (u.hasPrefix("h") ? v * 3600 : v * 60)
            due = Date().addingTimeInterval(secs)
            text = ns.replacingCharacters(in: m.range, with: " ")
        } else if let det = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
                  let m = det.matches(in: text, range: full).first, let d = m.date {
            var when = d
            let lower = text.lowercased()
            let explicitDay = ["tomorrow", "today", "tonight", "monday", "tuesday", "wednesday", "thursday",
                               "friday", "saturday", "sunday", "next", "jan", "feb", "mar", "apr", "may",
                               "jun", "jul", "aug", "sep", "oct", "nov", "dec"].contains { lower.contains($0) }
            if when < Date(), !explicitDay, let next = Calendar.current.date(byAdding: .day, value: 1, to: when) { when = next }
            due = when
            text = ns.replacingCharacters(in: m.range, with: " ")
        }

        var words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let glue: Set<String> = ["at", "on", "by", "in", "for", "to", "remind", "me", "reminder", "and"]
        while let l = words.last, glue.contains(l.lowercased()), l.lowercased() != "me" || words.count > 1 { words.removeLast() }
        if words.first?.lowercased() == "remind" {
            words.removeFirst()
            if words.first?.lowercased() == "me" { words.removeFirst() }
            if words.first?.lowercased() == "to" { words.removeFirst() }
        }
        return (words.joined(separator: " "), due)
    }

    static func describe(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale.current
        let cal = Calendar.current
        f.timeStyle = .short
        if cal.isDateInToday(d) { f.dateStyle = .none; return "today at " + f.string(from: d) }
        if cal.isDateInTomorrow(d) { f.dateStyle = .none; return "tomorrow at " + f.string(from: d) }
        f.dateStyle = .medium
        return f.string(from: d)
    }
}

// MARK: - Views

private struct RemindersRow: View {
    let item: RemindersItem
    @Binding var completing: Set<String>
    let module: RemindersModule

    private var overdue: Bool {
        guard let d = item.due else { return false }
        return item.hasTime ? d < Date() : d < Calendar.current.startOfDay(for: Date())
    }
    private var detail: String? {
        guard let d = item.due else { return nil }
        if !item.hasTime { return overdue ? "Overdue" : nil }
        let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = Calendar.current.isDateInToday(d) ? .none : .short
        return (overdue ? "Overdue, " : "") + f.string(from: d)
    }

    var body: some View {
        let done = completing.contains(item.id)
        HStack(spacing: 10) {
            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) { _ = completing.insert(item.id) }
                Task {
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    await module.complete(id: item.id)
                    completing.remove(item.id)
                }
            } label: {
                ZStack {
                    Circle().stroke(done ? NotchStyle.mint : Color.white.opacity(0.4), lineWidth: 1.6)
                        .frame(width: 20, height: 20)
                    if done {
                        Circle().fill(NotchStyle.mint).frame(width: 20, height: 20)
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.black)
                            .transition(.scale)
                    }
                }
                .scaleEffect(done ? 1.08 : 1)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Mark \(item.title) as done")

            VStack(alignment: .leading, spacing: 0) {
                Text(item.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(done ? NotchStyle.secondary : .white)
                    .strikethrough(done)
                    .lineLimit(1)
                if let d = detail {
                    Text(d)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(overdue ? NotchStyle.mint : NotchStyle.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .transition(.opacity)
    }
}

private struct RemindersCard: View {
    @ObservedObject var module: RemindersModule
    @State private var completing = Set<String>()
    @State private var adding = false
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        NotchStyle.card {
            VStack(alignment: .leading, spacing: 8) {
                NotchStyle.heading("checklist", "Reminders")
                switch module.access {
                case .denied:
                    Text("Notch can't see your reminders yet. Allow it in System Settings.")
                        .font(.system(size: 13))
                        .foregroundStyle(NotchStyle.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button { module.openSettings() } label: {
                        Text("Open Settings")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 28)
                            .background(Capsule().fill(NotchStyle.accent))
                    }
                    .buttonStyle(.plain)
                case .unknown:
                    Text("Asking for access to your reminders...")
                        .font(.system(size: 13))
                        .foregroundStyle(NotchStyle.secondary)
                case .granted:
                    if module.items.isEmpty {
                        Text("Nothing due today")
                            .font(.system(size: 13))
                            .foregroundStyle(NotchStyle.secondary)
                    } else {
                        ForEach(module.items) { r in RemindersRow(item: r, completing: $completing, module: module) }
                    }
                    addRow
                }
            }
            .animation(NotchStyle.spring, value: module.items)
        }
        .task { await module.ensureAccess() }
    }

    @ViewBuilder private var addRow: some View {
        if adding {
            HStack(spacing: 8) {
                TextField("Call mum at 5pm", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                    .focused($focused)
                    .onSubmit { submit() }
                    .padding(.horizontal, 10)
                    .frame(minHeight: 28)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.10)))
                Button { submit() } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(NotchStyle.mint))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add reminder")
            }
        } else {
            Button {
                withAnimation(NotchStyle.spring) { adding = true }
                focused = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                    Text("Add").font(.system(size: 13, weight: .medium))
                }
                .foregroundStyle(NotchStyle.mint)
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func submit() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { withAnimation(NotchStyle.spring) { adding = false }; return }
        text = ""
        withAnimation(NotchStyle.spring) { adding = false }
        Task { await module.add(t) }
    }
}
