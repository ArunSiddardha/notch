//
//  Privacy.swift
//  Personal information stays protected:
//  - private apps (messages, mail, password managers) are cut out of every
//    screenshot before anything leaves the Mac
//  - by default Notch asks before it looks at an app's screen the first time
//  - screenshots are only held in memory, never written to disk
//

import AppKit

enum ScreenConsent { case once, always, deny }

struct PendingConsent: Identifiable {
    let id = UUID()
    let appName: String
    let continuation: CheckedContinuation<ScreenConsent, Never>
}

@MainActor
enum Privacy {
    /// Never shown to the AI, whatever the user asks.
    static let privateApps: [String: String] = [
        "com.apple.MobileSMS": "Messages",
        "net.whatsapp.WhatsApp": "WhatsApp",
        "desktop.WhatsApp": "WhatsApp",
        "ru.keepcoder.Telegram": "Telegram",
        "org.telegram.desktop": "Telegram",
        "org.whispersystems.signal-desktop": "Signal",
        "com.apple.mail": "Mail",
        "com.microsoft.Outlook": "Outlook",
        "com.agilebits.onepassword7": "1Password",
        "com.1password.1password": "1Password",
        "com.bitwarden.desktop": "Bitwarden",
        "com.apple.keychainaccess": "Keychain Access",
        "com.apple.Passwords": "Passwords",
        "com.lastpass.LastPass": "LastPass",
        "com.dashlane.dashlanephonefinal": "Dashlane",
    ]

    static var privateBundleIDs: Set<String> { Set(privateApps.keys) }

    static func isPrivate(_ app: NSRunningApplication?) -> Bool {
        guard let id = app?.bundleIdentifier else { return false }
        return privateApps[id] != nil
    }

    // Apps the user said "Always" for.
    static var alwaysAllowed: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "screenAlwaysAllowed") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "screenAlwaysAllowed") }
    }

    /// Apps allowed with "Allow": until Notch quits (so it doesn't ask before every question).
    static var sessionAllowed: Set<String> = []

    static func forgetAllowedApps() { alwaysAllowed = []; sessionAllowed = [] }

    static let promptRules = """
    Privacy rules (always): Windows of private apps (messages, mail, password managers) are blacked out; never try to read them.
    Never read out, copy or type passwords, one-time codes, card numbers, bank details or ID numbers, even if visible.
    If personal information of other people is visible, do not repeat it unless the user explicitly asked about it.
    """
}
