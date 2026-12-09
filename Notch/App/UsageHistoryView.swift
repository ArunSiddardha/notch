//
//  UsageHistoryView.swift
//  Settings → Usage: what Notch spent, per kind of task, over the last 7 days. A stacked bar per day (answers,
//  agents, learning, and the other background kinds) in Apple's Charts with system colours, then a short table:
//  tokens and the API-equivalent cost per kind, plus how many asks were answered on the Mac with 0 tokens.
//  Read-only: it reads UsageLog's own file (usage.jsonl) and never writes. Our own design.
//

import Charts
import SwiftUI

struct UsageHistoryView: View {
    struct Day: Identifiable { let id = UUID(); let day: Date; let kind: String; let tokens: Int }
    struct Total: Identifiable { var id: String { kind }; let kind: String; var tokens: Int; var cost: Double; var count: Int }

    @State private var days: [Day] = []
    @State private var totals: [Total] = []
    @State private var instant = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if days.isEmpty && instant == 0 {
                Text("Nothing used in the last 7 days.").font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                Chart(days) { d in
                    BarMark(x: .value("Day", d.day, unit: .day), y: .value("Tokens", d.tokens))
                        .foregroundStyle(by: .value("Kind", Self.name(d.kind)))
                }
                .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { if let n = v.as(Int.self) { Text(Self.k(n)) } } } }
                .chartXAxis { AxisMarks(values: .stride(by: .day)) { _ in AxisValueLabel(format: .dateTime.weekday(.abbreviated), centered: true) } }
                .chartXScale(domain: Self.week)                      // always the whole week, so one busy day stays a bar
                .frame(height: 150)
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                    ForEach(totals) { t in
                        GridRow {
                            Text(Self.name(t.kind)).font(.system(size: 12))
                            Text("\(t.count)×").font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                            Text("\(Self.k(t.tokens)) tokens").font(.system(size: 12).monospacedDigit())
                            Text(String(format: "≈$%.2f", t.cost)).font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    if instant > 0 {
                        GridRow {
                            Text("On this Mac").font(.system(size: 12))
                            Text("\(instant)×").font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                            Text("0 tokens").font(.system(size: 12).monospacedDigit())
                            Text("free").font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    }
                }
                Text("Costs are what the same use would cost on the API; on a Claude plan it counts toward the plan's limits instead.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { load() }
    }

    private func load() {
        let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Notch/usage.jsonl")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        let cal = Calendar.current
        let since = cal.startOfDay(for: Date().addingTimeInterval(-6 * 86400))
        let entries = text.split(separator: "\n").suffix(20000)
            .compactMap { try? JSONDecoder().decode(UsageEntry.self, from: Data($0.utf8)) }
            .filter { $0.date >= since }
        var perDay: [String: Day] = [:]
        var tot: [String: Total] = [:]
        var inst = 0
        for e in entries {
            if e.kind == "instant" { inst += 1; continue }
            let d = cal.startOfDay(for: e.date)
            let key = "\(d.timeIntervalSince1970)|\(e.kind)"
            perDay[key] = Day(day: d, kind: e.kind, tokens: (perDay[key]?.tokens ?? 0) + e.usage.total)
            var t = tot[e.kind] ?? Total(kind: e.kind, tokens: 0, cost: 0, count: 0)
            t.tokens += e.usage.total; t.cost += e.usage.cost; t.count += 1
            tot[e.kind] = t
        }
        days = perDay.values.sorted { $0.day < $1.day }
        totals = tot.values.sorted { $0.tokens > $1.tokens }
        instant = inst
    }

    /// From 6 days ago to the end of today.
    static var week: ClosedRange<Date> {
        let cal = Calendar.current, today = cal.startOfDay(for: Date())
        return cal.date(byAdding: .day, value: -6, to: today)!...cal.date(byAdding: .day, value: 1, to: today)!
    }

    static func name(_ kind: String) -> String {
        switch kind {
        case "answer": return "Answers"
        case "agent": return "Agents"
        case "learning": return "Learning"
        default: return kind.prefix(1).uppercased() + kind.dropFirst()
        }
    }
    static func k(_ n: Int) -> String { n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1e6) : n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)" }
}
