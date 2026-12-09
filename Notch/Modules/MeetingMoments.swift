//
//  MeetingMoments.swift
//  Two minutes before a meeting with a call link, the meeting grows out of the notch: its title, "starts in
//  2 min", and Join (opens the call) / Later. It stays until answered, like an incoming call, and goes away by
//  itself once the meeting has started for 5 minutes. For an in-person meeting with a travel time, it appears
//  at "leave now" instead. One timer for the next meeting only; nothing polls. Silent. Our own design.
//

import AppKit
import SwiftUI

@MainActor
enum MeetingMoments {
    private static var timer: Timer?
    private static var shown: Set<String> = []
    private static var last: [CalEvent] = []
    static var enabled: Bool { UserDefaults.standard.object(forKey: "meetingMoments") as? Bool ?? true }

    /// Called after each calendar refresh with today's events.
    static func schedule(_ events: [CalEvent]) {
        timer?.invalidate(); timer = nil
        last = events
        guard enabled, !AppDelegate.devRun || ProcessInfo.processInfo.environment["NOTCH_MEETING_TEST"] != nil else { return }
        let now = Date()
        // the next meeting whose moment is still ahead (or just due)
        let next = events.compactMap { e -> (CalEvent, Date)? in
            guard !e.allDay, !shown.contains(e.id), e.start > now.addingTimeInterval(-60) else { return nil }
            if e.joinURL != nil { return (e, e.start.addingTimeInterval(-120)) }
            if let leave = CalendarTravel.shared.leaveAt(e) { return (e, leave) }
            return nil
        }.min { $0.1 < $1.1 }
        guard let (e, at) = next else { return }
        let fire = max(at, now.addingTimeInterval(0.5))
        let t = Timer(fire: fire, interval: 0, repeats: false) { _ in MainActor.assumeIsolated { show(e); schedule(last) } }
        t.tolerance = 2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    static func show(_ e: CalEvent) {
        guard !shown.contains(e.id) else { return }
        shown.insert(e.id)
        let mins = max(0, Int((e.start.timeIntervalSinceNow / 60).rounded(.up)))
        let when = mins == 0 ? "starting now" : "starts in \(mins) min"
        var actions: [IslandAction] = []
        if let u = e.joinURL { actions.append(IslandAction(label: "Join", primary: true) { NSWorkspace.shared.open(u) }) }
        else if CalendarTravel.shared.leaveAt(e) != nil { actions.append(IslandAction(label: "Directions", primary: true) {
            let place = CalendarTravel.shared.places[e.id] ?? e.title
            if let q = place.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed), let u = URL(string: "maps://?daddr=\(q)") { NSWorkspace.shared.open(u) }
        }) }
        actions.append(IslandAction(label: "Later") {})
        var ev = IslandEvent(icon: e.joinURL != nil ? "video.fill" : "car.fill", app: "Calendar", appBundle: "com.apple.iCal",
                             title: e.title, body: e.joinURL != nil ? when : "Leave now · \(when)", actions: actions,
                             priority: .high, sticky: true, privateApp: false)
        ev.tint = NotchStyle.amber
        IslandEvents.shared.post(ev)
        // a sticky moment must not outlive the meeting's start by much
        let id = ev.id
        DispatchQueue.main.asyncAfter(deadline: .now() + max(60, e.start.timeIntervalSinceNow + 300)) {
            if IslandEvents.shared.current?.id == id { IslandEvents.shared.dismiss() }
        }
    }
}
