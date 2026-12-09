//
//  ReviewModule.swift
//  Learning that sticks: every saved lesson (an explanation Notch drew) quietly gets 3 multiple-choice questions,
//  written once by the small Haiku model in the background (no tools, no connectors, about a tenth of a cent).
//  A "Review" card on Home asks what's due today; right answers come back later (1 → 3 → 7 → 16 → 35 days),
//  wrong ones come back tomorrow. Nothing is spoken; the card is quiet until something is due.
//

import SwiftUI

struct ReviewQuestion: Codable, Identifiable, Equatable {
    var id = UUID()
    var lessonID: UUID
    var lessonTitle: String
    var question: String
    var options: [String]
    var correct: Int
    var why: String
    var step = 0                       // how many times answered right in a row
    var due = Date()
}

@MainActor
final class ReviewModule: NotchModule {
    let id = "review"
    let title = "Review"
    let symbol = "brain.head.profile"
    @Published private(set) var questions: [ReviewQuestion] = []
    @Published var picked: Int? = nil          // the option the user just chose (shows right/wrong)
    private var madeFor: Set<UUID> = []        // lessons that already have questions
    private var timer: Timer?
    private var makingToday = 0
    private static let intervals: [Double] = [1, 3, 7, 16, 35]

    var due: [ReviewQuestion] { questions.filter { $0.due <= Date() }.sorted { $0.due < $1.due } }
    var livePriority: Int { 0 }
    var compactLeading: AnyView? { nil }
    var compactTrailing: AnyView? { nil }
    var card: AnyView? { AnyView(ReviewCard(module: self)) }
    var quiet: Bool { due.isEmpty }

    var commands: [ModuleCommand] {
        [ModuleCommand(name: "review.start", help: "Quiz the user now on what they learned (opens the Review card on Home). Use for 'quiz me', 'test me on what I learned'.") { [weak self] _ in
            guard let self else { return "" }
            return self.startNow()
         },
         ModuleCommand(name: "review.status", help: "How many review questions are due today and how the learner is doing.") { [weak self] _ in
            guard let self else { return "" }
            let total = self.questions.count, mastered = self.questions.filter { $0.step >= 3 }.count
            return "\(self.due.count) questions due today. \(total) questions from \(self.madeFor.count) lessons; \(mastered) well learned."
         }]
    }

    private static var file: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Notch", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("review.json")
    }

    init() {
        if let d = try? Data(contentsOf: Self.file), let q = try? JSONDecoder().decode([ReviewQuestion].self, from: d) { questions = q }
        madeFor = Set(questions.map(\.lessonID))
        if ProcessInfo.processInfo.environment["NOTCH_CARDS_SNAP"] != nil { seedForSnapshot() }   // design review only
    }

    func start() {
        if AppDelegate.devRun { return }                 // test copies never call Claude or write the user's review file
        let t = Timer(timeInterval: 600, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.makeQuestions() } }
        t.tolerance = 120
        RunLoop.main.add(t, forMode: .common); timer = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in self?.makeQuestions() }
    }

    /// "Quiz me": bring questions forward now. Due ones first; otherwise the least-learned ones; otherwise write some.
    func startNow() -> String {
        picked = nil
        if due.isEmpty {
            let pool = questions.sorted { ($0.step, $0.due) < ($1.step, $1.due) }.prefix(3)
            for q in pool { if let i = questions.firstIndex(where: { $0.id == q.id }) { questions[i].due = Date() } }
            if !pool.isEmpty { save() }
        }
        NotificationCenter.default.post(name: Self.openHome, object: nil)
        if !due.isEmpty { return "\(due.count) questions on Home. Pick an answer for each." }
        guard let lessons = LessonsModule.shared?.lessons, !lessons.isEmpty else {
            return "Nothing to quiz yet. Ask me to explain something; every explanation becomes a lesson you can be quizzed on."
        }
        makingToday = max(0, makingToday - 1)            // an ask from the user doesn't count against the quiet daily limit
        if lessons.contains(where: { !madeFor.contains($0.id) }) { makeQuestions(); return "Writing questions from your latest lesson. They'll be on Home in a few seconds." }
        return "You're up to date: every question is answered. New ones come with your next lesson."
    }
    static let openHome = Notification.Name("notch.openHome")

    // MARK: answering

    func answer(_ q: ReviewQuestion, choice: Int) {
        picked = choice
        guard let i = questions.firstIndex(where: { $0.id == q.id }) else { return }
        if choice == q.correct {
            questions[i].step += 1
            let days = Self.intervals[min(questions[i].step - 1, Self.intervals.count - 1)]
            questions[i].due = Date().addingTimeInterval(days * 86_400)
        } else {
            questions[i].step = 0
            questions[i].due = Date().addingTimeInterval(86_400)
        }
        save()
    }
    func next() { withAnimation(NotchStyle.spring) { picked = nil; objectWillChange.send() } }

    // MARK: making questions (one lesson at a time, at most 6 a day, in the background)

    private func makeQuestions() {
        guard makingToday < 6, let lessons = LessonsModule.shared?.lessons,
              let lesson = lessons.first(where: { !madeFor.contains($0.id) }), let cli = SubscriptionClient.cliPath else { return }
        madeFor.insert(lesson.id); makingToday += 1
        let source = "Lesson title: \(lesson.title)\nQuestion asked: \(lesson.question)\nExplanation: \(lesson.reply)\n\(lesson.answer)"
        Task {
            guard let out = await Self.ask(String(source.prefix(5000)), cli: cli), let qs = out["questions"] as? [[String: Any]] else { return }
            let made: [ReviewQuestion] = qs.prefix(3).compactMap { q in
                guard let text = q["question"] as? String, let opts = q["options"] as? [String], opts.count >= 3,
                      let c = (q["correct"] as? NSNumber)?.intValue, c >= 0, c < opts.count else { return nil }
                // shuffle so the right answer isn't always in the same place (models tend to put it first)
                let kept = Array(opts.prefix(4)); guard c < kept.count else { return nil }
                let order = Array(kept.indices).shuffled()
                return ReviewQuestion(lessonID: lesson.id, lessonTitle: lesson.title, question: text, options: order.map { kept[$0] },
                                      correct: order.firstIndex(of: c)!, why: q["why"] as? String ?? "", due: Date())
            }
            guard !made.isEmpty else { return }
            questions.append(contentsOf: made); save()
        }
    }

    private static let system = """
    You write review questions for a learner. From the lesson below, write 3 multiple-choice questions that test real \
    understanding (why and how), not trivia. Each has 3 or 4 short options (under 60 characters), exactly one correct, \
    plausible wrong options, and a one-sentence "why" that teaches. Plain words, no jargon unless the lesson used it.
    """
    private static let schema = """
    {"type":"object","properties":{"questions":{"type":"array","items":{"type":"object","properties":{
    "question":{"type":"string"},"options":{"type":"array","items":{"type":"string"}},"correct":{"type":"integer"},"why":{"type":"string"}},
    "required":["question","options","correct","why"]}}},"required":["questions"]}
    """

    nonisolated private static func ask(_ input: String, cli: String) async -> [String: Any]? {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: cli)
                p.arguments = ["-p", "--model", "haiku", "--system-prompt", system, "--json-schema", schema,
                               "--output-format", "json", "--tools", "", "--strict-mcp-config", "--setting-sources", "",
                               "--disable-slash-commands", "--no-session-persistence"]
                p.currentDirectoryURL = FileManager.default.temporaryDirectory
                p.qualityOfService = .utility
                let i = Pipe(), o = Pipe()
                p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(returning: nil); return }
                i.fileHandleForWriting.write(Data(input.utf8)); try? i.fileHandleForWriting.close()
                let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: killer)
                let data = o.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit(); killer.cancel()
                let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                if let j, let u = TokenUsage(result: j) {
                    DispatchQueue.main.async { MainActor.assumeIsolated { UsageLog.shared.recordBackground(kind: "learning", title: "Review questions", usage: u) } }
                }
                nonisolated(unsafe) let out = j?["structured_output"] as? [String: Any]
                cont.resume(returning: out)
            }
        }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(questions) { try? d.write(to: Self.file, options: .atomic) }
    }

    /// Dev only: seed one question so the card can be reviewed in snapshots.
    func seedForSnapshot() {
        questions = [ReviewQuestion(lessonID: UUID(), lessonTitle: "How a jet engine works",
                                    question: "Why does a jet engine squeeze the air before burning fuel?",
                                    options: ["So the fuel burns hotter and pushes harder", "To cool the turbine blades", "To make the engine quieter"],
                                    correct: 0, why: "Squeezed air holds more oxygen, so the burn releases more energy and faster exhaust: more thrust.")]
    }
}

private struct ReviewCard: View {
    @ObservedObject var module: ReviewModule
    var body: some View {
        NotchStyle.card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    NotchStyle.heading("brain.head.profile", "Review")
                    Spacer()
                    Text("\(module.due.count) due").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(NotchStyle.secondary)
                }
                if let q = module.due.first {
                    Text(q.lessonTitle).font(.system(size: 11, weight: .medium)).foregroundStyle(NotchStyle.mint).lineLimit(1)
                    Text(q.question).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: 6) {
                        ForEach(Array(q.options.enumerated()), id: \.offset) { i, opt in option(q, i, opt) }
                    }
                    if let p = module.picked {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: p == q.correct ? "checkmark.circle.fill" : "arrow.uturn.backward.circle.fill")
                                .foregroundStyle(p == q.correct ? NotchStyle.mint : NotchStyle.amber)
                            Text((p == q.correct ? "Right. " : "Not quite. ") + q.why).font(.system(size: 12)).foregroundStyle(.white.opacity(0.8))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Button { module.next() } label: {
                            Text("Next").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 14).padding(.vertical, 5).background(Capsule().fill(NotchStyle.accent))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
    private func option(_ q: ReviewQuestion, _ i: Int, _ text: String) -> some View {
        let p = module.picked
        let isRight = i == q.correct, chosen = p == i
        let fill: Color = p == nil ? Color.white.opacity(0.07) : isRight ? NotchStyle.mint.opacity(0.22) : chosen ? Color(nsColor: .systemRed).opacity(0.22) : Color.white.opacity(0.04)
        // a tappable row, not a Button: macOS buttons size their label to its ideal width, which wrapped options early
        return HStack {
                Text(text).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(p == nil || isRight || chosen ? 0.95 : 0.45))
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                if p != nil && isRight { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(NotchStyle.mint) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(fill))
            .contentShape(Rectangle())
            .onTapGesture { if module.picked == nil { module.answer(q, choice: i) } }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if module.picked == nil { module.answer(q, choice: i) } }
    }
}
