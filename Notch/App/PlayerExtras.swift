//
//  PlayerExtras.swift
//  Two things the Now Playing card was missing next to the best notch players:
//    • an AirPlay / output button: Apple's own route picker (AirPods, HomePod, Apple TV, speakers), the same
//      menu macOS shows in Control Centre
//    • a volume slider for the current output, kept in step with the keys and the menu bar
//  Our own design, Apple's own controls.
//

import AppKit
import AudioToolbox
import AVKit
import CoreAudio
import SwiftUI

/// Apple's AirPlay route picker as a small button.
struct AirPlayButton: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.isRoutePickerButtonBordered = false
        v.setRoutePickerButtonColor(.white, for: .normal)
        v.setRoutePickerButtonColor(NSColor.controlAccentColor, for: .active)
        return v
    }
    func updateNSView(_ v: AVRoutePickerView, context: Context) {}
}

/// Output volume, read and written through Core Audio; follows changes made elsewhere while on screen.
@MainActor
final class OutputVolume: ObservableObject {
    static let shared = OutputVolume()
    @Published var level: Float = 0.5
    /// true while the slider is on screen (Home open): the volume HUD in the notch stays quiet then
    var sliderOnScreen = false
    private var watching: AudioDeviceID = 0
    private var block: AudioObjectPropertyListenerBlock?

    private static var mainVolume: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                   mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }

    private static func device() -> AudioDeviceID {
        var d = AudioDeviceID(0); var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &d)
        return d
    }

    func refresh() {
        let d = Self.device()
        var v: Float32 = 0; var size = UInt32(MemoryLayout<Float32>.size); var a = Self.mainVolume
        if AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v) == noErr, abs(v - level) > 0.005 { level = v }
        if d != watching { watch(d) }
    }

    func set(_ v: Float) {
        level = v
        var x = Float32(min(1, max(0, v))); var a = Self.mainVolume
        AudioObjectSetPropertyData(Self.device(), &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &x)
    }

    private func watch(_ d: AudioDeviceID) {
        var a = Self.mainVolume
        if let b = block, watching != 0 { AudioObjectRemovePropertyListenerBlock(watching, &a, DispatchQueue.main, b) }
        let b: AudioObjectPropertyListenerBlock = { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh() } }
        if AudioObjectAddPropertyListenerBlock(d, &a, DispatchQueue.main, b) == noErr { block = b; watching = d }
    }
}

/// A thin volume row: speaker, slider, louder, all in Notch's ink.
struct VolumeRow: View {
    @ObservedObject var vol = OutputVolume.shared
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.fill").font(.system(size: 9)).foregroundStyle(NotchStyle.secondary)
            InkSlider(value: Double(vol.level)) { vol.set(Float($0)) }
            Image(systemName: "speaker.wave.3.fill").font(.system(size: 9)).foregroundStyle(NotchStyle.secondary)
            AirPlayButton().frame(width: 22, height: 22).help("Play on another speaker (AirPlay)")
        }
        .onAppear { vol.refresh(); vol.sliderOnScreen = true }
        .onDisappear { vol.sliderOnScreen = false }
    }
}

/// The same thin track as the song scrubber: 3 pt with a white fill, growing to 6 pt with a 10 pt round thumb
/// while hovered or dragged. Changes apply live while dragging.
struct InkSlider: View {
    var value: Double
    let onChange: (Double) -> Void
    @State private var drag: Double? = nil
    @State private var hover = false
    var body: some View {
        GeometryReader { g in
            let frac = min(max(drag ?? value, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.15))
                Capsule().fill(Color.white.opacity(0.9)).frame(width: max(2, g.size.width * frac))
            }
            .frame(height: hover || drag != nil ? 6 : 3)
            // the thumb sits in an overlay so it never makes the track itself taller
            .overlay(alignment: .leading) {
                Circle().fill(.white).frame(width: 10, height: 10)
                    .offset(x: g.size.width * frac - 5)
                    .opacity(hover || drag != nil ? 1 : 0)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in let f = min(max(Double(v.location.x / max(g.size.width, 1)), 0), 1); drag = f; onChange(f) }
                .onEnded { _ in drag = nil })
            .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
        }
        .frame(height: 14)
    }
}
