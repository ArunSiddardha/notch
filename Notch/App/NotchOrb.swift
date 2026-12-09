//
//  NotchOrb.swift
//  One status mark for the closed notch, in the spirit of Siri and Apple Intelligence on macOS: a small glowing
//  orb in a blue-purple-pink-orange gradient that changes how it moves, not what it is.
//    • listening: the orb swells with the voice (the live mic level)
//    • thinking: a calm turning ring of colour around a dark core
//    • working: the same ring, turning faster
//    • speaking / reading: the orb breathes
//  Plain shapes and gradients only (no Canvas); still under Reduce Motion. Our own design.
//

import SwiftUI

struct NotchOrb: View {
    enum Mode { case listening, thinking, working, speaking }
    var mode: Mode
    /// 0…1 microphone (or voice) level, used while listening.
    var level: Double = 0
    var size: CGFloat = 20
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spin = false
    @State private var breathe = false

    /// Siri's vivid palette in Apple system colours (cyan, indigo, purple, pink, orange), looped.
    static let colors: [Color] = [0x64D2FF, 0x5E5CE6, 0xBF5AF2, 0xFF375F, 0xFF9F0A, 0x64D2FF].map {
        Color(red: Double(($0 >> 16) & 0xFF) / 255, green: Double(($0 >> 8) & 0xFF) / 255, blue: Double($0 & 0xFF) / 255)
    }
    private var gradient: AngularGradient { AngularGradient(colors: Self.colors, center: .center) }

    var body: some View {
        ZStack {
            // soft glow behind, like light under glass
            Circle().fill(gradient).blur(radius: size * 0.28).opacity(glowOpacity)
                .scaleEffect(scale)
            switch mode {
            case .thinking, .working:
                Circle().fill(Color.black.opacity(0.85)).padding(size * 0.16)
                Circle().strokeBorder(gradient, lineWidth: size * 0.14)
                    .rotationEffect(.degrees(spin ? 360 : 0))
                Circle().strokeBorder(gradient, lineWidth: size * 0.14).blur(radius: size * 0.08)
                    .rotationEffect(.degrees(spin ? -360 : 90)).blendMode(.plusLighter).opacity(0.6)
            case .listening, .speaking:
                ZStack {
                    Circle().fill(gradient).rotationEffect(.degrees(spin ? 360 : 0))
                    // a second colour field turning the other way, softened: the liquid Siri swirl
                    Circle().fill(gradient).rotationEffect(.degrees(spin ? -540 : 120))
                        .blur(radius: size * 0.18).blendMode(.plusLighter).opacity(0.45)
                    Circle().fill(RadialGradient(colors: [.white.opacity(0.32), .clear], center: .init(x: 0.38, y: 0.32),
                                                 startRadius: 0, endRadius: size * 0.42))
                }
                .clipShape(Circle())
                .scaleEffect(scale)
            }
        }
        .frame(width: size, height: size)
        .onAppear { start() }
        .onChange(of: mode) { _, _ in start() }
        .accessibilityLabel(label)
    }

    private var scale: CGFloat {
        switch mode {
        case .listening: return 0.78 + 0.32 * CGFloat(min(1, max(0, level)))
        case .speaking: return breathe ? 1.0 : 0.86
        default: return 1
        }
    }
    private var glowOpacity: Double {
        switch mode {
        case .listening: return 0.45 + 0.4 * min(1, max(0, level))
        case .speaking: return breathe ? 0.7 : 0.4
        case .thinking: return 0.55
        case .working: return 0.7
        }
    }
    private var label: String {
        switch mode { case .listening: return "Listening"; case .thinking: return "Thinking"; case .working: return "Working"; case .speaking: return "Speaking" }
    }

    private func start() {
        guard !reduceMotion else { spin = false; breathe = false; return }
        spin = false; breathe = false
        let period: Double = mode == .working ? 1.1 : mode == .thinking ? 2.4 : 6
        withAnimation(.linear(duration: period).repeatForever(autoreverses: false)) { spin = true }
        if mode == .speaking { withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { breathe = true } }
    }
}
