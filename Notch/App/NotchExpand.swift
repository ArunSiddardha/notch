//
//  NotchExpand.swift
//  How the notch opens. Arun (3 Dec): "how to make the notch expandable, like properly expandable".
//  Default: resting the pointer on the notch for 0.3 s opens the FULL panel (a fast pass across the top
//  of the screen doesn't); moving away closes it after 0.5 s unless the user clicked or typed in it, in which case
//  it stays until a click outside. A hover-open never takes the keyboard: typing keeps going to the user's app
//  until they click into the panel. Dragging a file onto the notch opens it too, so the file is seen landing on the
//  shelf. Settings › In the notch › "Hovering opens": Full notch / Glance / Nothing. Our own design.
//

import SwiftUI

enum HoverOpens: String, CaseIterable {
    case full, glance, off
    var label: String {
        switch self { case .full: return "Full notch"; case .glance: return "Glance"; case .off: return "Nothing (click to open)" }
    }
}

extension AppSettings {
    /// What resting the pointer on the notch does. Older installs that switched the glance off keep "Nothing".
    /// dev only (NOTCH_HOVER_TEST): set in memory, never written to the user's settings
    static var hoverOpensTest: HoverOpens?
    static var hoverOpens: HoverOpens {
        get {
            if let t = hoverOpensTest { return t }
            if let s = UserDefaults.standard.string(forKey: "hoverOpens"), let h = HoverOpens(rawValue: s) { return h }
            if UserDefaults.standard.object(forKey: "glanceOnHover") as? Bool == false { return .off }
            return .full
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "hoverOpens") }
    }
}

struct HoverOpensSetting: View {
    @State private var choice = AppSettings.hoverOpens
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Picker("Hovering opens", selection: $choice) {
                ForEach(HoverOpens.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .onChange(of: choice) { _, v in AppSettings.hoverOpens = v }
            Text("Rest the pointer on the notch to open it. Clicking always opens it.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}
