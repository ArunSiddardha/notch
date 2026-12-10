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
        if env["NOTCH_GLASS"] != "1", env["NOTCH_DEMO_MODE"] != "1", env.keys.contains(where: { $0.hasPrefix("NOTCH_") && $0 != "NOTCH_LOG" }) { return false }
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

/// Notch's control shape (Arun, 10 Dec 2026): flat top, round bottom, cut like the notch every control drops out
/// of. Replaces the round-ended pill everywhere a person taps or reads a label, so Notch never looks like a stock
/// chat app. `radius` nil = half the height (capped at 16), so small chips get a fully round bottom.
struct NotchCut: InsettableShape {
    var radius: CGFloat? = nil
    var top: CGFloat = 2.5
    var inset: CGFloat = 0
    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        let rb = max(0, min(radius ?? min(r.height / 2, 16), r.height / 2, r.width / 2))
        let rt = min(top, rb)
        return UnevenRoundedRectangle(topLeadingRadius: rt, bottomLeadingRadius: rb, bottomTrailingRadius: rb,
                                      topTrailingRadius: rt, style: .continuous).path(in: r)
    }
    func inset(by amount: CGFloat) -> NotchCut { var c = self; c.inset += amount; return c }
}

extension NotchStyle {
    /// The one lit control on a screen: a blue glass key (replaces the old white pill).
    static let primaryFill = LinearGradient(colors: [Color(red: 0x5B / 255, green: 0x90 / 255, blue: 1),
                                                     Color(red: 0x2F / 255, green: 0x66 / 255, blue: 0xE8 / 255)],
                                            startPoint: .top, endPoint: .bottom)
}

extension View {
    /// The blue rim light along the bottom edge of a notch-cut control, plus a faint top highlight.
    func notchRim<S: InsettableShape>(_ shape: S, strong: Bool = false) -> some View {
        overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(strong ? 0.45 : 0.16), .clear, NotchStyle.brandLight.opacity(strong ? 0.0 : 0.55)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 0.9))
    }
    /// A primary (lit blue) notch-cut control background, with a soft blue glow under it.
    func notchPrimary(radius: CGFloat? = nil) -> some View {
        background(NotchCut(radius: radius).fill(NotchStyle.primaryFill)
                    .shadow(color: NotchStyle.brand.opacity(0.55), radius: 8, y: 4))
            .notchRim(NotchCut(radius: radius), strong: true)
    }
}

/// A glass button in the notch-cut shape: primary ones are lit blue glass, others are clear glass.
struct GlassPill: View {
    let title: String
    var primary = false
    var tint: Color = NotchStyle.mint
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.notch(12, .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 11).frame(height: 24)
                .contentShape(NotchCut())
        }
        .buttonStyle(.plain)
        .notchGlass(NotchCut(), tint: primary ? tint : nil, interactive: true,
                    fallback: primary ? tint : Color.white.opacity(0.1))
        .notchRim(NotchCut(), strong: primary)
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
                .font(.notch(11)).foregroundStyle(.secondary)
        }
    }
}

/// Notch's type (Arun, 10 Dec 2026): Plus Jakarta Sans everywhere text is read, so Notch has its own voice instead
/// of the stock system face. Code and numbers that must line up keep SF Mono. Falls back to SF if the font is missing.
extension Font {
    static func notch(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        let name: String
        switch weight {
        case .bold, .heavy, .black: name = "PlusJakartaSans-Bold"
        case .semibold: name = "PlusJakartaSans-SemiBold"
        case .medium: name = "PlusJakartaSans-Medium"
        default: name = "PlusJakartaSans-Regular"
        }
        guard NSFont(name: name, size: size) != nil else { return .system(size: size, weight: weight) }
        return .custom(name, fixedSize: size)
    }
}
