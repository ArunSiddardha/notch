//
//  TripBoard.swift
//  Plan with me, for trips: a big board under the notch, on the user's screen, that grows as you plan together.
//  Live map with numbered stops and the real road route, each day's timetable with what to do there, and where
//  to stay (hotels Notch recommends). Opens when a trip has a plan (PlacesModule.isPlan), closes on a new chat.
//

import AppKit
import MapKit
import SwiftUI

@MainActor
final class TripBoard {
    static let shared = TripBoard()
    private var panel: NSPanel?
    private(set) var isVisible = false
    /// Slim: just the timetable, docked on the right while the real Google Maps is open beside it (WebGuide).
    final class Layout: ObservableObject { @Published var compact = false }
    let layout = Layout()
    private weak var lastPlaces: PlacesModule?

    func setCompact(_ c: Bool) {
        guard layout.compact != c else { return }
        layout.compact = c
        if isVisible, let p = lastPlaces { show(p) }
    }

    func show(_ places: PlacesModule) {
        lastPlaces = places
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        if panel == nil {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.level = .floating
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            p.hidesOnDeactivate = false
            p.contentView = NSHostingView(rootView: TripBoardView(places: places, layout: layout, onClose: { [weak self] in self?.hide() }))
            panel = p
        }
        guard let panel else { return }
        let f = screen.notchFrame
        // under the notch and below the answer card that hangs from it
        if layout.compact {
            let top = min(220, f.height * 0.2), w: CGFloat = 430
            panel.setFrame(NSRect(x: f.maxX - w - 24, y: f.minY + 28, width: w, height: f.height - top - 28), display: true, animate: isVisible)
        } else {
            let w = min(1240, f.width - 80), h = min(720, f.height - 300)
            panel.setFrame(NSRect(x: f.midX - w / 2, y: f.minY + max(40, (f.height - 250 - h)), width: w, height: h), display: true)
        }
        if !isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { c in c.duration = 0.35; panel.animator().alphaValue = AppDelegate.hidden ? 0 : 1 }
            isVisible = true
        }
    }

    func hide() {
        guard let panel, isVisible else { return }
        isVisible = false
        NSAnimationContext.runAnimationGroup({ c in c.duration = 0.25; panel.animator().alphaValue = 0 },
                                            completionHandler: { panel.orderOut(nil) })
    }
}

private struct TripBoardView: View {
    @ObservedObject var places: PlacesModule
    @ObservedObject var layout: TripBoard.Layout
    var onClose: () -> Void
    @State private var camera: MapCameraPosition = .automatic

    private var stopCoords: [CLLocationCoordinate2D] {
        places.results.compactMap { $0.item.placemark.location?.coordinate } + places.hotels.compactMap { $0.item.placemark.location?.coordinate }
    }

    private func fit() {
        let pts = stopCoords
        guard !pts.isEmpty else { return }
        var rect = MKMapRect.null
        for c in pts { let p = MKMapPoint(c); rect = rect.union(MKMapRect(x: p.x, y: p.y, width: 1, height: 1)) }
        let pad = max(rect.size.width, rect.size.height) * 0.3 + 2500
        withAnimation(.easeInOut(duration: 1.4)) { camera = .rect(rect.insetBy(dx: -pad, dy: -pad)) }
    }

    private func color(_ day: Int?) -> Color { Color(nsColor: PlacesModule.dayColor(day)) }

    var body: some View {
        HStack(spacing: 0) {
            if !layout.compact { map }
            sidebar.frame(width: 430)
        }
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color.black.opacity(0.86)))
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(.ultraThinMaterial))
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        .environment(\.colorScheme, .dark)
        .onAppear { fit() }
        .onChange(of: places.results.count) { _, _ in fit() }
        .onChange(of: places.hotels.count) { _, _ in fit() }
    }

    // MARK: map

    private var map: some View {
        Map(position: $camera) {
            ForEach(Array(places.legs.enumerated()), id: \.offset) { _, leg in
                MapPolyline(coordinates: leg.points).stroke(color(leg.day).opacity(0.95), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            }
            ForEach(places.results) { p in
                if let c = p.item.placemark.location?.coordinate {
                    Annotation(p.name, coordinate: c, anchor: .center) {
                        Text("\(p.n)").font(.notch(14, .bold)).foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(color(places.days[p.n])))
                            .overlay(Circle().strokeBorder(.white, lineWidth: 2.5))
                            .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
            }
            ForEach(places.hotels) { h in
                if let c = h.item.placemark.location?.coordinate {
                    Annotation(h.name, coordinate: c, anchor: .center) {
                        Image(systemName: "bed.double.fill").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(Color.purple))
                            .overlay(Circle().strokeBorder(.white, lineWidth: 2.5))
                            .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
                    }
                }
            }
        }
        .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll))
        .mapControlVisibility(.hidden)
        .overlay(alignment: .bottomLeading) {
            HStack(spacing: 8) {
                pill("map", "Apple Maps") { _ = places.open("all") }
                pill("globe", "Google Maps") { _ = places.openGoogleRoute() }
            }
            .padding(16)
        }
    }

    private func pill(_ icon: String, _ text: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Label(text, systemImage: icon).font(.notch(12.5, .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(Color.black.opacity(0.6)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18)))
        }.buttonStyle(.plain)
    }

    // MARK: plan

    private var subtitle: String {
        var bits: [String] = []
        let d = places.dayNumbers.count
        if d > 1 { bits.append("\(d) days") }
        bits.append("\(places.results.count) stop\(places.results.count == 1 ? "" : "s")")
        if places.totalDrive > 0 { bits.append(PlacesModule.driveText(places.totalDrive) + " on the road") }
        return bits.joined(separator: " · ")
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("PLANNING WITH YOU").font(.notch(10.5, .bold)).tracking(1.2).foregroundStyle(NotchStyle.brandLight)
                    Text(places.query).font(.notch(24, .bold)).foregroundStyle(.white).lineLimit(1)
                    Text(subtitle).font(.notch(12.5)).foregroundStyle(.white.opacity(0.55))
                }
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.7))
                        .frame(width: 26, height: 26).background(Circle().fill(Color.white.opacity(0.1)))
                }.buttonStyle(.plain).help("Close the trip board")
            }
            .padding(.horizontal, 22).padding(.top, 22).padding(.bottom, 14)

            ScrollViewReader { sv in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(places.results.enumerated()), id: \.element.id) { i, p in
                            let d = places.days[p.n]
                            if let d, i == 0 || places.days[places.results[i - 1].n] != d {
                                Text("Day \(d)").font(.notch(13, .bold)).foregroundStyle(color(d))
                                    .padding(.top, i == 0 ? 0 : 14).padding(.bottom, 8)
                            }
                            stopRow(p, last: i == places.results.count - 1).id(p.id)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                        stay.padding(.top, 18).id("stay")
                    }
                    .padding(.horizontal, 22).padding(.bottom, 22)
                    .animation(.spring(response: 0.5, dampingFraction: 0.85), value: places.results.count)
                }
                .onChange(of: places.results.count) { _, _ in
                    withAnimation { sv.scrollTo(places.results.last?.id, anchor: .bottom) }
                }
                .onChange(of: places.hotels.count) { _, _ in withAnimation { sv.scrollTo("stay", anchor: .bottom) } }
            }
        }
        .background(Color.white.opacity(0.03))
    }

    private func stopRow(_ p: FoundPlace, last: Bool) -> some View {
        let d = places.days[p.n]
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                Text(places.times[p.n] ?? "").font(.notch(13.5, .semibold)).foregroundStyle(.white.opacity(0.7))
                    .frame(width: 46, alignment: .trailing).padding(.top, 5)
                Text("\(p.n)").font(.notch(11.5, .bold)).foregroundStyle(.white)
                    .frame(width: 24, height: 24).background(Circle().fill(color(d)))
                VStack(alignment: .leading, spacing: 3) {
                    Text(p.name).font(.notch(16.5, .semibold)).foregroundStyle(.white).lineLimit(1)
                    if let n = places.notes[p.n] {
                        Text(n).font(.notch(14)).foregroundStyle(.white.opacity(0.82)).fixedSize(horizontal: false, vertical: true)
                    }
                    let meta = [p.category, p.area].filter { !$0.isEmpty }.joined(separator: " · ")
                    if !meta.isEmpty { Text(meta).font(.notch(11)).foregroundStyle(.white.opacity(0.42)).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            if !last {
                HStack(spacing: 8) {
                    Rectangle().fill(Color.white.opacity(0.15)).frame(width: 2, height: 22).padding(.leading, 69)
                    if let leg = places.legInfo[p.n] {
                        Image(systemName: "car.fill").font(.system(size: 9))
                        Text("\(PlacesModule.driveText(leg.time)) · \(PlacesModule.distance(leg.meters))")
                    }
                }
                .font(.notch(11, .medium)).foregroundStyle(.white.opacity(0.42)).padding(.vertical, 3)
            }
        }
    }

    private var stay: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Where you'll stay", systemImage: "bed.double.fill").font(.notch(13, .bold)).foregroundStyle(.white)
            if places.hotels.isEmpty {
                Text("Booked a hotel yet? Tell Notch, and it will suggest some close to your stops.")
                    .font(.notch(12.5)).foregroundStyle(.white.opacity(0.55))
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
            } else {
                ForEach(places.hotels) { h in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "bed.double.fill").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 30, height: 30).background(RoundedRectangle(cornerRadius: 8).fill(Color.purple))
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(h.name).font(.notch(15.5, .semibold)).foregroundStyle(.white).lineLimit(1)
                                if h.n == 1 {
                                    Text("Recommended").font(.notch(10, .bold)).foregroundStyle(.white)
                                        .padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(NotchStyle.brand))
                                }
                            }
                            if let why = places.hotelNotes[h.n] {
                                Text(why).font(.notch(13)).foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true)
                            }
                            Text([h.area, places.distanceToStops(h) ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.notch(11)).foregroundStyle(.white.opacity(0.42)).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.06)))
                    .onTapGesture { h.item.openInMaps(launchOptions: nil) }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.85), value: places.hotels.count)
    }
}
