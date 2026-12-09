//
//  ChatStore.swift
//  Every conversation is kept on this Mac (never uploaded) so the user can
//  find, reopen and continue it later, or delete it.
//  ~/Library/Application Support/Notch/chats/<id>.json
//

import Foundation

struct SavedChat: Identifiable, Codable, Equatable {
    struct Line: Codable, Equatable { let role: String; let text: String }
    let id: UUID
    var started: Date
    var updated: Date
    var title: String
    var lines: [Line]

    var preview: String { lines.last { $0.role == "assistant" }?.text ?? lines.last?.text ?? "" }
}

@MainActor
final class ChatStore: ObservableObject {
    static let shared = ChatStore()
    @Published private(set) var chats: [SavedChat] = []

    private let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Notch/chats", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    init() { load() }

    func load() {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        chats = files.filter { $0.pathExtension == "json" }
            .compactMap { try? dec.decode(SavedChat.self, from: Data(contentsOf: $0)) }
            .sorted { $0.updated > $1.updated }
    }

    /// Saves the conversation (only real messages; status lines are left out).
    func save(id: UUID, started: Date, lines: [ChatLine]) {
        if AppDelegate.devRun { return }   // test copies never touch the user's real history, lessons or memory
        let kept = lines.compactMap { l -> SavedChat.Line? in
            switch l.role {
            case .user: return .init(role: "user", text: l.text)
            case .assistant: return .init(role: "assistant", text: l.text)
            default: return nil
            }
        }
        guard let first = kept.first(where: { $0.role == "user" }) else { return }
        let title = first.text.count > 60 ? String(first.text.prefix(57)) + "…" : first.text
        let chat = SavedChat(id: id, started: started, updated: Date(), title: title, lines: kept)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(chat) {
            try? data.write(to: dir.appendingPathComponent("\(id.uuidString).json"), options: .atomic)
        }
        if let i = chats.firstIndex(where: { $0.id == id }) { chats.remove(at: i) }
        chats.insert(chat, at: 0)
    }

    func delete(_ id: UUID) {
        if AppDelegate.devRun { return }   // test copies never touch the user's real history, lessons or memory
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(id.uuidString).json"))
        chats.removeAll { $0.id == id }
    }

    func deleteAll() {
        if AppDelegate.devRun { return }   // test copies never touch the user's real history, lessons or memory
        for c in chats { try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(c.id.uuidString).json")) }
        chats = []
    }
}
