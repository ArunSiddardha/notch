//
//  IslandEvents.swift
//  The notch as a live island for anything that happens: a notification, a call, a finished agent, a timer.
//  One event at a time grows out of the notch, stays 4 s (paused while the pointer is on it), then tucks back in;
//  more waiting show as "+2". Private apps (messages, mail, passwords) show only "New message" unless allowed.
//  Anyone posts with IslandEvents.shared.post(...); the notch renders it (NotchPanel, mode .event).
//

import SwiftUI

struct IslandAction: Identifiable {
    let id = UUID()
    let label: String
    var primary = false
    let run: @MainActor () -> Void
}

struct IslandEvent: Identifiable {
    enum Priority: Int { case low = 0, normal = 1, high = 2 }
    let id = UUID()
    var icon: String                 // SF Symbol
    var app: String                  // "Messages", "Notch", "Calendar"
    var appBundle: String? = nil     // for the real app icon and "open"
    var title: String
    var body: String = ""
    var actions: [IslandAction] = []
    var priority: Priority = .normal
    var sticky = false               // stays until acted on (calls, approvals)
    var privateApp = false           // body hidden unless the user allowed this app
    var tint: Color = NotchStyle.mint
}

@MainActor
final class IslandEvents: ObservableObject {
    static let shared = IslandEvents()
    @Published private(set) var current: IslandEvent?
    @Published private(set) var waiting = 0
    private var queue: [IslandEvent] = []
    private var timer: Timer?
    /// The pointer is on the event: keep it open.
    var paused = false { didSet { if paused { timer?.invalidate() } else if oldValue { arm() } } }
    /// Apps whose message text may be shown in the notch (others say only "New message").
    static var revealApps: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "islandRevealApps") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "islandRevealApps") }
    }

    func post(_ e: IslandEvent) {
        if AppDelegate.devRun && ProcessInfo.processInfo.environment["NOTCH_STATES"] == nil { return }   // tests never pop events
        var e = e
        if e.privateApp, let b = e.appBundle, !Self.revealApps.contains(b) {
            let mail: Set<String> = ["com.apple.mail", "com.microsoft.Outlook", "com.readdle.smartemail-Mac", "com.superhuman.electron",
                                     "com.google.Gmail", "it.bloop.airmail2", "com.mimestream.Mimestream", "com.canarymail.mac"]
            e.body = ""; e.title = mail.contains(b) ? "New email" : "New message"
        }
        // VoiceOver users hear it (the private-safe text); with VoiceOver off nothing is spoken
        if NSWorkspace.shared.isVoiceOverEnabled {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: "\(e.app): \(e.title)", .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        if current == nil { show(e) }
        else if e.priority.rawValue > current!.priority.rawValue && !current!.sticky { queue.insert(current!, at: 0); show(e) }
        else { queue.append(e) }
        waiting = queue.count
    }

    func dismiss() {
        timer?.invalidate()
        if !queue.isEmpty { show(queue.removeFirst()) } else { withAnimation(.smooth(duration: 0.3)) { current = nil } }
        waiting = queue.count
    }

    func perform(_ a: IslandAction) { a.run(); dismiss() }

    private func show(_ e: IslandEvent) {
        withAnimation(.spring(duration: 0.45, bounce: 0.18)) { current = e }
        arm()
    }
    private func arm() {
        timer?.invalidate()
        guard let e = current, !e.sticky, !paused else { return }
        let t = Timer(timeInterval: e.priority == .high ? 7 : 4.2, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.dismiss() } }
        RunLoop.main.add(t, forMode: .common); timer = t
    }
}

/// The event as it grows out of the notch: app mark, a handwritten-ink title, one line of body, quiet actions.
struct IslandEventView: View {
    // macOS density (macos-design): caption 11, title 13 semibold, body 12, 28 pt mark, 24 pt buttons
    // Apple notification hierarchy, inside the black island (like the Dynamic Island's expanded Live Activity)
    let e: IslandEvent
    let waiting: Int
    @State private var hover = false
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            appMark
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(e.app).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                    Spacer(minLength: 4)
                    if waiting > 0 {
                        Text("+\(waiting)").font(.system(size: 12)).foregroundStyle(.white.opacity(0.55))
                            .accessibilityLabel("\(waiting) more")
                    }
                    Text("now").font(.system(size: 12)).foregroundStyle(.white.opacity(0.55))
                }
                Text(e.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                if !e.body.isEmpty {
                    Text(e.body).font(.system(size: 12)).foregroundStyle(.white.opacity(0.62))
                        .lineLimit(e.body.contains("\n") ? 4 : 2).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)          // VoiceOver: "Messages, New message"
            if !e.actions.isEmpty {
                HStack(spacing: 8) {
                    ForEach(e.actions.prefix(2)) { a in
                        Button { IslandEvents.shared.perform(a) } label: {
                            Text(a.label).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 11).frame(height: 24)
                                .background(Capsule().fill(a.primary ? e.tint : Color.white.opacity(0.16)))
                        }
                        .buttonStyle(PressableStyle())
                    }
                }
            } else if hover {
                // like macOS notifications: the close button appears on hover
                Button { IslandEvents.shared.dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
                        .frame(width: 20, height: 20).background(Circle().fill(Color.white.opacity(0.16)))
                }
                .buttonStyle(PressableStyle())
                .help("Dismiss").accessibilityLabel("Dismiss")
            }
        }
        .padding(.leading, 12).padding(.trailing, 12)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }

    @ViewBuilder private var appMark: some View {
        if let b = e.appBundle, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: b) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 28, height: 28)
                .accessibilityHidden(true)                      // the app's name is read from the text
        } else {
            // Notch's own moments: Apple's own filled-circle symbol (checkmark.circle.fill…), palette rendering
            let name = Self.circled(e.icon)
            let circled = name.hasSuffix(".circle.fill")
            Image(systemName: name)
                .symbolRenderingMode(circled || name.hasPrefix("battery") ? .palette : .monochrome)
                .foregroundStyle(.white, circled || name.hasPrefix("battery") ? e.tint : .white)   // AirPods etc.: plain white, as Apple draws them
                .font(.system(size: 24, weight: .regular))
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
        }
    }

    /// "checkmark" → "checkmark.circle.fill" when Apple has a filled-circle version of the symbol.
    static func circled(_ name: String) -> String {
        let base = name.replacingOccurrences(of: ".fill", with: "").replacingOccurrences(of: ".circle", with: "")
        let c = base + ".circle.fill"
        return NSImage(systemSymbolName: c, accessibilityDescription: nil) != nil ? c : (NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil ? name : "circle.fill")
    }
}
