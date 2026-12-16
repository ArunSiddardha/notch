//
//  ModelRouter.swift
//  Use the plan wisely: Haiku for quick jobs, Sonnet for most screen help,
//  Opus for hard thinking. Decided locally from the request (no extra call).
//  The user's chosen model in Settings is the ceiling for "hard" work and for
//  redrawing graphics in detail.
//

import Foundation

enum ModelRouter {
    enum Tier: String { case quick, normal, hard }

    static func tier(for request: String, round: Int, hasFiles: Bool) -> Tier {
        let r = request.lowercased()
        let words = r.split(whereSeparator: { $0 == " " || $0 == "\n" }).count
        func has(_ list: [String]) -> Bool { list.contains { r.contains($0) } }
        // whole words: "role-play", "display" and "Kindle" are not "play" or "open"
        let padded = " " + String(r.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "'" ? $0 : " " }) + " "
        func hasWord(_ list: [String]) -> Bool { list.contains { padded.contains(" " + $0.trimmingCharacters(in: .whitespaces) + " ") } }

        // Hard: deep reasoning, code, debugging, careful analysis, long documents.
        if has(["think hard", "carefully", "in depth", "deep dive", "debug", "why is my", "fix the bug", "review this code",
                "refactor", "architecture", "prove", "analyse", "analyze", "compare these", "strategy", "plan my"])
            || hasFiles && words > 12 || words > 60 {
            return .hard
        }
        // Quick: Notch's own commands and one-liners that don't need much thought.
        let explains = has(["what", "why", "how", "explain", "show me", "tell me", "happening", "teach", "guide", "help me",
                            "draw", "where is", "find", "step by step", "line by line", "walk me", "read it", "paper", "?"])
        if round == 0 && words <= 12 && !explains && hasWord(["timer", "timers", "reminder", "remind", "alarm", "play", "pause", "next song", "skip", "volume",
                "mute", "keep awake", "weather", "what time", "date today", "add to home", "hide ", "show ", "put ",
                "turn on", "turn off", "open ", "launch ", "start tracking", "stop tracking", "clipboard", "shelf",
                "battery", "airpods", "remember that", "settings"]) {
            return .quick
        }
        return .normal
    }

    /// (model, effort) for the CLI. `best` is the user's chosen model (opus/sonnet/haiku).
    static func pick(_ t: Tier, best: String, bestEffort: String) -> (String, String) {
        switch t {
        case .quick: return ("haiku", "low")
        case .normal: return ("sonnet", "low")
        case .hard: return (best == "haiku" ? "sonnet" : best, bestEffort == "low" ? "medium" : bestEffort)
        }
    }
}
