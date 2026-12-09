//
//  Glass.swift
//  Apple's Liquid Glass for Notch's surfaces, so it looks like part of macOS: Home cards, the cards that slide out
//  under the notch (job done, questions, Claude approvals), island events and buttons. On macOS 26 and later this
//  is the real system material (`glassEffect`), which refracts what is behind it and adapts to light and dark;
//  on older macOS it falls back to the frosted system material with the same shapes. Text stays SF Pro, Apple's
//  own font. The closed notch itself stays black so it melts into the camera housing, as Apple does with the
//  Dynamic Island. One switch in Settings ("Look: Liquid Glass / Solid") for people who prefer the solid look.
//

import AppKit
import SwiftUI

enum Glass {
    /// Liquid Glass on (default) or the older solid dark look.
    static var on: Bool {
        // Liquid Glass is drawn by the window server, so offscreen snapshots (QA cards, island states) can't show
        // it: test copies use the solid look, which has the same layout. NOTCH_GLASS=1 forces glass anyway.
        let env = ProcessInfo.processInfo.environment
        if env["NOTCH_GLASS"] != "1", env.keys.contains(where: { $0.hasPrefix("NOTCH_") && $0 != "NOTCH_LOG" }) { return false }
        // Reduce Transparency or Increase Contrast in System Settings → solid cards, as Apple's own apps do
        let ws = NSWorkspace.shared
        if ws.accessibilityDisplayShouldReduceTransparency || ws.accessibilityDisplayShouldIncreaseContrast { return false }
        return UserDefaults.standard.object(forKey: "liquidGlass") as? Bool ?? true
    }

    /// Increase Contrast: fully opaque cards and a visible edge.
    static var highContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
}

extension View {
    /// A Liquid Glass surface in `shape`. `tint` colours it lightly (amber for "needs you"); `interactive` makes it
    /// react to the pointer like Apple's controls.
    @ViewBuilder
    func notchGlass<S: Shape>(_ shape: S, tint: Color? = nil, interactive: Bool = false, fallback: Color = Color.black.opacity(0.92)) -> some View {
        if !Glass.on {
            self.background(shape.fill(Glass.highContrast ? Color.black : fallback))
                .overlay(shape.stroke(Color.white.opacity(Glass.highContrast ? 0.55 : 0.1), lineWidth: Glass.highContrast ? 1.5 : 1))
        } else if #available(macOS 26.0, *) {
            self.glassEffect(Self.glass(tint: tint, interactive: interactive), in: shape)
        } else {
            self.background(shape.fill(.ultraThinMaterial))
                .background(shape.fill((tint ?? .black).opacity(tint == nil ? 0.35 : 0.18)))
                .overlay(shape.stroke(LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom), lineWidth: 0.8))
        }
    }

    /// Rounded-rectangle shorthand (Notch's cards use continuous corners).
    func notchGlass(cornerRadius r: CGFloat, tint: Color? = nil, interactive: Bool = false) -> some View {
        notchGlass(RoundedRectangle(cornerRadius: r, style: .continuous), tint: tint, interactive: interactive)
    }

    @available(macOS 26.0, *)
    fileprivate static func glass(tint: Color?, interactive: Bool) -> SwiftUI.Glass {
        // Notch's text is white: a light dark tint keeps it readable over bright windows and wallpapers
        var g = SwiftUI.Glass.regular.tint(tint.map { $0.opacity(0.35) } ?? Color.black.opacity(0.42))
        if interactive { g = g.interactive() }
        return g
    }
}

/// A glass pill button: primary ones are tinted with Notch's mint, others are clear glass.
struct GlassPill: View {
    let title: String
    var primary = false
    var tint: Color = NotchStyle.mint
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 11).frame(height: 24)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .notchGlass(Capsule(), tint: primary ? tint : nil, interactive: true,
                    fallback: primary ? tint : Color.white.opacity(0.1))
    }
}

/// Groups several glass shapes so they blend and morph together (macOS 26), or does nothing on older systems.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder let content: Content
    var body: some View {
        if Glass.on, #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// Settings row: Liquid Glass (Apple's material) or the solid dark look.
struct GlassSetting: View {
    @AppStorage("liquidGlass") private var on = true
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Liquid Glass", isOn: $on)
            Text("Cards and panels use Apple's Liquid Glass so Notch blends with macOS. Off: solid dark cards. Takes effect as cards redraw.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}
