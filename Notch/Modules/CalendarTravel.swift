//
//  CalendarTravel.swift
//  Two small things that make the calendar card useful in the moment:
//    • during a meeting: a thin ink line that fills as it runs, and "ends in 12 min"
//    • before an in-person event: "leave in 8 min" from an Apple Maps travel estimate (driving, live traffic)
//  Travel times are looked up only for events with a real place (not a video call) starting in the next 3 hours,
//  only if the user already allowed location for the weather (Notch never asks from here), once per event per
//  15 minutes. Nothing runs while there is nothing coming up. Our own design.
//

import CoreLocation
import EventKit
import MapKit
import SwiftUI

@MainActor
final class CalendarTravel {
    static let shared = CalendarTravel()
    private var seconds: [String: TimeInterval] = [:]          // event id → travel seconds
    private var asked: [String: Date] = [:]
    var onChange: (() -> Void)?
    private(set) var places: [String: String] = [:]           // event id → its location text

    /// Travel seconds for an event, if known.
    func travel(_ e: CalEvent) -> TimeInterval? { seconds[e.id] }

    /// When to leave, if the event has a place and a travel time is known (5 min buffer for parking/walking in).
    func leaveAt(_ e: CalEvent) -> Date? {
        guard let t = seconds[e.id] else { return nil }
        return e.start.addingTimeInterval(-(t + 300))
    }

    /// Look up travel times for today's upcoming in-person events (called after each calendar refresh).
    func update(_ events: [CalEvent], places: [String: String]) {
        self.places = places
        guard let here = Self.here else { return }
        let now = Date()
        for e in events where !e.allDay && e.joinURL == nil {
            guard let place = places[e.id], !place.isEmpty,
                  e.start > now, e.start.timeIntervalSince(now) < 3 * 3600,
                  now.timeIntervalSince(asked[e.id] ?? .distantPast) > 900 else { continue }
            asked[e.id] = now
            Task { @MainActor [weak self] in
                guard let secs = await Self.eta(from: here, to: place) else { return }
                self?.seconds[e.id] = secs
                self?.onChange?()
            }
        }
    }

    private static var here: CLLocation? {
        let m = CLLocationManager()
        let s = m.authorizationStatus
        guard s == .authorizedAlways || s == .authorized else { return nil }
        return m.location
    }

    private static func eta(from here: CLLocation, to place: String) async -> TimeInterval? {
        let search = MKLocalSearch.Request()
        search.naturalLanguageQuery = place
        search.region = MKCoordinateRegion(center: here.coordinate, latitudinalMeters: 80_000, longitudinalMeters: 80_000)
        guard let dest = try? await MKLocalSearch(request: search).start().mapItems.first else { return nil }
        let r = MKDirections.Request()
        r.source = MKMapItem(placemark: MKPlacemark(coordinate: here.coordinate))
        r.destination = dest
        r.transportType = .automobile
        r.departureDate = Date()
        guard let t = try? await MKDirections(request: r).calculateETA().expectedTravelTime else { return nil }
        // a place right next door is not worth a "leave" note
        return t < 240 ? nil : t
    }

    // MARK: wording

    /// "ends in 12 min" · "leave in 8 min (24 min drive)" · "leave now" · "in 40 min"
    static func status(_ e: CalEvent) -> String {
        let now = Date()
        if e.start <= now {
            let m = Int((e.end.timeIntervalSince(now) / 60).rounded(.up))
            return m <= 0 ? "ending" : "ends in \(m) min"
        }
        if let leave = shared.leaveAt(e), let t = shared.travel(e) {
            let m = Int((leave.timeIntervalSince(now) / 60).rounded(.down))
            let drive = "\(Int((t / 60).rounded())) min drive"
            return m <= 0 ? "leave now · \(drive)" : "leave in \(Self.span(m)) · \(drive)"
        }
        return CalendarModule.relative(e)
    }

    /// For the closed notch: "leave 8m", "ends 12m", or the usual "in 5m".
    static func short(_ e: CalEvent) -> String {
        let now = Date()
        if e.start <= now { return "ends \(max(0, Int((e.end.timeIntervalSince(now) / 60).rounded(.up))))m" }
        if let leave = shared.leaveAt(e) {
            let m = Int((leave.timeIntervalSince(now) / 60).rounded(.down))
            if m <= 30 { return m <= 0 ? "leave now" : "leave \(m)m" }
        }
        return CalendarModule.shortRelative(e)
    }

    /// Extra lead time for the closed-notch "live" window (so "leave in 8 min" shows up in time).
    static func lead(_ e: CalEvent) -> TimeInterval { shared.travel(e).map { $0 + 300 } ?? 0 }

    static func progress(_ e: CalEvent) -> Double? {
        let now = Date()
        guard e.start <= now, e.end > now else { return nil }
        let total = e.end.timeIntervalSince(e.start)
        return total > 0 ? now.timeIntervalSince(e.start) / total : nil
    }

    private static func span(_ m: Int) -> String { m < 60 ? "\(m) min" : "\(m / 60) h \(m % 60) min" }
}

/// The meeting's ink line: a hairline track with the elapsed part drawn in the event's colour.
struct MeetingProgress: View {
    let progress: Double
    let color: Color
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule().fill(color).frame(width: max(3, g.size.width * progress))
            }
        }
        .frame(height: 3)
    }
}
