//
//  CalendarModule.swift
//  Next meetings in the notch: card, live countdown, one-tap Join.
//  EventKit only, access is requested lazily (first card display or command).
//

import AppKit
import EventKit
import SwiftUI

struct CalEvent: Identifiable, Equatable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
    let color: Color
    let joinURL: URL?

    static func == (a: CalEvent, b: CalEvent) -> Bool { a.id == b.id && a.start == b.start && a.title == b.title }
}

enum CalAccess { case unknown, granted, denied }

@MainActor
final class CalendarModule: NotchModule {
    let id = "calendar"
    let title = "Calendar"
    let symbol = "calendar"

    private let store = EKEventStore()
    private var timer: Timer?
    private var observing = false
    @Published private(set) var access: CalAccess = .unknown
    @Published private(set) var events: [CalEvent] = []

    // MARK: Lifecycle

    func start() {
        if EKEventStore.authorizationStatus(for: .event) == .fullAccess {
            access = .granted
            beginObserving()
            refresh()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    /// Lazily asks for permission. Never called at launch.
    @discardableResult
    func ensureAccess() async -> Bool {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            access = .granted
        case .notDetermined:
            let ok = (try? await store.requestFullAccessToEvents()) ?? false
            access = ok ? .granted : .denied
        default:
            access = .denied
        }
        if access == .granted { beginObserving(); refresh() }
        return access == .granted
    }

    private func beginObserving() {
        guard !observing else { return }
        observing = true
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return }
        let cal = Calendar.current
        let now = Date()
        let dayStart = cal.startOfDay(for: now)
        let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) ?? now.addingTimeInterval(86400)
        let pred = store.predicateForEvents(withStart: dayStart, end: dayEnd, calendars: nil)
        let raw = store.events(matching: pred)
        let list = raw
            .filter { $0.status != .canceled }
            .sorted { $0.startDate < $1.startDate }
            .map { e in
                CalEvent(id: (e.eventIdentifier ?? UUID().uuidString) + "\(e.startDate.timeIntervalSince1970)",
                         title: (e.title ?? "").isEmpty ? "Untitled" : e.title!,
                         start: e.startDate, end: e.endDate, allDay: e.isAllDay,
                         color: Color(nsColor: e.calendar?.color ?? .systemBlue),
                         joinURL: CalendarModule.videoLink(in: e))
            }
        if list != events { events = list } else { objectWillChange.send() }
        // in-person events: look up a travel time so the card can say "leave in 8 min"
        var places: [String: String] = [:]
        for e in raw where CalendarModule.videoLink(in: e) == nil {
            places[(e.eventIdentifier ?? "") + "\(e.startDate.timeIntervalSince1970)"] = e.structuredLocation?.title ?? e.location
        }
        CalendarTravel.shared.onChange = { [weak self] in self?.objectWillChange.send() }
        CalendarTravel.shared.update(list, places: places)
        MeetingMoments.schedule(list)          // "starts in 2 min · Join" grows out of the notch
    }

    // MARK: Queries

    /// Timed events that have not finished yet.
    var upcoming: [CalEvent] {
        let now = Date()
        return events.filter { !$0.allDay && $0.end > now }
    }

    var nextEvent: CalEvent? { upcoming.first }

    var livePriority: Int {
        guard let e = nextEvent else { return 0 }
        let d = e.start.timeIntervalSinceNow
        return (d <= 600 + CalendarTravel.lead(e) && d >= -300) ? 25 : 0
    }

    static func videoLink(in e: EKEvent) -> URL? {
        var texts: [String] = []
        if let u = e.url { texts.append(u.absoluteString) }
        if let l = e.location { texts.append(l) }
        if let n = e.notes { texts.append(n) }
        let hosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "webex"]
        let blob = texts.joined(separator: " ")
        guard let det = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(blob.startIndex..., in: blob)
        for m in det.matches(in: blob, options: [], range: range) {
            if let u = m.url, let h = u.host?.lowercased(), hosts.contains(where: { h.contains($0) }) { return u }
        }
        return nil
    }

    // MARK: Formatting

    static func timeRange(_ e: CalEvent) -> String {
        let f = DateFormatter()
        f.timeStyle = .short; f.dateStyle = .none
        return "\(f.string(from: e.start)) to \(f.string(from: e.end))"
    }

    static func relative(_ e: CalEvent) -> String {
        let s = e.start.timeIntervalSinceNow
        if s <= 0 { return "now" }
        let m = Int((s / 60).rounded(.up))
        if m < 60 { return "in \(m) min" }
        let h = m / 60, r = m % 60
        return r == 0 ? "in \(h) h" : "in \(h) h \(r) min"
    }

    static func shortRelative(_ e: CalEvent) -> String {
        let s = e.start.timeIntervalSinceNow
        if s <= 0 { return "now" }
        return "in \(Int((s / 60).rounded(.up)))m"
    }

    // MARK: Surfaces

    var compactLeading: AnyView? {
        guard let e = nextEvent else { return nil }
        return AnyView(Image(systemName: "calendar").font(.system(size: 13, weight: .semibold)).foregroundStyle(e.color).help(e.title))
    }

    var compactTrailing: AnyView? {
        guard let e = nextEvent else { return nil }
        return AnyView(CalendarCountdown(event: e))
    }

    var card: AnyView? { AnyView(CalendarCard(module: self)) }
    var quiet: Bool { upcoming.isEmpty }

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "calendar.next", help: "Say what the next calendar event is and when. args: none") { [weak self] _ in
                guard let self else { return "Calendar unavailable." }
                guard await self.ensureAccess() else { return "Calendar access is off. Ask the user to allow it in System Settings, Privacy, Calendars." }
                guard let e = self.nextEvent else { return "Nothing else on the calendar today." }
                return "\(e.title), \(CalendarModule.timeRange(e)) (\(CalendarModule.relative(e)))" + (e.joinURL != nil ? ", has a video link." : ".")
            },
            ModuleCommand(name: "calendar.today", help: "List today's calendar events. args: none") { [weak self] _ in
                guard let self else { return "Calendar unavailable." }
                guard await self.ensureAccess() else { return "Calendar access is off. Ask the user to allow it in System Settings, Privacy, Calendars." }
                if self.events.isEmpty { return "No events today." }
                return self.events.map { e in
                    e.allDay ? "All day: \(e.title)" : "\(CalendarModule.timeRange(e)): \(e.title)"
                }.joined(separator: "\n")
            },
            ModuleCommand(name: "calendar.join", help: "Open the video call link of the next event (Zoom, Meet, Teams, Webex). args: none") { [weak self] _ in
                guard let self else { return "Calendar unavailable." }
                guard await self.ensureAccess() else { return "Calendar access is off." }
                guard let e = self.upcoming.first(where: { $0.joinURL != nil }), let u = e.joinURL else {
                    return "No upcoming event today has a video link."
                }
                NSWorkspace.shared.open(u)
                return "Opening the call for \(e.title)."
            }
        ]
    }
}

// MARK: - Views

private struct CalendarCountdown: View {
    let event: CalEvent
    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { _ in
            // just the number ("12m"); amber when it's time to leave. The words show on hover.
            let full = CalendarTravel.short(event)
            Text(full.split(separator: " ").last.map(String.init) ?? full)
                .font(NotchStyle.number(12, .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(full.hasPrefix("leave") ? NotchStyle.amber : event.start.timeIntervalSinceNow <= 0 ? NotchStyle.mint : .white)
                .help(full)
        }
    }
}

private struct CalendarJoinPill: View {
    let url: URL
    var body: some View {
        Button { NSWorkspace.shared.open(url) } label: {
            Text("Join")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 14)
                .frame(minHeight: 28)
                .background(Capsule().fill(Color.white))
        }
        .buttonStyle(.plain)
    }
}

private struct CalendarRow: View {
    let event: CalEvent
    let prominent: Bool
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Circle().fill(event.color).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.title)
                    .font(.system(size: prominent ? 14 : 12.5, weight: prominent ? .semibold : .medium))
                    .foregroundStyle(.white.opacity(prominent ? 1 : 0.8))
                    .lineLimit(1)
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(CalendarModule.timeRange(event))  \u{00B7}  \(CalendarTravel.status(event))")
                            .font(NotchStyle.number(11, .regular))
                            .foregroundStyle(CalendarTravel.status(event).hasPrefix("leave now") ? NotchStyle.amber : NotchStyle.secondary)
                            .lineLimit(1)
                        if prominent, let p = CalendarTravel.progress(event) { MeetingProgress(progress: p, color: event.color) }
                    }
                }
            }
            Spacer(minLength: 6)
            if let u = event.joinURL { CalendarJoinPill(url: u) }
        }
        .frame(minHeight: 28)
    }
}

private struct CalendarCard: View {
    @ObservedObject var module: CalendarModule

    var body: some View {
        NotchStyle.card {
            VStack(alignment: .leading, spacing: 10) {
                NotchStyle.heading("calendar", "Next up")
                content
            }
        }
        .task { await module.ensureAccess() }
        .animation(NotchStyle.spring, value: module.events)
    }

    @ViewBuilder private var content: some View {
        switch module.access {
        case .denied:
            Text("Notch can show your meetings once you allow calendar access.")
                .font(.system(size: 12.5)).foregroundStyle(NotchStyle.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                    NSWorkspace.shared.open(u)
                }
            } label: {
                Text("Open Settings")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 14).frame(minHeight: 28)
                    .background(Capsule().fill(Color.white.opacity(0.14)))
            }
            .buttonStyle(.plain)
        case .unknown:
            Text("Checking your calendar").font(.system(size: 12.5)).foregroundStyle(NotchStyle.secondary)
        case .granted:
            let list = Array(module.upcoming.prefix(2))
            if list.isEmpty {
                Text("Nothing else on today.").font(.system(size: 13)).foregroundStyle(NotchStyle.secondary)
            } else {
                ForEach(Array(list.enumerated()), id: \.element.id) { i, e in
                    CalendarRow(event: e, prominent: i == 0)
                }
            }
        }
    }
}
