//
//  PlacesModule.swift
//  Places, food, sights and directions, from Apple Maps data (MapKit): no keys, no accounts, nothing leaves the
//  Mac except Apple's own map search. "Where can I eat near here?", "things to do in Lisbon", "how do I get to the
//  Louvre?", "plan my day in Goa". Results come back to the AI as text (so it can explain and compare them), show on a Home card with a
//  small map (a still snapshot, not a live map view: a few MB instead of tens), and open in Apple Maps with one tap.
//  Uses the last known location only if the user already allowed location (Weather asks); never asks by itself.
//

import AppKit
import CoreLocation
import MapKit
import SwiftUI

struct FoundPlace: Identifiable {
    let id = UUID()
    let n: Int
    let item: MKMapItem
    var name: String { item.name ?? "Place" }
    var category: String {
        guard let c = item.pointOfInterestCategory else { return "" }
        return c.rawValue.replacingOccurrences(of: "MKPOICategory", with: "")
            .replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
    }
    var area: String {
        let p = item.placemark
        return [p.subLocality ?? p.thoroughfare, p.locality].compactMap { $0 }.joined(separator: ", ")
    }
}

@MainActor
final class PlacesModule: NotchModule {
    let id = "places"
    let title = "Places"
    let symbol = "map"

    @Published private(set) var query = ""
    @Published private(set) var results: [FoundPlace] = []
    /// A multi-day trip: which day each stop belongs to (stop number → day). Empty for a plain search.
    @Published private(set) var days: [Int: Int] = [:]
    /// The day being shown (nil = the whole trip). Changing it redraws the map for that day.
    @Published var dayFilter: Int? = nil { didSet { if dayFilter != oldValue { map = nil; Task { await snapshot() } } } }
    var dayNumbers: [Int] { Array(Set(days.values)).sorted() }
    /// The stops on screen now: all of them, or one day's.
    var visible: [FoundPlace] { guard let d = dayFilter else { return results }; return results.filter { days[$0.n] == d } }
    @Published private(set) var map: NSImage?
    /// Driving time and distance from a stop (its number) to the next stop on screen.
    @Published private(set) var legInfo: [Int: (time: TimeInterval, meters: CLLocationDistance)] = [:]
    var totalDrive: TimeInterval { legInfo.values.reduce(0) { $0 + $1.time } }
    static func driveText(_ t: TimeInterval) -> String {
        let m = Int((t / 60).rounded()); return m < 60 ? "\(m) min" : (m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min")
    }
    @Published private(set) var searchedAt: Date?
    /// A planned trip: the time and "what to do there" for each stop (stop number → text), from "Day 1 09:00: Place, Town — note".
    @Published private(set) var times: [Int: String] = [:]
    @Published private(set) var notes: [Int: String] = [:]
    /// Where to stay: hotels Notch recommends near the stops (place.hotels), with why.
    @Published private(set) var hotels: [FoundPlace] = []
    @Published private(set) var hotelNotes: [Int: String] = [:]
    /// The real road route between the stops on screen, one line per leg, with the day it belongs to.
    @Published private(set) var legs: [(day: Int?, points: [CLLocationCoordinate2D])] = []
    var isPlan: Bool { isRoute && (results.count > 1 || !times.isEmpty || !notes.isEmpty || !hotels.isEmpty) }
    private var origin: CLLocation?

    var livePriority: Int { 0 }
    var compactLeading: AnyView? { nil }
    var compactTrailing: AnyView? { nil }
    var card: AnyView? { results.isEmpty ? nil : AnyView(PlacesCard(module: self)) }
    var quiet: Bool { results.isEmpty }
    func start() {}

    /// Last known location, only if the user already allowed it (no prompt from here).
    private var here: CLLocation? {
        let m = CLLocationManager()
        let s = m.authorizationStatus
        guard s == .authorizedAlways || s == .authorized else { return nil }
        return m.location
    }

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "place.search", help: "Find real local businesses from Apple Maps: food, cafés, bars, shops, hotels, pharmacies, petrol. args: 'what | where' (where = a city or area, or 'here' / empty for near the user), e.g. 'vegetarian dinner | here' or 'rooftop bars | Lisbon'. Returns a numbered list with area, distance and phone; the user sees them on a map card. Use this instead of opening a web search for places.") { [weak self] a in
                await self?.search(a) ?? ""
            },
            ModuleCommand(name: "place.pin", help: "Pin places YOU chose on a map card and get their real address and location: sights, things to do, trip stops, a day plan. Pick the genuinely best places from what you know, then pin them. args: names separated by ';', each with its city, e.g. 'Belém Tower, Lisbon; Jerónimos Monastery, Lisbon; LX Factory, Lisbon'. Apple Maps has no popularity ranking, so never ask it for 'things to do'.") { [weak self] a in
                await self?.pin(a) ?? ""
            },
            ModuleCommand(name: "place.hotels", help: "Where to stay on a trip: put 2-3 hotels YOU recommend on the trip board, near the stops. args: 'Hotel name, Town — why it suits them; …' (e.g. 'Hotel Kanra Kyoto, Kyoto — quiet, walk to the station; Ace Hotel Kyoto, Kyoto — central, great for Nishiki'). Or 'near' alone to list real hotels Apple Maps finds closest to the stops. Never invent prices or ratings.") { [weak self] a in
                await self?.pinHotels(a) ?? ""
            },
            ModuleCommand(name: "place.open", help: "Open the last places in Apple Maps. args: a number from the last list, 'all' for the whole route with every stop in order (each stop pinned by Apple's place ID, so it lands on the right place), or 'google' for the same route in Google Maps.") { [weak self] a in
                if a.lowercased().contains("google") { return self?.openGoogleRoute() ?? "" }
                return self?.open(a) ?? ""
            },
            ModuleCommand(name: "place.directions", help: "Directions in Apple Maps from where the user is. args: 'destination | mode' where destination is a number from the last list or a place name/address, mode drive/walk/transit (default drive).") { [weak self] a in
                await self?.directions(a) ?? ""
            },
        ]
    }

    // MARK: search

    private func search(_ args: String) async -> String {
        let parts = args.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        let what = parts.first ?? ""
        let whereText = parts.count > 1 ? parts[1] : ""
        let nearMe = whereText.isEmpty || ["here", "near me", "nearby", "around me"].contains(whereText.lowercased())
        var center: CLLocation? = nil
        if nearMe { center = here }
        else if let g = try? await CLGeocoder().geocodeAddressString(whereText).first?.location { center = g }
        if nearMe && center == nil {
            return "I don't know where the user is (location isn't allowed). Ask which city or area, then search again."
        }
        origin = here
        let r = MKLocalSearch.Request()
        r.naturalLanguageQuery = nearMe ? what : "\(what) in \(whereText)"
        if let c = center { r.region = MKCoordinateRegion(center: c.coordinate, latitudinalMeters: nearMe ? 6_000 : 20_000, longitudinalMeters: nearMe ? 6_000 : 20_000) }
        r.resultTypes = [.pointOfInterest]
        var items = (try? await MKLocalSearch(request: r).start().mapItems) ?? []
        if let o = origin, nearMe {      // near the user: nearest first
            items.sort { ($0.placemark.location?.distance(from: o) ?? .infinity) < ($1.placemark.location?.distance(from: o) ?? .infinity) }
        }
        return show(items.prefix(8).map { $0 }, title: what.capitalized + (nearMe ? " nearby" : " · \(whereText)"))
    }

    /// Places the AI chose by name ("Sight, Town"), located by Apple Maps near their town, best name match first.
    /// Roads, hotels and shops are rejected unless the name asks for one (Maps otherwise returns "Edakkal Caves Road").
    private func pin(_ args: String) async -> String {
        let names = args.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(10)
        guard !names.isEmpty else { return "Give the places to pin, separated by ';'." }
        origin = here
        var items: [MKMapItem] = [], missing: [String] = [], itemDays: [Int] = []
        var itemTimes: [String?] = [], itemNotes: [String?] = []
        var towns: [String: CLLocation] = [:]
        var written: [String] = []      // the city as the AI wrote it ("Kyoto"), for the title: Maps may answer "伏見区"
        for whole in names {
            // "Day 1 09:00: Fushimi Inari, Kyoto — walk the gates before the crowds" → day 1, 09:00, the place, the note
            let split = whole.components(separatedBy: " — ").flatMap { $0.components(separatedBy: " | ") }
            let raw = split[0].trimmingCharacters(in: .whitespaces)
            let note = split.count > 1 ? split.dropFirst().joined(separator: " — ").trimmingCharacters(in: .whitespaces) : nil
            var n = raw, day = 0, time: String? = nil
            if let m = n.range(of: #"^\s*day\s*(\d+)\s*[:\-–·,]?\s*"#, options: [.regularExpression, .caseInsensitive]) {
                day = Int(n[m].filter(\.isNumber)) ?? 0; n = String(n[m.upperBound...])
            }
            if let m = n.range(of: #"^\s*(\d{1,2}[:.]\d{2}(\s*[ap]m)?|morning|late morning|midday|lunch|afternoon|sunset|evening|dinner|night)\s*[:\-–·,]?\s*"#, options: [.regularExpression, .caseInsensitive]) {
                time = String(n[m]).trimmingCharacters(in: CharacterSet(charactersIn: " :-–·,")).capitalized; n = String(n[m.upperBound...])
            }
            let bits = n.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let place = bits.first ?? n, town = bits.count > 1 ? bits.dropFirst().joined(separator: ", ") : ""
            if let last = town.split(separator: ",").last.map({ $0.trimmingCharacters(in: .whitespaces) }), !last.isEmpty { written.append(last) }
            if !town.isEmpty, towns[town] == nil, let g = try? await CLGeocoder().geocodeAddressString(town).first?.location { towns[town] = g }
            if let best = await Self.bestMatch(place: place, query: n, near: towns[town]) {
                items.append(best); itemDays.append(day); itemTimes.append(time); itemNotes.append(note)
            } else { missing.append(n) }
        }
        // a later turn often repeats the stops without their time or note: keep what the plan already had
        var known: [String: (day: Int, time: String?, note: String?)] = [:]
        for r in results { known[r.name] = (days[r.n] ?? 0, times[r.n], notes[r.n]) }
        for (i, it) in items.enumerated() {
            guard let k = known[it.name ?? ""] else { continue }
            if itemTimes[i] == nil { itemTimes[i] = k.time }
            if itemNotes[i] == nil { itemNotes[i] = k.note }
            if itemDays[i] == 0 { itemDays[i] = k.day }
        }
        times = Dictionary(uniqueKeysWithValues: itemTimes.enumerated().compactMap { i, t in t.map { (i + 1, $0) } })
        notes = Dictionary(uniqueKeysWithValues: itemNotes.enumerated().compactMap { i, t in t.map { (i + 1, $0) } })
        let dayMap = Dictionary(uniqueKeysWithValues: itemDays.enumerated().compactMap { $0.element > 0 ? ($0.offset + 1, $0.element) : nil })
        let nDays = Set(dayMap.values).count
        let common = { (xs: [String]) in Dictionary(grouping: xs, by: { $0 }).max { $0.value.count < $1.value.count }?.key }
        let city = common(written) ?? common(items.compactMap { $0.placemark.locality })
        var out = show(items, title: city.map { nDays > 1 ? "\($0) · \(nDays) days" : "\($0) trip" } ?? (nDays > 1 ? "Your trip · \(nDays) days · \(items.count) stops" : items.count > 1 ? "Your route · \(items.count) stops" : (items.first?.name ?? "Your place")),
                       route: true, days: dayMap)
        if !missing.isEmpty { out += "\nNot found on the map: " + missing.joined(separator: "; ") }
        if isPlan { Task { @MainActor in try? await Task.sleep(nanoseconds: 1_500_000_000); await WebGuide.shared.refreshTrip() } }
        if isPlan { TripBoard.shared.show(self); out += "\n(The user sees the plan on a big trip board: map, timings, what to do, where to stay.)" }
        return out
    }

    /// Hotels for the trip on screen: the ones the AI recommends (by name), or the real ones nearest the stops.
    private func pinHotels(_ args: String) async -> String {
        let stops = results.compactMap { $0.item.placemark.location }
        let center: CLLocation? = stops.isEmpty ? nil : CLLocation(latitude: stops.map(\.coordinate.latitude).reduce(0, +) / Double(stops.count),
                                                                    longitude: stops.map(\.coordinate.longitude).reduce(0, +) / Double(stops.count))
        var found: [MKMapItem] = [], why: [Int: String] = [:]
        let asked = args.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0.lowercased() != "near" }
        for whole in asked.prefix(4) {
            let bits = whole.components(separatedBy: " — ")
            let name = bits[0].trimmingCharacters(in: .whitespaces)
            let r = MKLocalSearch.Request(); r.naturalLanguageQuery = name; r.resultTypes = .pointOfInterest
            r.pointOfInterestFilter = MKPointOfInterestFilter(including: [.hotel])
            if let c = center { r.region = MKCoordinateRegion(center: c.coordinate, latitudinalMeters: 40_000, longitudinalMeters: 40_000) }
            if let it = (try? await MKLocalSearch(request: r).start().mapItems)?.first {
                found.append(it); if bits.count > 1 { why[found.count] = bits.dropFirst().joined(separator: " — ") }
            }
        }
        if found.isEmpty, let c = center {
            let r = MKLocalSearch.Request(); r.naturalLanguageQuery = "hotel"; r.resultTypes = .pointOfInterest
            r.pointOfInterestFilter = MKPointOfInterestFilter(including: [.hotel])
            r.region = MKCoordinateRegion(center: c.coordinate, latitudinalMeters: 6_000, longitudinalMeters: 6_000)
            let all = (try? await MKLocalSearch(request: r).start().mapItems) ?? []
            found = Array(all.sorted { ($0.placemark.location?.distance(from: c) ?? .infinity) < ($1.placemark.location?.distance(from: c) ?? .infinity) }.prefix(3))
        }
        guard !found.isEmpty else { return "Apple Maps found no hotels there." }
        hotels = found.enumerated().map { FoundPlace(n: $0.offset + 1, item: $0.element) }
        hotelNotes = why
        searchedAt = Date()
        if !results.isEmpty { TripBoard.shared.show(self) }
        return hotels.map { h in
            var s = "\(h.n). \(h.name)"
            if !h.area.isEmpty { s += " — \(h.area)" }
            if let c = center, let l = h.item.placemark.location { s += " — \(Self.distance(l.distance(from: c))) from the stops" }
            return s
        }.joined(separator: "\n") + "\n(Shown on the trip board under Where to stay.)"
    }

    /// Distance from a hotel to the middle of the trip's stops.
    func distanceToStops(_ h: FoundPlace) -> String? {
        let stops = results.compactMap { $0.item.placemark.location }
        guard !stops.isEmpty, let l = h.item.placemark.location else { return nil }
        let c = CLLocation(latitude: stops.map(\.coordinate.latitude).reduce(0, +) / Double(stops.count),
                           longitude: stops.map(\.coordinate.longitude).reduce(0, +) / Double(stops.count))
        return Self.distance(l.distance(from: c)) + " from your stops"
    }

    static func bestMatch(place: String, query: String, near: CLLocation?) async -> MKMapItem? {
        let stop: Set<String> = ["the", "of", "and", "a", "at", "in"]
        func tokens(_ s: String) -> Set<String> {
            Set(s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 1 && !stop.contains($0) })
        }
        let want = tokens(place)
        let unwanted = ["road", "rd", "street", "hotel", "residency", "resort", "homestay", "lodge", "inn", "stop", "junction", "bus", "parking", "shop", "store"]
            .filter { !want.contains($0) }
        let town = tokens(query).subtracting(want)          // "Gion, Kyoto" → {kyoto}
        // a stay, a car park or a bus stop is never the sight itself, whatever its name, unless asked for
        let wantsStay = !want.isDisjoint(with: ["hotel", "resort", "inn", "lodge", "hostel", "ryokan", "homestay", "stay"])
        func wrongKind(_ it: MKMapItem) -> Bool {
            guard let k = it.pointOfInterestCategory else { return false }
            if k == .hotel { return !wantsStay }
            return [.parking, .publicTransport, .gasStation, .evCharger, .atm].contains(k)
        }
        let areaWords: Set<String> = ["district", "area", "town", "city", "village", "ward", "quarter", "neighborhood", "neighbourhood", "old", "historic"]
        let business: Set<MKPointOfInterestCategory> = [.restaurant, .cafe, .bakery, .foodMarket, .store, .nightlife, .brewery, .winery, .fitnessCenter, .laundry, .pharmacy, .bank]
        func score(_ it: MKMapItem) -> Double {
            let got = tokens(it.name ?? "")
            var s = Double(got.intersection(want).count) / Double(max(1, want.count)) * 10
            let extra = got.subtracting(want).subtracting(town).subtracting(areaWords)
            s -= Double(extra.count) * 0.8                                      // extra words: "…Residency", "…Road" (town and "District" are fine)
            if !got.isDisjoint(with: unwanted) { s -= 8 }
            if wrongKind(it) { s -= 8 }
            // a business that only borrows the name ("Gion Katana", "Munnar Spices") is not the area or sight asked for
            if !extra.isEmpty, let k = it.pointOfInterestCategory, business.contains(k) { s -= 4 }
            // far from its town; gentle, because a state or region's centre can be 100 km from the place itself
            if let c = near, let l = it.placemark.location { s -= min(3, max(0, l.distance(from: c) - 30_000) / 50_000) }
            return s
        }
        var pool: [MKMapItem] = []
        for (q, types) in [(query, MKLocalSearch.ResultType.pointOfInterest), (place, .pointOfInterest), (query, .address)] {
            let r = MKLocalSearch.Request(); r.naturalLanguageQuery = q; r.resultTypes = types
            if let c = near { r.region = MKCoordinateRegion(center: c.coordinate, latitudinalMeters: 60_000, longitudinalMeters: 60_000) }
            pool += (try? await MKLocalSearch(request: r).start().mapItems) ?? []
            // stop early only on a clean match: "Gion" must not settle for the hotel "Miru Kyoto Gion"
            if pool.contains(where: { score($0) >= 9.5 }) { break }
        }
        guard let best = pool.max(by: { score($0) < score($1) }), score(best) > 2 else { return pool.first }
        return best
    }

    /// Put places on the card + map and describe them for the AI.
    private var isRoute = false
    private func show(_ items: [MKMapItem], title: String, route: Bool = false, days: [Int: Int] = [:]) -> String {
        isRoute = route
        if !route { times = [:]; notes = [:]; hotels = []; hotelNotes = [:] }
        self.days = days; dayFilter = nil
        let found = items.enumerated().map { FoundPlace(n: $0.offset + 1, item: $0.element) }
        query = title
        results = found
        searchedAt = Date()
        map = nil
        if found.isEmpty { return "Apple Maps found nothing for that. Try other words or another area." }
        Task { await self.snapshot() }
        return found.map { p in
            var s = "\(p.n). \(p.name)"
            if !p.category.isEmpty { s += " (\(p.category))" }
            if !p.area.isEmpty { s += " — \(p.area)" }
            if let o = origin, let l = p.item.placemark.location { s += " — \(Self.distance(l.distance(from: o))) away" }
            if let ph = p.item.phoneNumber { s += " — \(ph)" }
            return s
        }.joined(separator: "\n") + "\n(Shown to the user on a map card in the notch; place.open / place.directions use these numbers.)"
    }

    static func distance(_ m: CLLocationDistance) -> String {
        m < 1000 ? "\(Int((m / 10).rounded() * 10)) m" : String(format: "%.1f km", m / 1000)
    }

    // MARK: map picture (a still snapshot with numbered pins: light on memory)

    private func snapshot() async {
        let pts = visible.compactMap { $0.item.placemark.location?.coordinate }
        guard !pts.isEmpty else { return }
        var rect = MKMapRect.null
        for c in pts { let p = MKMapPoint(c); rect = rect.union(MKMapRect(x: p.x, y: p.y, width: 1, height: 1)) }
        let pad = max(rect.size.width, rect.size.height) * 0.35 + 1500
        rect = rect.insetBy(dx: -pad, dy: -pad)
        let o = MKMapSnapshotter.Options()
        o.mapRect = rect
        o.size = CGSize(width: 360, height: 180)
        o.appearance = NSAppearance(named: .darkAqua)
        o.pointOfInterestFilter = .excludingAll
        // a trip: the real driving route between the stops, in order (straight ink line if Maps has no road answer)
        var legs: [[CLLocationCoordinate2D]] = []
        var info: [Int: (time: TimeInterval, meters: CLLocationDistance)] = [:]
        let shown = visible.filter { $0.item.placemark.location != nil }
        if isRoute && pts.count > 1 {
            for k in 0..<(pts.count - 1) {
                let r = MKDirections.Request()
                r.source = MKMapItem(placemark: MKPlacemark(coordinate: pts[k])); r.destination = MKMapItem(placemark: MKPlacemark(coordinate: pts[k + 1]))
                r.transportType = .automobile
                if let route = try? await MKDirections(request: r).calculate().routes.first {
                    var cs = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: route.polyline.pointCount)
                    route.polyline.getCoordinates(&cs, range: NSRange(location: 0, length: route.polyline.pointCount))
                    legs.append(cs)
                    if k < shown.count { info[shown[k].n] = (route.expectedTravelTime, route.distance) }
                } else { legs.append([pts[k], pts[k + 1]]) }
            }
        }
        self.legs = legs.enumerated().map { (k, pts) in (day: k < shown.count ? days[shown[k].n] : nil, points: pts) }
        guard let snap = try? await MKMapSnapshotter(options: o).start() else { return }
        let img = NSImage(size: o.size)
        img.lockFocus()
        snap.image.draw(at: .zero, from: .zero, operation: .copy, fraction: 1)
        // MKMapSnapshotter points are already in the image's own (bottom-left) space on macOS: no flip
        for leg in legs where leg.count > 1 {
            let path = NSBezierPath()
            for (j, c) in leg.enumerated() { let p = snap.point(for: c); j == 0 ? path.move(to: p) : path.line(to: p) }
            path.lineWidth = 3; path.lineCapStyle = .round; path.lineJoinStyle = .round
            NSColor.systemGreen.withAlphaComponent(0.9).setStroke(); path.stroke()
        }
        var placed: [CGPoint] = []
        for (i, c) in pts.enumerated() {
            var p = snap.point(for: c)
            // stops a few km apart land on the same spot: fan the later pin out so every number stays readable
            var tries = 0
            while tries < 6, placed.contains(where: { hypot($0.x - p.x, $0.y - p.y) < 15 }) {
                let a = Double(tries) * .pi / 3 + .pi / 4
                p = CGPoint(x: p.x + 15 * cos(a), y: p.y + 15 * sin(a)); tries += 1
            }
            placed.append(p)
            let r = CGRect(x: p.x - 9, y: p.y - 9, width: 18, height: 18)
            let num = visible[i].n
            Self.dayColor(days[num]).setFill()
            NSBezierPath(ovalIn: r).fill()
            let s = NSAttributedString(string: "\(i + 1)", attributes: [.font: NSFont.systemFont(ofSize: 10.5, weight: .bold), .foregroundColor: NSColor.white])
            s.draw(at: CGPoint(x: r.midX - s.size().width / 2, y: r.midY - s.size().height / 2))
        }
        img.unlockFocus()
        map = img; legInfo = info
    }

    // MARK: Apple Maps

    /// One colour per day of a trip (mint for a plain route), so a 10-day map reads at a glance.
    static func dayColor(_ d: Int?) -> NSColor {
        let pal: [NSColor] = [.systemGreen, .systemBlue, .systemOrange, .systemPurple, .systemPink, .systemYellow, .systemTeal, .systemIndigo]
        guard let d, d > 0 else { return pal[0] }
        return pal[(d - 1) % pal.count]
    }

    private func item(_ arg: String) -> MKMapItem? {
        if let n = Int(arg.trimmingCharacters(in: .whitespaces)), let p = results.first(where: { $0.n == n }) { return p.item }
        return nil
    }

    /// The whole trip in Google Maps: every stop in order on one route (works in any browser, no key or sign-in).
    @discardableResult
    func openGoogleRoute() -> String {
        // stops by NAME + town (Google then shows "Bekal Fort", not the nearest hotel), coordinates only as a fallback
        let pts: [String] = visible.compactMap { p in
            let it = p.item
            if let n = it.name, !n.isEmpty {
                let town = it.placemark.locality ?? it.placemark.subAdministrativeArea ?? it.placemark.administrativeArea ?? ""
                return town.isEmpty || n.contains(town) ? n : "\(n), \(town)"
            }
            return it.placemark.location.map { String(format: "%.6f,%.6f", $0.coordinate.latitude, $0.coordinate.longitude) }
        }
        guard !pts.isEmpty else { return "No places to open yet." }
        var c = URLComponents(string: "https://www.google.com/maps/dir/")!
        c.queryItems = [URLQueryItem(name: "api", value: "1"), URLQueryItem(name: "travelmode", value: "driving")]
        let ll = { (p: String) in p }
        if pts.count == 1 {
            c = URLComponents(string: "https://www.google.com/maps/search/")!
            c.queryItems = [URLQueryItem(name: "api", value: "1"), URLQueryItem(name: "query", value: ll(pts[0]))]
        } else {
            c.queryItems! += [URLQueryItem(name: "origin", value: ll(pts[0])), URLQueryItem(name: "destination", value: ll(pts[pts.count - 1]))]
            if pts.count > 2 { c.queryItems!.append(URLQueryItem(name: "waypoints", value: pts[1..<(pts.count - 1)].map(ll).joined(separator: "|"))) }
        }
        guard let url = c.url else { return "Couldn't build the route link." }
        NSWorkspace.shared.open(url)
        return "Opened the route with all \(pts.count) stops in Google Maps."
    }

    /// One stop of an Apple Maps route, pinned exactly: Apple's own place ID when MapKit gave one
    /// (Maps then opens that very place, not a namesake), otherwise its coordinate. A bare name can
    /// land on the wrong "Gion" or the nearest hotel, so names are only the label beside an ID.
    static func appleStop(_ it: MKMapItem, _ key: String) -> [URLQueryItem] {
        let town = it.placemark.locality ?? it.placemark.subAdministrativeArea ?? ""
        let n = it.name ?? ""
        let label = n.isEmpty ? "" : (town.isEmpty || n.contains(town) ? n : "\(n), \(town)")
        if #available(macOS 15.0, *), let id = it.identifier?.rawValue, !id.isEmpty, !label.isEmpty {
            return [URLQueryItem(name: key, value: label), URLQueryItem(name: "\(key)-place-id", value: id)]
        }
        if let c = it.placemark.location?.coordinate {
            return [URLQueryItem(name: key, value: String(format: "%.6f,%.6f", c.latitude, c.longitude))]
        }
        return label.isEmpty ? [] : [URLQueryItem(name: key, value: label)]
    }

    /// https://maps.apple.com/directions?source=…&waypoint=…&destination=…&mode=driving (Apple's unified map URLs).
    static func appleRouteURL(_ items: [MKMapItem], mode: String = "driving") -> URL? {
        guard items.count >= 2 else { return nil }
        var q = appleStop(items[0], "source")
        for it in items.dropFirst().dropLast().prefix(14) { q += appleStop(it, "waypoint") }
        q += appleStop(items[items.count - 1], "destination")
        q.append(URLQueryItem(name: "mode", value: mode))
        var c = URLComponents(string: "https://maps.apple.com/directions")!
        c.queryItems = q
        return c.url
    }

    func open(_ arg: String) -> String {
        if let it = item(arg) { it.openInMaps(launchOptions: nil); return "Opened \(it.name ?? "it") in Maps." }
        let stops = visible
        guard !stops.isEmpty else { return "No places to open yet; search first." }
        if stops.count == 1 { stops[0].item.openInMaps(launchOptions: nil); return "Opened \(stops[0].name) in Maps." }
        // Apple's unified Maps URL (macOS 15.4+): one multi-stop driving route, every stop in order.
        // (MKMapItem.openMaps takes at most two items for directions, and several items only frame the area.)
        guard #available(macOS 15.4, *), let url = Self.appleRouteURL(stops.map(\.item)) else {
            MKMapItem.openMaps(with: stops.map(\.item), launchOptions: nil)       // older macOS: every stop as a pin
            return "Opened all \(stops.count) stops as pins in Maps (multi-stop routes need macOS 15.4 or later)."
        }
        NSWorkspace.shared.open(url)
        return "Opened the route with all \(stops.count) stops in Apple Maps."
    }

    private func directions(_ args: String) async -> String {
        let parts = args.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        let dest = parts.first ?? ""
        let mode: String = {
            switch (parts.count > 1 ? parts[1] : "").lowercased() {
            case let m where m.hasPrefix("walk"): return MKLaunchOptionsDirectionsModeWalking
            case let m where m.hasPrefix("transit") || m.hasPrefix("public") || m.hasPrefix("train") || m.hasPrefix("bus"): return MKLaunchOptionsDirectionsModeTransit
            default: return MKLaunchOptionsDirectionsModeDriving
            }
        }()
        var target = item(dest)
        if target == nil, !dest.isEmpty {
            let r = MKLocalSearch.Request(); r.naturalLanguageQuery = dest
            if let c = here { r.region = MKCoordinateRegion(center: c.coordinate, latitudinalMeters: 50_000, longitudinalMeters: 50_000) }
            target = try? await MKLocalSearch(request: r).start().mapItems.first
        }
        guard let t = target else { return "Couldn't find \(dest) on the map." }
        MKMapItem.openMaps(with: [MKMapItem.forCurrentLocation(), t], launchOptions: [MKLaunchOptionsDirectionsModeKey: mode])
        return "Opened directions to \(t.name ?? dest) in Maps."
    }
}

/// Home card: a small map with numbered pins, then the list. Tap a row to open it in Maps.
private struct PlacesCard: View {
    @ObservedObject var module: PlacesModule
    private func mapChip(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 9.5, weight: .semibold))
            Text(text).font(.notch(11.5, .semibold)).lineLimit(1)
        }
        .fixedSize()
        .foregroundStyle(NotchStyle.mint)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(NotchCut().fill(NotchStyle.mint.opacity(0.12)))
    }

    private func dayChip(_ label: String, _ d: Int?) -> some View {
        let on = module.dayFilter == d
        return Button { module.dayFilter = d } label: {
            Text(label).font(.notch(11.5, .semibold)).foregroundStyle(on ? .white : .white.opacity(0.8))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(NotchCut().fill(on ? NotchStyle.mint : Color.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        NotchStyle.card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    NotchStyle.heading("map", module.query)
                    Spacer()
                    if module.totalDrive > 0 {
                        Label(PlacesModule.driveText(module.totalDrive), systemImage: "car.fill")
                            .font(.notch(11, .semibold)).foregroundStyle(.white.opacity(0.55)).labelStyle(.titleAndIcon)
                            .help("Total driving between the stops shown")
                    }

                }
                if module.dayNumbers.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            dayChip("All", nil)
                            ForEach(module.dayNumbers, id: \.self) { d in dayChip("Day \(d)", d) }
                        }
                    }
                }
                if let m = module.map {
                    Image(nsImage: m).resizable().aspectRatio(contentMode: .fill)
                        .frame(maxWidth: .infinity).frame(height: 172).clipped().clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                HStack(spacing: 6) {
                    Button { _ = module.open("all") } label: { mapChip("map", module.results.count > 1 ? "Route in Apple Maps" : "Apple Maps") }.buttonStyle(.plain)
                        .help("Open the whole route, every stop in order, in Apple Maps")
                    Button { _ = module.openGoogleRoute() } label: { mapChip("globe", "Google Maps") }
                        .buttonStyle(.plain).help("The same route in Google Maps (browser)")
                }
                ForEach(Array(module.visible.prefix(6).enumerated()), id: \.element.id) { i, p in
                    let d = module.days[p.n]
                    if let d, i == 0 || module.days[module.visible[i - 1].n] != d {
                        Text("Day \(d)").font(.notch(11, .semibold)).foregroundStyle(Color(nsColor: PlacesModule.dayColor(d)))
                            .padding(.top, i == 0 ? 0 : 2)
                    }
                    Button { _ = module.open("\(p.n)") } label: {
                        HStack(spacing: 8) {
                            Text("\(p.n)").font(.notch(10.5, .bold)).foregroundStyle(.white)
                                .frame(width: 18, height: 18).background(Circle().fill(Color(nsColor: PlacesModule.dayColor(d))))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(p.name).font(.notch(13, .semibold)).foregroundStyle(.white).lineLimit(1)
                                Text([p.category, p.area].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.notch(11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if let leg = module.legInfo[p.n], i < min(module.visible.count, 6) - 1 {
                        HStack(spacing: 6) {
                            Rectangle().fill(Color.white.opacity(0.18)).frame(width: 1.5, height: 14).padding(.leading, 8.25)
                            Image(systemName: "car.fill").font(.system(size: 8.5))
                            Text("\(PlacesModule.driveText(leg.time)) · \(PlacesModule.distance(leg.meters))")
                        }
                        .font(.notch(10.5, .medium)).foregroundStyle(.white.opacity(0.45))
                    }
                }
                if module.visible.count > 6 {
                    Text(module.dayNumbers.count > 1 && module.dayFilter == nil ? "+\(module.visible.count - 6) more stops · pick a day above"
                         : "+\(module.visible.count - 6) more stops on the map")
                        .font(.notch(11, .medium)).foregroundStyle(.white.opacity(0.45))
                }
            }
        }
    }
}
