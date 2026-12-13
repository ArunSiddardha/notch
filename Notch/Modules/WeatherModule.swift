//
//  WeatherModule.swift
//  Current weather like iOS's widget. Location is asked lazily when the card
//  first appears; data comes from Open-Meteo (no key). Refreshes every 30 min,
//  no fast polling.
//

import AppKit
import CoreLocation
import SwiftUI

private struct WeatherSnapshot {
    var city: String
    var tempC: Double
    var highC: Double
    var lowC: Double
    var code: Int
    var isDay: Bool
}

@MainActor
private final class WeatherLocator: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    var onAuth: ((CLAuthorizationStatus) -> Void)?
    var onLocation: ((CLLocation) -> Void)?
    var onFail: (() -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    var status: CLAuthorizationStatus { manager.authorizationStatus }
    func askAuthorization() { manager.requestWhenInUseAuthorization() }
    func request() { manager.requestLocation() }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let s = manager.authorizationStatus
        Task { @MainActor in self.onAuth?(s) }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let l = locations.last else { return }
        Task { @MainActor in self.onLocation?(l) }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.onFail?() }
    }
}

@MainActor
final class WeatherModule: NotchModule {
    let id = "weather"
    let title = "Weather"
    let symbol = "cloud.sun"
    var livePriority: Int { 0 }
    var compactLeading: AnyView? { nil }
    var compactTrailing: AnyView? { nil }

    fileprivate enum Phase { case idle, needsPermission, denied, loading, ready, failed }
    fileprivate private(set) var phase: Phase = .idle { didSet { objectWillChange.send() } }
    fileprivate private(set) var snap: WeatherSnapshot? { didSet { objectWillChange.send() } }

    private let locator = WeatherLocator()
    private var lastFetch: Date?
    private var coord: (lat: Double, lon: Double, city: String)?
    private var timer: Timer?
    private var wired = false
    private var fetching = false

    var card: AnyView? { AnyView(WeatherCard(module: self)) }
    var quiet: Bool { phase == .needsPermission || phase == .failed }

    var commands: [ModuleCommand] {
        [ModuleCommand(name: "weather.now", help: "Current weather and today's high/low at the user's location. args: none") { [weak self] _ in
            guard let self else { return "Weather unavailable." }
            await self.refresh(force: false)
            guard let s = self.snap else {
                return self.phase == .denied ? "Location is off, so weather is unavailable." : "Weather is not available yet."
            }
            return "\(s.city): \(Self.fmt(s.tempC))\(Self.unit), \(Self.words(s.code, s.isDay).lowercased()). High \(Self.fmt(s.highC)), low \(Self.fmt(s.lowC))."
        }]
    }

    func start() {
        wire()
        // Passive 30-minute refresh; does nothing until location was granted.
        let t = Timer(timeInterval: 1800, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.coord != nil else { return }
                await self.refresh(force: true)
            }
        }
        t.tolerance = 120
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func wire() {
        guard !wired else { return }
        wired = true
        locator.onAuth = { [weak self] s in
            guard let self else { return }
            switch s {
            case .authorized, .authorizedAlways:
                if self.snap == nil { self.phase = .loading }
                self.locator.request()
            case .denied, .restricted: self.phase = .denied
            default: break
            }
        }
        locator.onLocation = { [weak self] loc in self?.gotLocation(loc) }
        locator.onFail = { [weak self] in
            guard let self else { return }
            if self.snap == nil { self.phase = .failed }
        }
    }

    // MARK: Card lifecycle

    fileprivate func cardAppeared() {
        wire()
        switch locator.status {
        case .notDetermined:
            phase = .needsPermission
            locator.askAuthorization()
        case .denied, .restricted:
            phase = .denied
        default:
            if let last = lastFetch, Date().timeIntervalSince(last) < 15 * 60, snap != nil { return }
            Task { await refresh(force: false) }
        }
    }

    fileprivate func openSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(u)
        }
    }

    fileprivate func retry() {
        phase = .loading
        locator.request()
    }

    // MARK: Fetching

    private func refresh(force: Bool) async {
        if !force, let last = lastFetch, Date().timeIntervalSince(last) < 15 * 60, snap != nil { return }
        if let c = coord { await fetch(c.lat, c.lon, c.city) }
        else if locator.status == .authorized || locator.status == .authorizedAlways {
            if snap == nil { phase = .loading }
            locator.request()
        }
    }

    private func gotLocation(_ loc: CLLocation) {
        let lat = (loc.coordinate.latitude * 100).rounded() / 100
        let lon = (loc.coordinate.longitude * 100).rounded() / 100
        let rounded = CLLocation(latitude: lat, longitude: lon)
        Task {
            var city = coord?.city ?? ""
            if let pm = try? await CLGeocoder().reverseGeocodeLocation(rounded).first {
                city = pm.locality ?? pm.subAdministrativeArea ?? pm.administrativeArea ?? city
            }
            coord = (lat, lon, city.isEmpty ? "Here" : city)
            await fetch(lat, lon, coord!.city)
        }
    }

    private func fetch(_ lat: Double, _ lon: Double, _ city: String) async {
        guard !fetching else { return }
        fetching = true
        defer { fetching = false }
        let urlStr = "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)&current=temperature_2m,weather_code,is_day&daily=temperature_2m_max,temperature_2m_min&timezone=auto"
        guard let url = URL(string: urlStr) else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let cur = root["current"] as? [String: Any],
                  let temp = cur["temperature_2m"] as? Double,
                  let code = (cur["weather_code"] as? NSNumber)?.intValue else { throw URLError(.cannotParseResponse) }
            let day = ((cur["is_day"] as? NSNumber)?.intValue ?? 1) == 1
            let daily = root["daily"] as? [String: Any]
            let hi = (daily?["temperature_2m_max"] as? [Double])?.first ?? temp
            let lo = (daily?["temperature_2m_min"] as? [Double])?.first ?? temp
            withAnimation(NotchStyle.spring) {
                snap = WeatherSnapshot(city: city, tempC: temp, highC: hi, lowC: lo, code: code, isDay: day)
                phase = .ready
            }
            lastFetch = Date()
        } catch {
            if snap == nil { phase = .failed }
        }
    }

    // MARK: Units + mapping

    fileprivate static var fahrenheit: Bool { Locale.current.measurementSystem == .us }
    fileprivate static var unit: String { fahrenheit ? "°F" : "°C" }
    fileprivate static func fmt(_ c: Double) -> String {
        let v = fahrenheit ? c * 9 / 5 + 32 : c
        return "\(Int(v.rounded()))°"
    }

    fileprivate static func symbol(_ code: Int, _ day: Bool) -> String {
        switch code {
        case 0: return day ? "sun.max" : "moon.stars"
        case 1, 2: return day ? "cloud.sun" : "cloud.moon"
        case 3: return "cloud"
        case 45, 48: return "cloud.fog"
        case 51, 53, 55, 56, 57: return "cloud.drizzle"
        case 61, 63, 65, 66, 67, 80, 81, 82: return day || code != 80 ? "cloud.rain" : "cloud.moon.rain"
        case 71, 73, 75, 77, 85, 86: return "cloud.snow"
        case 95, 96, 99: return "cloud.bolt.rain"
        default: return "cloud"
        }
    }

    fileprivate static func words(_ code: Int, _ day: Bool) -> String {
        switch code {
        case 0: return day ? "Clear" : "Clear night"
        case 1: return "Mostly clear"
        case 2: return "Partly cloudy"
        case 3: return "Overcast"
        case 45, 48: return "Fog"
        case 51, 53, 55: return "Drizzle"
        case 56, 57: return "Freezing drizzle"
        case 61: return "Light rain"
        case 63: return "Rain"
        case 65: return "Heavy rain"
        case 66, 67: return "Freezing rain"
        case 71: return "Light snow"
        case 73: return "Snow"
        case 75, 77: return "Heavy snow"
        case 80, 81: return "Showers"
        case 82: return "Heavy showers"
        case 85, 86: return "Snow showers"
        case 95: return "Thunderstorm"
        case 96, 99: return "Thunderstorm, hail"
        default: return "Cloudy"
        }
    }
}

private struct WeatherPill: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.notch(11.5, .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(minHeight: 28)
                .background(NotchCut().fill(Color.white.opacity(0.14)))
        }
        .buttonStyle(.plain)
    }
}

private struct WeatherCard: View {
    @ObservedObject var module: WeatherModule

    var body: some View {
        NotchStyle.card {
            VStack(alignment: .leading, spacing: 8) {
                NotchStyle.heading("cloud.sun", "Weather")
                content
            }
        }
        .onAppear { module.cardAppeared() }
        .animation(NotchStyle.spring, value: module.phase)
    }

    @ViewBuilder private var content: some View {
        switch module.phase {
        case .ready:
            if let s = module.snap { ready(s) }
        case .denied:
            VStack(alignment: .leading, spacing: 8) {
                Text("Turn on Location for weather")
                    .font(.notch(13, .semibold)).foregroundStyle(.white)
                WeatherPill(title: "Open Settings") { module.openSettings() }
            }
        case .failed:
            VStack(alignment: .leading, spacing: 8) {
                Text("Weather unavailable")
                    .font(.notch(13, .semibold)).foregroundStyle(.white)
                WeatherPill(title: "Try again") { module.retry() }
            }
        default:
            Text(module.phase == .needsPermission ? "Allow Location to see weather" : "Loading")
                .font(.notch(12)).foregroundStyle(NotchStyle.secondary)
        }
    }

    private func ready(_ s: WeatherSnapshot) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(s.city)
                    .font(.notch(13, .semibold)).foregroundStyle(.white).lineLimit(1)
                Text(WeatherModule.fmt(s.tempC))
                    .font(NotchStyle.number(36, .light)).foregroundStyle(.white)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                Image(systemName: WeatherModule.symbol(s.code, s.isDay))
                    .symbolRenderingMode(.multicolor)
                    .font(.notch(26))
                Text(WeatherModule.words(s.code, s.isDay))
                    .font(.notch(11.5)).foregroundStyle(.white).lineLimit(1)
                Text("H:\(WeatherModule.fmt(s.highC))  L:\(WeatherModule.fmt(s.lowC))")
                    .font(NotchStyle.number(10.5, .regular)).foregroundStyle(NotchStyle.secondary)
            }
        }
    }
}

// MARK: Glance dashboard (the hover card under the notch)
extension WeatherModule {
    /// What the glance's weather card shows; nil until a reading has arrived.
    var glanceInfo: (temp: String, words: String, symbol: String, city: String, range: String)? {
        guard let s = snap else { return nil }
        return (Self.fmt(s.tempC), Self.words(s.code, s.isDay), Self.symbol(s.code, s.isDay), s.city,
                "H \(Self.fmt(s.highC))  L \(Self.fmt(s.lowC))")
    }
    var glanceNeedsSetup: Bool { phase == .needsPermission || phase == .denied }
}
