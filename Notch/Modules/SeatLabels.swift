//
//  SeatLabels.swift
//  Which Claude account or Team seat ran a background session. Background Claude runs on this Mac come from
//  the job manager (feynix-jobs), which records each job's seat, folder and start/end time. Notch reads those
//  columns read-only and labels a matching session "seat2 · overnight-research". It never reads the env column
//  (it can hold a login token), never writes, and only opens the file if it exists. Cached for 30 s.
//  Our own design.
//

import Foundation
import SQLite3

@MainActor
enum SeatLabels {
    struct Job { let name: String; let account: String; let cwd: String; let started: Double; let finished: Double?; let argv: String }

    static var dbPath: String {
        ProcessInfo.processInfo.environment["NOTCH_JOBS_DB"] ?? "/Users/\(NSUserName())/feynix-jobs/state/jobs.db"
    }
    private static var cache: (jobs: [Job], at: Date)?

    /// Recent jobs (last 2 days) that ran on a seat.
    static func jobs() -> [Job] {
        if let c = cache, Date().timeIntervalSince(c.at) < 30 { return c.jobs }
        var out: [Job] = []
        defer { cache = (out, Date()) }
        guard FileManager.default.fileExists(atPath: dbPath) else { return out }
        var db: OpaquePointer?
        // read-only, and never create the file
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else { return out }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)
        let sql = "SELECT name, account, cwd, started, finished, argv FROM jobs WHERE account IS NOT NULL AND account != '' AND started > ?"
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return out }
        defer { sqlite3_finalize(st) }
        sqlite3_bind_double(st, 1, Date().addingTimeInterval(-2 * 86400).timeIntervalSince1970)
        func text(_ i: Int32) -> String { sqlite3_column_text(st, i).map { String(cString: $0) } ?? "" }
        while sqlite3_step(st) == SQLITE_ROW {
            let fin = sqlite3_column_type(st, 4) == SQLITE_NULL ? nil : sqlite3_column_double(st, 4)
            out.append(Job(name: text(0), account: text(1), cwd: text(2), started: sqlite3_column_double(st, 3), finished: fin, argv: String(text(5).prefix(4000))))
        }
        return out
    }

    /// Seats busy right now: the accounts of jobs the job manager has running ("seat2", "seat4").
    static func runningSeats() -> [String] {
        guard FileManager.default.fileExists(atPath: dbPath) else { return [] }
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else { return [] }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT DISTINCT account FROM jobs WHERE status = 'running' AND account IS NOT NULL AND account != '' ORDER BY account", -1, &st, nil) == SQLITE_OK, let st else { return [] }
        defer { sqlite3_finalize(st) }
        var out: [String] = []
        while sqlite3_step(st) == SQLITE_ROW { if let t = sqlite3_column_text(st, 0) { out.append(String(cString: t)) } }
        return out
    }

    /// "seat2 · overnight-research" for a background session that a job started, else nil.
    /// Matched by folder (when the job recorded one) and by the session starting while the job ran; when several
    /// jobs fit, by the session's opening words appearing in the job's command. Never guesses: if it can't tell
    /// which job, it shows only the seat when they all share one, else nothing.
    static func label(cwd: String, started: Date, ended: Date, opening: String = "") -> String? {
        let t0 = started.timeIntervalSince1970, t1 = ended.timeIntervalSince1970
        let hits = jobs().filter { j in
            let jEnd = j.finished ?? Date().timeIntervalSince1970
            let sameDir = j.cwd.isEmpty || j.cwd == cwd || cwd.hasPrefix(j.cwd + "/")
            return sameDir && t0 >= j.started - 15 && t0 <= jEnd + 5 && t1 >= j.started
        }
        guard !hits.isEmpty else { return nil }
        var pick: Job? = hits.count == 1 ? hits[0] : nil
        if pick == nil {
            let key = opening.lowercased().filter { $0.isLetter || $0 == " " }.split(separator: " ").prefix(6).joined(separator: " ")
            if key.count >= 12 {
                let byWords = hits.filter { $0.argv.lowercased().filter { $0.isLetter || $0 == " " }.split(separator: " ").joined(separator: " ").contains(key) }
                if byWords.count == 1 { pick = byWords[0] }
            }
        }
        guard let j = pick else {
            let seats = Set(hits.map(\.account))
            return seats.count == 1 ? seats.first : nil
        }
        let name = j.name.count > 28 ? String(j.name.prefix(27)) + "…" : j.name
        return name.isEmpty ? j.account : "\(j.account) · \(name)"
    }
}
