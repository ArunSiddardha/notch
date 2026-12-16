//
//  Settings.swift
//  Bring-your-own-key settings. The API key lives in the macOS Keychain;
//  everything else is plain UserDefaults.
//

import Foundation
import Security

enum KeychainStore {
    private static let service = "com.feynixai.notch"

    static func read(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func write(_ value: String, account: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return true }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}

struct ModelOption: Identifiable, Hashable {
    let id: String
    let label: String
}

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    static let models: [ModelOption] = [
        ModelOption(id: "claude-opus-5-5", label: "Claude Opus 5.5 (best)"),
        ModelOption(id: "claude-sonnet-5-5", label: "Claude Sonnet 5.5 (faster)"),
        ModelOption(id: "claude-haiku-5-5", label: "Claude Haiku 5.5 (cheapest)"),
    ]

    @Published var anthropicKey: String {
        didSet { KeychainStore.write(anthropicKey, account: "anthropic-api-key") }
    }
    @Published var model: String {
        didSet { UserDefaults.standard.set(model, forKey: "model") }
    }
    @Published var effort: String {
        didSet { UserDefaults.standard.set(effort, forKey: "effort") }
    }
    /// "subscription" = local Claude Code login (like Hermes); "apikey" = own API key.
    @Published var provider: String {
        didSet { UserDefaults.standard.set(provider, forKey: "provider") }
    }
    var cliModel: String {
        model.contains("haiku") ? "haiku" : model.contains("sonnet") ? "sonnet" : "opus"
    }
    /// Answer fast (Sonnet, low effort), then redraw graphics in the background with the chosen model.
    /// Haiku for quick jobs, Sonnet for most, the chosen model for hard thinking.
    @Published var smartModels: Bool {
        didSet { UserDefaults.standard.set(smartModels, forKey: "smartModels") }
    }
    /// Resting the pointer on the notch opens a glance (time, next meeting, what's live).
    static var glanceOnHover: Bool {
        get { UserDefaults.standard.object(forKey: "glanceOnHover") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "glanceOnHover") }
    }
    /// A small line under each answer and agent card: tokens in/out, cache share, ≈ cost, time.
    @Published var showTokenUse: Bool {
        didSet { UserDefaults.standard.set(showTokenUse, forKey: "showTokenUse") }
    }
    @Published var fastFirst: Bool {
        didSet { UserDefaults.standard.set(fastFirst, forKey: "fastFirst") }
    }
    /// The written answer opens on the screen itself, not only inside the notch.
    @Published var answersOnScreen: Bool {
        didSet { UserDefaults.standard.set(answersOnScreen, forKey: "answersOnScreen") }
    }
    /// Bigger chat text and buttons (easier to read).
    /// Subtitles of what Notch is saying, at the bottom of the screen.
    @Published var captions: Bool {
        didSet { UserDefaults.standard.set(captions, forKey: "captions") }
    }
    @Published var largeText: Bool {
        didSet { UserDefaults.standard.set(largeText, forKey: "largeText") }
    }
    @Published var showBuddy: Bool {
        didSet { UserDefaults.standard.set(showBuddy, forKey: "showBuddyAlways") }
    }
    /// Bypass mode: do things without the Allow card and look without asking.
    /// Risky steps (send, pay, buy, delete, submit...) still ask. Private apps stay blacked out.
    @Published var bypassApprovals: Bool {
        didSet { UserDefaults.standard.set(bypassApprovals, forKey: "bypassApprovals") }
    }
    /// Trusted mode (on by default): safe, undoable actions (open apps, type, shortcuts, scroll, click, drag) run
    /// without the Allow card, like a person beside you would just do them. Anything that sends, pays, deletes,
    /// submits, posts or quits still asks, and scripts always ask.
    @Published var trustedActions: Bool {
        didSet { UserDefaults.standard.set(trustedActions, forKey: "trustedActions") }
    }
    @Published var askBeforeLooking: Bool {
        didSet { UserDefaults.standard.set(askBeforeLooking, forKey: "askBeforeLooking") }
    }
    @Published var useSharedMemory: Bool {
        didSet { UserDefaults.standard.set(useSharedMemory, forKey: "useSharedMemory") }
    }
    @Published var speakReplies: Bool {
        didSet { UserDefaults.standard.set(speakReplies, forKey: "speakReplies") }
    }

    var hasKey: Bool { !anthropicKey.trimmingCharacters(in: .whitespaces).isEmpty }

    private init() {
        // Env var lets developers run without touching the Keychain.
        let envKey = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"]
        anthropicKey = KeychainStore.read("anthropic-api-key") ?? envKey ?? ""
        model = UserDefaults.standard.string(forKey: "model") ?? "claude-sonnet-5-5"
        effort = UserDefaults.standard.string(forKey: "effort") ?? "low"
        provider = UserDefaults.standard.string(forKey: "provider")
            ?? (ProcessInfo.processInfo.environment["NOTCH_PROVIDER"] ?? "subscription")
        showBuddy = UserDefaults.standard.object(forKey: "showBuddyAlways") as? Bool ?? false
        fastFirst = UserDefaults.standard.object(forKey: "fastFirst") as? Bool ?? true
        showTokenUse = UserDefaults.standard.object(forKey: "showTokenUse") as? Bool ?? true
        smartModels = UserDefaults.standard.object(forKey: "smartModels") as? Bool ?? true
        largeText = UserDefaults.standard.bool(forKey: "largeText")
        answersOnScreen = UserDefaults.standard.object(forKey: "answersOnScreen") as? Bool ?? true
        captions = UserDefaults.standard.object(forKey: "captions") as? Bool ?? true
        askBeforeLooking = UserDefaults.standard.object(forKey: "askBeforeLooking") as? Bool ?? true
        bypassApprovals = UserDefaults.standard.bool(forKey: "bypassApprovals")
        trustedActions = UserDefaults.standard.object(forKey: "trustedActions") as? Bool ?? true
        useSharedMemory = UserDefaults.standard.object(forKey: "useSharedMemory") as? Bool ?? true
        speakReplies = UserDefaults.standard.object(forKey: "speakReplies") as? Bool ?? true
    }
}
