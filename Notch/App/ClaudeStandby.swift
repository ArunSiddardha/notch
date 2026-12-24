//
//  ClaudeStandby.swift
//  Starting Claude Code takes most of a second. Notch starts it while the user is still talking (or while the round
//  before is running), so it is already waiting when the question is ready. A waiting process has been sent nothing:
//  it uses no tokens. It is only used when its command line is exactly the one the question needs; otherwise the
//  question starts its own process as before. Unused ones are closed after 45 s, and as soon as one is taken.
//  Our own design.
//

import Foundation

nonisolated final class ClaudeStandby: @unchecked Sendable {
    static let shared = ClaudeStandby()
    static let off = ProcessInfo.processInfo.environment["NOTCH_NO_STANDBY"] == "1"

    final class Proc: @unchecked Sendable {
        let p = Process(), stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        let born = Date()
        init(cli: String, args: [String], noThinking: Bool) {
            p.executableURL = URL(fileURLWithPath: cli)
            p.arguments = args
            p.currentDirectoryURL = FileManager.default.temporaryDirectory
            if noThinking {
                var env = ProcessInfo.processInfo.environment
                env["MAX_THINKING_TOKENS"] = "0"
                p.environment = env
            }
            p.standardInput = stdin; p.standardOutput = stdout; p.standardError = stderr
            _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)      // a dead process is an error, not a crash
        }
        /// Sends the question. false = the process had already gone.
        func send(_ d: Data) -> Bool {
            do { try stdin.fileHandleForWriting.write(contentsOf: d); try stdin.fileHandleForWriting.close(); return true } catch { return false }
        }
        func drop() { try? stdin.fileHandleForWriting.close(); if p.isRunning { p.terminate() } }
    }

    private let lock = NSLock()
    private var waiting: [[String]: Proc] = [:]

    func prepare(cli: String, args: [String], noThinking: Bool) {
        guard !Self.off else { return }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let isNew = lock.withLock { () -> Proc? in
                if let w = waiting[args], w.p.isRunning, Date().timeIntervalSince(w.born) < 30 { return nil }
                let n = Proc(cli: cli, args: args, noThinking: noThinking)
                guard (try? n.p.run()) != nil else { return nil }
                waiting.updateValue(n, forKey: args)?.drop()
                return n
            }
            guard let n = isNew else { return }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 45) { [self] in
                let mine = lock.withLock { () -> Bool in
                    guard waiting[args] === n else { return false }
                    waiting[args] = nil; return true
                }
                if mine { n.drop() }
            }
        }
    }

    /// The waiting process for exactly this command line, if there is one; the others are closed.
    func take(args: [String]) -> Proc? {
        if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" {
            let all = lock.withLock { Array(waiting) }
            if all.isEmpty { print("STANDBY none waiting") }
            for (k, w) in all where k != args {
                let i = zip(k, args).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? -1
                let a = i >= 0 ? k[i] : "", b = i >= 0 ? args[i] : ""
                print("STANDBY other: differs at arg \(i), \(a.count) vs \(b.count) chars, common start \(a.commonPrefix(with: b).count), running \(w.p.isRunning)")
            }
        }
        let (hit, rest) = lock.withLock { () -> (Proc?, [Proc]) in
            guard let w = waiting.removeValue(forKey: args) else { return (nil, []) }
            let r = Array(waiting.values); waiting = [:]
            return (w, r)
        }
        rest.forEach { $0.drop() }
        return hit?.p.isRunning == true ? hit : nil
    }

    /// Not needed after all (an instant command, or the user let go without a word).
    func clear() {
        let all = lock.withLock { () -> [Proc] in let a = Array(waiting.values); waiting = [:]; return a }
        all.forEach { $0.drop() }
    }
}
