//
//  SubscriptionClient.swift
//  "Use my Claude subscription": runs the locally installed, logged-in
//  Claude Code CLI (`claude -p`) the same way Hermes does, with the
//  screenshot passed as an image block and a JSON schema for the answer.
//  No API key needed; usage counts against the user's Claude plan.
//

import Foundation

struct SubscriptionAnswer {
    let reply: String
    let ui: JSON            // { elements: [...] } for OverlayController.show
    let steps: [JSON]
    let explanation: String
    let done: Bool
    let remember: String
    let guide: JSON?        // { instruction, x, y, width, height } for walkthroughs
    var visual: JSON? = nil // the explanation's visual (an explainer spec)
    var answer: String = "" // the full written answer (markdown) shown as a card in the chat
    var next: [String] = []   // 2-3 follow-ups shown as pills under the answer
}

enum SubscriptionClient {
    /// The visual slot → an overlay element. kind "diagram" becomes the hand-written, clickable sketch diagram
    /// (stages = boxes in flow order, each with its say; chained in order unless edges are given).
    static func visualElement(_ v: JSON) -> JSON {
        guard v["kind"] as? String == "diagram" else { var e = v; e["type"] = "explainer"; return e }
        // boxes come as stages (visual slot) or nodes (diagram element wording): accept both
        let raw = (v["stages"] as? [JSON]).flatMap { $0.isEmpty ? nil : $0 } ?? (v["nodes"] as? [JSON] ?? [])
        let nodes: [JSON] = raw.compactMap { st in
            let label = (st["label"] as? String) ?? (st["title"] as? String) ?? (st["id"] as? String) ?? ""
            guard !label.isEmpty else { return nil }
            return ["id": (st["id"] as? String) ?? label, "label": label, "detail": st["detail"] as? String ?? "",
                    "say": st["say"] as? String ?? "", "shape": st["shape"] as? String ?? "box"]
        }
        if nodes.isEmpty { var e = v; e["type"] = "explainer"; e["kind"] = "steps"; return e }
        var edges = v["edges"] as? [JSON] ?? []
        if edges.isEmpty, nodes.count > 1 {
            edges = (0..<(nodes.count - 1)).map { ["from": nodes[$0]["id"]!, "to": nodes[$0 + 1]["id"]!] }
        }
        var e: JSON = ["type": "diagram", "title": v["title"] ?? "", "body": v["takeaway"] ?? "", "nodes": nodes, "edges": edges,
                       "look": v["look"] ?? "paper"]
        for k in ["x", "y", "width", "height"] { if let n = v[k] { e[k] = n } }
        return e
    }

    /// A diagram visual still being written → a drawable element with the boxes complete so far, or nil when
    /// there is nothing new (not a diagram, no title yet, fewer than 2 boxes, no new box, or no spoken lines).
    static func streamingDiagram(_ pv: String, after sent: Int) -> JSON? {
        let kind = PartialJSON.completeString(forKey: "kind", in: pv)
        guard kind == "diagram" || (kind == nil && pv.contains("\"nodes\"")),
              let title = PartialJSON.completeString(forKey: "title", in: pv) else { return nil }
        var raw = PartialJSON.completeObjects(inArrayKey: "stages", in: pv)
        if raw.isEmpty { raw = PartialJSON.completeObjects(inArrayKey: "nodes", in: pv) }
        let stages = raw.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? JSON }
        guard stages.count >= 2, stages.count > sent else { return nil }
        var v: JSON = ["kind": "diagram", "title": title, "stages": stages]
        if let look = PartialJSON.completeString(forKey: "look", in: pv) { v["look"] = look }
        // position: only the visual's own top-level numbers (written before the boxes)
        let head = pv.range(of: "\"stages\"").map { String(pv[..<$0.lowerBound]) } ?? pv
        for (k, n) in PartialJSON.peekFields(head) where ["x", "y", "width", "height"].contains(k) { v[k] = n }
        var e = visualElement(v)
        guard e["type"] as? String == "diagram" else { return nil }
        e["_visual"] = true; e["_streaming"] = true
        return e
    }

    static var cliPath: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
                          "\(home)/.claude/local/claude"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static var schema: JSON {
        [
            "type": "object",
            "properties": [
                "reply": ["type": "string", "description": "What you say out loud: the complete answer in plain spoken sentences (1-2 for a fact or command, 3-7 for an explanation, examples, advice or a plan). Say the content itself, never just announce it (not 'Here are some questions')."],
                "job": ["type": "string", "description": "Only when you will act on the Mac (steps): the task's name in 2-4 words, Title case, no punctuation, e.g. 'Play 2048', 'Draft email to Andrew', 'Clock illustration'. Shown in the notch while you work. Omit otherwise."],
                "answer": ["type": "string", "description": "WRITE THIS FIELD LAST, after elements (the drawing must start first). The full WRITTEN answer shown in the chat as a card, for any explanation, how-to, steps, facts, comparison or research (omit only for pure commands and small talk). Markdown: optional '## ' heading lines, numbered steps '1. ', bullets '- ', **bold** key terms, links. Specific and complete like a great expert friend: real names, numbers, dates, fees, documents, where to go, what to click, why it works, the catch most people miss. 60-260 words. Not a repeat of the reply."],
                "visual": ["type": "object", "description": "ONLY when a picture teaches what words and on-screen marks can't (how a system/process works, a cycle, a timeline, A vs B, numbers). Leave it OUT for what's-on-my-screen questions (mark the screen instead), small questions, facts, talk-only follow-ups, and anything already drawn in this chat. Fields: kind (diagram = DEFAULT for how something works / connects / flows: a hand-written sketch, boxes = stages in flow order, each stage with its say, edges optional (from/to = stage labels); loop for cycles, steps for how-to/sequences, compare for A vs B, timeline for time, bars for numbers: seats, votes, prices, shares — stages with label + value + display), WRITE IN THIS ORDER: kind, title, x, y, width, height, then stages (the drawing starts as soon as the first boxes are written), title (the idea), stages (3-6: label 2-4 words, detail 3-7 words, color blue/purple/salmon/green), sides (compare: two {name, points}), center (loop middle), takeaway, look (paper/board/ink), x, y, width, height (empty area beside the subject, ~560x420, screenshot pixels).",
                           "properties": ["kind": ["type": "string", "enum": ["diagram", "loop", "steps", "compare", "timeline", "bars"]],
                                          "nodes": ["type": "array", "description": "diagram only, if you prefer: same as stages (id, label, detail, say)", "items": ["type": "object"]],
                                          "edges": ["type": "array", "items": ["type": "object", "properties": [
                                            "from": ["type": "string"], "to": ["type": "string"], "label": ["type": "string"]], "required": ["from", "to"]]],
                                          "title": ["type": "string"], "center": ["type": "string"], "takeaway": ["type": "string"],
                                          "look": ["type": "string", "enum": ["paper", "board", "ink"]],
                                          "stages": ["type": "array", "items": ["type": "object", "properties": [
                                            "label": ["type": "string"], "detail": ["type": "string"], "when": ["type": "string"],
                                            "say": ["type": "string", "description": "what you say out loud as this part is drawn (one short natural sentence, like a YouTube explainer)"],
                                            "value": ["type": "number", "description": "bars: the number"], "display": ["type": "string", "description": "bars: how to show it, e.g. '543 seats'. steps: a short chip with the REAL figure for that step (cost, time, place), e.g. '₹2,800', '4 working days', 'Hyderabad centre'"],
                                            "icon": ["type": "string", "description": "steps: an SF Symbol name that shows the step (doc.text.fill, camera.fill, calendar.badge.clock, touchid, creditcard.fill, building.columns.fill, checkmark.seal.fill, airplane…)"],
                                            "color": ["type": "string", "enum": ["blue", "purple", "salmon", "green"]]], "required": ["label"]]],
                                          "sides": ["type": "array", "items": ["type": "object", "properties": [
                                            "name": ["type": "string"], "points": ["type": "array", "items": ["type": "string"]]], "required": ["name", "points"]]],
                                          "x": ["type": "number"], "y": ["type": "number"], "width": ["type": "number"], "height": ["type": "number"]],
                           "required": ["kind", "title"]],
                "elements": ["type": "array", "items": Agent.elementSchema,
                             "description": "Marks to draw over the screen, in the order you explain them, each with its say line. When the user asks to explain, walk through, show, teach, or what's on screen: 2-5 marks using the right pens (highlighter for text, circle for a thing, arrow for where to go, sticky for what to keep). Empty only for pure commands or when nothing on screen is relevant."],
                "steps": ["type": "array", "items": Agent.stepSchema,
                          "description": "Actions to take now, in order. Empty unless the user asked you to do something."],
                "explanation": ["type": "string", "description": "One plain sentence for the Allow prompt."],
                "done": ["type": "boolean", "description": "True when nothing is left to do, look at or say. WITH steps: true when those steps alone complete the task the user asked for (open, type, format, send a draft...): Notch runs them and stops, saving a whole check round, so set it whenever the outcome is predictable. If the user also asked to see, read, check or explain something (e.g. 'open Terminal and tell me what's happening'), set false: you'll get a fresh screenshot after the steps and answer then."],
                "guide": [
                    "type": "object",
                    "description": "Walkthrough mode only: the ONE next step for the user to do themselves on the current screen.",
                    "properties": [
                        "instruction": ["type": "string", "description": "Short imperative, e.g. 'Click Export in the File menu'."],
                        "x": ["type": "number", "description": "Centre of the target, screenshot pixels."],
                        "y": ["type": "number"],
                        "width": ["type": "number"], "height": ["type": "number"],
                    ],
                    "required": ["instruction", "x", "y"],
                ],
                "next": ["type": "array", "items": ["type": "string"], "maxItems": 3,
                         "description": "WRITE LAST. 2-3 follow-ups the user would most likely want next, each 2-6 words, phrased as the user would say it and specific to THIS answer (\"Show the Kop in 3D\", \"Compare with Old Trafford\", \"Draft the reply for me\"). Extras only: never something they already asked for that you left out (do that now instead). When your reply has to ask a question, these are its 2-3 answers. Never generic (\"Tell me more\", \"Any questions?\"). Empty for commands, small talk, role-play and while acting."],
                "places": ["type": "array", "items": ["type": "string"], "description": "Trips, sights, restaurants, a route or a day plan: every stop in visiting order as 'Place, Town' (e.g. 'Bekal Fort, Kasaragod'); for a trip of 2+ days prefix each with its day: 'Day 3: Edakkal Caves, Wayanad'. Notch pins them on a map card with the driving route. Empty otherwise."],
                "remember": ["type": "string", "description": "Only when the user asks you to remember something, or states a lasting preference: the fact in one short sentence. Otherwise empty."],
            ],
            "required": ["reply", "elements", "steps", "done"],
        ]
    }

    /// Schema text with the keys in a fixed order (reply first, then drawings), because the model writes
    /// fields in schema order and we stream them: the reply can show before the drawings are finished.
    /// The same text every time (inner keys sorted), so a waiting Claude process matches the question (ClaudeStandby).
    static let orderedSchemaText: String = {
        let props = schema["properties"] as? JSON ?? [:]
        let order = ["reply", "job", "visual", "elements", "places", "answer", "steps", "explanation", "done", "guide", "remember", "next"]
        func enc(_ v: Any) -> String {
            (try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed, .sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
        }
        let body = order.compactMap { k in props[k].map { "\(enc(k)):\(enc($0))" } }.joined(separator: ",")
        return "{\"type\":\"object\",\"properties\":{\(body)},\"required\":\(enc(schema["required"] ?? []))}"
    }()

    /// Ask Claude Code. `onPartial` fires on the main thread while the answer is still being written:
    /// with the reply as soon as it is complete, and with each drawing element as soon as it is complete.
    /// When each model's prompt was last sent (its cache is warm for ~5 minutes after).
    @MainActor private static var lastSent: [String: Date] = [:]
    @MainActor private static var warming: Set<String> = []

    /// The user is about to ask (pressed the talk keys / started typing): if the prompt cache has gone
    /// cold, send a tiny request now so the big prompt is cached by the time they finish speaking.
    /// Saves ~4 s on the first question after a pause.
    @MainActor static func prewarm(model: String, system: String) {
        if let t = lastSent[model], Date().timeIntervalSince(t) < 240 { return }
        guard !warming.contains(model) else { return }
        warming.insert(model)
        let t0 = Date()
        Task { @MainActor in
            _ = try? await ask(model: model, system: system,
                               content: [["type": "text", "text": "(Warm-up ping, not from the user: return an empty reply, no elements, done true.)"]],
                               effort: "low")
            warming.remove(model)
            if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("TIMING prewarm \(model) done in \(String(format: "%.2f", Date().timeIntervalSince(t0)))s") }
        }
    }

    /// The command line for a call; a waiting process is only reused when this matches exactly.
    static func commandLine(model: String, system: String, effort: String?) -> (args: [String], noThinking: Bool) {
        var args = ["-p", "--verbose",
                    "--model", model,
                    "--system-prompt", system,
                    "--json-schema", orderedSchemaText,
                    "--input-format", "stream-json", "--output-format", "stream-json", "--include-partial-messages",
                    "--tools", "", "--strict-mcp-config", "--setting-sources", "",
                    "--disable-slash-commands", "--no-session-persistence"]
        if let effort, ["low", "medium", "high"].contains(effort) { args += ["--effort", effort] }
        // Low effort is for talking: no hidden thinking first (it added 2 s of silence). Harder asks use medium or high.
        return (args, effort == "low" && ProcessInfo.processInfo.environment["NOTCH_KEEP_THINKING"] == nil)
    }

    /// Start Claude now for a question that is about to come (see ClaudeStandby). Sends nothing.
    static func standby(model: String, system: String, effort: String) {
        guard let cli = cliPath else { return }
        let c = commandLine(model: model, system: system, effort: effort)
        ClaudeStandby.shared.prepare(cli: cli, args: c.args, noThinking: c.noThinking)
    }

    @MainActor static func ask(model: String, system: String, content: [JSON], effort: String? = nil,
                               onPartial: (@MainActor (_ reply: String?, _ elements: [JSON]) -> Void)? = nil,
                               onStage: (@MainActor (_ stage: String) -> Void)? = nil,
                               onAnswer: (@MainActor (_ answer: String) -> Void)? = nil,
                               onStep: (@MainActor (_ step: JSON) -> Void)? = nil) async throws -> SubscriptionAnswer {
        guard let cli = cliPath else {
            throw AnthropicError(message: "Claude Code isn't installed or signed in on this Mac.")
        }
        lastSent[model] = Date()
        let line: JSON = ["type": "user", "message": ["role": "user", "content": content]]
        var input = try JSONSerialization.data(withJSONObject: line)
        input.append(0x0A)

        let (args, noThinking) = commandLine(model: model, system: system, effort: effort)
        let ready = ClaudeStandby.shared.take(args: args)
        if let f = ProcessInfo.processInfo.environment["NOTCH_DUMP_CALL"] {      // dev: the exact call, to replay outside the app
            try? JSONSerialization.data(withJSONObject: ["args": args, "input": String(decoding: input, as: UTF8.self),
                                                         "env": ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("NOTCH_") }.map(\.key).sorted()]).write(to: URL(fileURLWithPath: f))
        }

        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let started = Date()
                    let proc: ClaudeStandby.Proc
                    if let ready, ready.send(input) {
                        proc = ready
                        if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("TIMING standby Claude used (waited \(String(format: "%.1f", Date().timeIntervalSince(ready.born)))s)") }
                    } else {
                        proc = ClaudeStandby.Proc(cli: cli, args: args, noThinking: noThinking)
                        try proc.p.run()
                        if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" { print("TIMING spawned in \(String(format: "%.2f", Date().timeIntervalSince(started)))s") }
                        _ = proc.send(input)
                    }
                    let p = proc.p, stdout = proc.stdout, stderr = proc.stderr
                    var pending = Data()
                    var json = ""                 // the structured answer as it streams in
                    var replySent = false
                    var jobSent = false
                    var visualSent = false
                    var visualStagesSent = 0              // diagram boxes already handed over while the visual is written
                    var elDiagramAt = -1, elDiagramSent = 0  // a diagram written in "elements": its index and boxes sent
                    var stepsSent = 0; var elementsSent = 0
                    var pendingGraphicSent = false
                    var replyDraftLen = 0                     // reply streamed so far
                    var answerDraftLen = 0                    // written answer streamed so far
                    var graphicAt = 0, liveSent = 0, liveDone = false   // live graphic feeding
                    var answerSent = false
                    var lastStage = ""
                    var result: JSON?
                    func stage(_ s: String) {
                        guard s != lastStage else { return }
                        lastStage = s
                        DispatchQueue.main.async { MainActor.assumeIsolated { onStage?(s) } }
                    }
                    let log = ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1"
                    var sawFirst = false
                    func mark(_ what: String) { if log { print("TIMING \(what) at \(String(format: "%.2f", Date().timeIntervalSince(started)))s") } }
                    func handle(_ raw: Data) {
                        guard let obj = try? JSONSerialization.jsonObject(with: raw) as? JSON else { return }
                        let t = obj["type"] as? String
                        if !sawFirst { sawFirst = true; mark("cli first output (\(t ?? "?"))") }
                        if t == "stream_event", (obj["event"] as? JSON)?["type"] as? String == "message_start" { mark("api message_start") }
                        if t == "result" {
                            result = obj
                            if log, let u = obj["usage"] as? JSON {
                                print("TIMING result total \(obj["duration_ms"] ?? "?") ms, api \(obj["duration_api_ms"] ?? "?") ms; tokens in \(u["input_tokens"] ?? "?") cache_read \(u["cache_read_input_tokens"] ?? "?") cache_write \(u["cache_creation_input_tokens"] ?? "?") out \(u["output_tokens"] ?? "?")")
                            }
                            return
                        }
                        if ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1", t == "stream_event",
                           let ev = obj["event"] as? JSON, ev["type"] as? String == "content_block_start",
                           let cb = ev["content_block"] as? JSON {
                            print("TIMING block \(cb["type"] as? String ?? "?") at \(String(format: "%.1f", Date().timeIntervalSince(started)))s")
                        }
                        guard t == "stream_event", let ev = obj["event"] as? JSON else { return }
                        if ev["type"] as? String == "content_block_start",
                           let cb = ev["content_block"] as? JSON, cb["type"] as? String == "thinking" { stage("thinking") }
                        guard ev["type"] as? String == "content_block_delta", let d = ev["delta"] as? JSON,
                              d["type"] as? String == "input_json_delta", let part = d["partial_json"] as? String else { return }
                        json += part
                        var reply: String?
                        if !replySent, let r = PartialJSON.completeString(forKey: "reply", in: json) { reply = r; replySent = true; mark("reply ready") }
                        // the reply while it's being written, so the user sees words at once (every few characters)
                        if !replySent, let pr = PartialJSON.partialString(forKey: "reply", in: json), pr.count - replyDraftLen >= 4 {
                            replyDraftLen = pr.count
                            if replyDraftLen == pr.count && pr.count <= 8 { mark("reply first words") }
                            stage("reply:" + pr)
                        }
                        if !jobSent, let j = PartialJSON.completeString(forKey: "job", in: json), !j.isEmpty { jobSent = true; stage("job:" + j) }
                        // the written answer while it's being written (every ~60 characters), so a long answer never lands all at once
                        if !answerSent, PartialJSON.completeString(forKey: "answer", in: json) == nil,
                           let pa = PartialJSON.partialString(forKey: "answer", in: json), pa.count - answerDraftLen >= 60 {
                            if answerDraftLen == 0 { mark("answer first words") }
                            answerDraftLen = pa.count
                            stage("answer:" + pa)
                        }
                        if !answerSent, let w = PartialJSON.completeString(forKey: "answer", in: json), !w.isEmpty {
                            answerSent = true; mark("answer ready")
                            DispatchQueue.main.async { MainActor.assumeIsolated { onAnswer?(w) } }
                        }
                        // The visual streams first (right after the reply): draw it the moment it's complete.
                        var visualEl: JSON?
                        if !visualSent, let vs = PartialJSON.completeObject(forKey: "visual", in: json),
                           var v = try? JSONSerialization.jsonObject(with: Data(vs.utf8)) as? JSON {
                            v = Self.visualElement(v); v["_visual"] = true; visualEl = v; visualSent = true
                        }
                        // A diagram is drawn while it is written: once its title and first two boxes are complete,
                        // then again with each new box (same card; the voice narrates boxes as they arrive).
                        if !visualSent, visualEl == nil, let pv = PartialJSON.partialObject(forKey: "visual", in: json),
                           let v = Self.streamingDiagram(pv, after: visualStagesSent) {
                            visualStagesSent = (v["nodes"] as? [JSON])?.count ?? visualStagesSent
                            if visualStagesSent > 0 { visualEl = v; mark("diagram \(visualStagesSent) boxes") }
                        }
                        if visualSent, visualStagesSent > 0, var v = visualEl { v["_final"] = true; visualEl = v }
                        let objs = PartialJSON.completeObjects(inArrayKey: "elements", in: json)
                        var newEls: [JSON] = visualEl.map { [$0] } ?? []
                        if objs.count > elementsSent {
                            for (k, o) in objs.enumerated().dropFirst(elementsSent) {
                                guard var e = try? JSONSerialization.jsonObject(with: Data(o.utf8)) as? JSON else { continue }
                                // the diagram drawn while written is finished: it completes that card, not a second one
                                if k == elDiagramAt { e["_visual"] = true; e["_final"] = true; e["_element"] = true }
                                newEls.append(e)
                            }
                            if elementsSent == 0 { mark("first element") }
                            elementsSent = objs.count
                        }
                        // A diagram written as one of the elements: draw it box by box too.
                        if elDiagramAt < 0 || elDiagramAt == objs.count, visualStagesSent == 0,
                           let pend = PartialJSON.pendingObject(inArrayKey: "elements", in: json),
                           PartialJSON.completeString(forKey: "type", in: pend) == "diagram",
                           let title = PartialJSON.completeString(forKey: "title", in: pend) {
                            let nodes = PartialJSON.completeObjects(inArrayKey: "nodes", in: pend)
                                .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? JSON }
                            if nodes.count >= 2, nodes.count > elDiagramSent {
                                let head = pend.range(of: "\"nodes\"").map { String(pend[..<$0.lowerBound]) } ?? pend
                                var e: JSON = ["type": "diagram", "title": title, "nodes": nodes, "_visual": true, "_streaming": true]
                                for (k, n) in PartialJSON.peekFields(head) where ["x", "y", "width", "height", "look"].contains(k) { e[k] = n }
                                if let d = PartialJSON.completeString(forKey: "direction", in: head) { e["direction"] = d }
                                elDiagramAt = objs.count; elDiagramSent = nodes.count
                                newEls.append(e); mark("diagram \(nodes.count) boxes (element)")
                            }
                        }
                        // A graphic has started streaming: tell the UI where it goes so a sketching card shows now.
                        if !pendingGraphicSent, let pend = PartialJSON.pendingObject(inArrayKey: "elements", in: json) {
                            var f = PartialJSON.peekFields(pend)
                            if f["type"] as? String == "graphic", pend.contains("\"html\"") {
                                pendingGraphicSent = true
                                graphicAt = objs.count
                                f["_pending"] = true
                                newEls.append(f)
                                mark("graphic started")
                            }
                        }
                        // Live graphic: hand the html written so far to the card, which runs each finished statement.
                        if pendingGraphicSent && !liveDone {
                            if objs.count > graphicAt { liveDone = true }          // complete: Overlay feeds the final text
                            else if let pend = PartialJSON.pendingObject(inArrayKey: "elements", in: json),
                                    let h = PartialJSON.partialString(forKey: "html", in: pend), h.count - liveSent >= 40 {
                                liveSent = h.count
                                let safe = GraphicTemplate.guardReservedIDs(h)
                                DispatchQueue.main.async { MainActor.assumeIsolated { LiveGraphic.shared.update(safe, done: false) } }
                            }
                        }
                        // Steps stream too: each one is handed over the moment it is complete, so Notch can act while the rest is written.
                        if onStep != nil {
                            let sObjs = PartialJSON.completeObjects(inArrayKey: "steps", in: json)
                            if sObjs.count > stepsSent {
                                let fresh = sObjs[stepsSent...].compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? JSON }
                                if stepsSent == 0 { mark("first step") }
                                stepsSent = sObjs.count
                                DispatchQueue.main.async { MainActor.assumeIsolated { for f in fresh { onStep?(f) } } }
                            }
                        }
                        if replySent && json.contains("\"elements\"") && newEls.isEmpty && reply == nil { stage("drawing") }
                        if reply != nil || !newEls.isEmpty {
                            let r = reply, n = newEls
                            DispatchQueue.main.async { MainActor.assumeIsolated { onPartial?(r, n) } }
                        }
                    }
                    let reader = stdout.fileHandleForReading
                    while true {
                        let chunk = reader.availableData
                        if chunk.isEmpty { break }
                        pending.append(chunk)
                        while let nl = pending.firstIndex(of: 0x0A) {
                            let lineData = pending.subdata(in: pending.startIndex..<nl)
                            pending.removeSubrange(pending.startIndex...nl)
                            if !lineData.isEmpty { handle(lineData) }
                        }
                    }
                    if !pending.isEmpty { handle(pending) }
                    let err = stderr.fileHandleForReading.readDataToEndOfFile()
                    p.waitUntilExit()
                    guard let result else {
                        let msg = String(data: err, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                        throw AnthropicError(message: msg?.isEmpty == false ? msg! : "Claude Code returned nothing.")
                    }
                    if result["is_error"] as? Bool == true {
                        throw AnthropicError(message: result["result"] as? String ?? "Claude Code error.")
                    }
                    if let u = TokenUsage(result: result) { DispatchQueue.main.sync { MainActor.assumeIsolated { UsageLog.shared.add(u, model: model) } } }
                    let s = result["structured_output"] as? JSON
                        ?? (result["result"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? JSON }
                        ?? [:]
                    cont.resume(returning: SubscriptionAnswer(
                        reply: s["reply"] as? String ?? (result["result"] as? String ?? ""),
                        ui: ["elements": s["elements"] as? [JSON] ?? [], "places": s["places"] as? [String] ?? []],
                        steps: s["steps"] as? [JSON] ?? [],
                        explanation: s["explanation"] as? String ?? "",
                        done: s["done"] as? Bool ?? true,
                        remember: s["remember"] as? String ?? "",
                        guide: (s["guide"] as? JSON).flatMap { ($0["instruction"] as? String)?.isEmpty == false ? $0 : nil },
                        visual: (s["visual"] as? JSON).flatMap { v in
                            guard v["title"] != nil else { return nil }
                            return Self.visualElement(v)
                        }, answer: s["answer"] as? String ?? "",
                        next: (s["next"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && $0.count <= 48 }.prefix(3).map { $0 }))
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }
}

/// Reads pieces out of JSON that is still being written.
enum PartialJSON {
    /// The value of "key": "..." once its closing quote has arrived.
    static func completeString(forKey key: String, in s: String) -> String? {
        let b = Array(s.utf8)
        guard let k = find(Array("\"\(key)\"".utf8), in: b) else { return nil }
        var i = k + key.utf8.count + 2
        while i < b.count, b[i] == 0x20 || b[i] == 0x3A || b[i] == 0x0A || b[i] == 0x09 { i += 1 }   // spaces and ':'
        guard i < b.count, b[i] == 0x22 else { return nil }
        let start = i
        i += 1
        while i < b.count {
            if b[i] == 0x5C { i += 2; continue }        // backslash escape
            if b[i] == 0x22 {
                let lit = Data(b[start...i])
                return (try? JSONSerialization.jsonObject(with: lit, options: [.fragmentsAllowed])) as? String
            }
            i += 1
        }
        return nil
    }

    /// The complete {...} objects so far inside "key": [ ... ].
    static func completeObjects(inArrayKey key: String, in s: String) -> [String] {
        let b = Array(s.utf8)
        guard let k = find(Array("\"\(key)\"".utf8), in: b) else { return [] }
        var i = k + key.utf8.count + 2
        while i < b.count, b[i] != 0x5B { if b[i] != 0x20 && b[i] != 0x3A && b[i] != 0x0A { return [] }; i += 1 }
        guard i < b.count else { return [] }
        i += 1
        var out: [String] = []
        var depth = 0, inStr = false, start = 0
        while i < b.count {
            let c = b[i]
            if inStr {
                if c == 0x5C { i += 2; continue }
                if c == 0x22 { inStr = false }
            } else if c == 0x22 { inStr = true }
            else if c == 0x7B || c == 0x5B { if depth == 0 && c == 0x7B { start = i }; depth += 1 }
            else if c == 0x7D || c == 0x5D {
                if depth == 0 { break }                 // end of the array
                depth -= 1
                if depth == 0 && c == 0x7D { out.append(String(decoding: b[start...i], as: UTF8.self)) }
            }
            i += 1
        }
        return out
    }

    /// The text of the array element still being written (its "{" has arrived, its "}" not yet).
    static func pendingObject(inArrayKey key: String, in s: String) -> String? {
        let b = Array(s.utf8)
        guard let k = find(Array("\"\(key)\"".utf8), in: b) else { return nil }
        var i = k + key.utf8.count + 2
        while i < b.count, b[i] != 0x5B { if b[i] != 0x20 && b[i] != 0x3A && b[i] != 0x0A { return nil }; i += 1 }
        guard i < b.count else { return nil }
        i += 1
        var depth = 0, inStr = false, start = -1
        while i < b.count {
            let c = b[i]
            if inStr {
                if c == 0x5C { i += 2; continue }
                if c == 0x22 { inStr = false }
            } else if c == 0x22 { inStr = true }
            else if c == 0x7B || c == 0x5B { if depth == 0 && c == 0x7B { start = i }; depth += 1 }
            else if c == 0x7D || c == 0x5D {
                if depth == 0 { return nil }
                depth -= 1
                if depth == 0 { start = -1 }
            }
            i += 1
        }
        return depth > 0 && start >= 0 ? String(decoding: b[start...], as: UTF8.self) : nil
    }

    /// The decoded text of "key": "... written so far (the closing quote need not have arrived).
    static func partialString(forKey key: String, in s: String) -> String? {
        let b = Array(s.utf8)
        guard let k = find(Array("\"\(key)\"".utf8), in: b) else { return nil }
        var i = k + key.utf8.count + 2
        while i < b.count, b[i] == 0x20 || b[i] == 0x3A || b[i] == 0x0A || b[i] == 0x09 { i += 1 }
        guard i < b.count, b[i] == 0x22 else { return nil }
        let start = i
        i += 1
        var safeEnd = i                                   // end of the last complete character
        while i < b.count {
            if b[i] == 0x5C {                             // escape: \\x or \\uXXXX must be complete
                let need = (i + 1 < b.count && b[i + 1] == 0x75) ? 6 : 2
                if i + need > b.count { break }
                i += need; safeEnd = i; continue
            }
            if b[i] == 0x22 { safeEnd = i; break }
            i += 1; safeEnd = i
        }
        // a high surrogate whose low half hasn't arrived would not decode: back off up to one escape
        for cut in [safeEnd, max(start + 1, safeEnd - 6)] {
            var lit = Data(b[start..<cut]); lit.append(0x22)
            if let str = (try? JSONSerialization.jsonObject(with: lit, options: [.fragmentsAllowed])) as? String { return str }
        }
        return nil
    }

    /// Top-level fields of a partly written object (ignores anything inside string values like html).
    static func peekFields(_ partial: String) -> JSON {
        var out: JSON = [:]
        func num(_ k: String) -> Double? {
            guard let r = partial.range(of: "(?<!\\\\)\"\(k)\"\\s*:\\s*(-?[0-9.]+)", options: .regularExpression) else { return nil }
            return Double(partial[r].split(separator: ":").last!.trimmingCharacters(in: .whitespaces))
        }
        func str(_ k: String) -> String? {
            guard let r = partial.range(of: "(?<!\\\\)\"\(k)\"\\s*:\\s*\"([^\"\\\\]*)\"", options: .regularExpression) else { return nil }
            let m = String(partial[r]); guard let q = m.range(of: ":") else { return nil }
            return m[q.upperBound...].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        for k in ["x", "y", "width", "height"] { if let v = num(k) { out[k] = v } }
        for k in ["type", "title", "look"] { if let v = str(k) { out[k] = v } }
        return out
    }

    /// The text of "key": {... written so far (from its "{" to the end of what has arrived).
    static func partialObject(forKey key: String, in s: String) -> String? {
        let b = Array(s.utf8)
        guard let k = find(Array("\"\(key)\"".utf8), in: b) else { return nil }
        var i = k + key.utf8.count + 2
        while i < b.count, b[i] == 0x20 || b[i] == 0x3A || b[i] == 0x0A { i += 1 }
        guard i < b.count, b[i] == 0x7B else { return nil }
        return String(decoding: b[i...], as: UTF8.self)
    }

    /// The complete {...} value of "key": {...} once its closing brace has arrived.
    static func completeObject(forKey key: String, in s: String) -> String? {
        let b = Array(s.utf8)
        guard let k = find(Array("\"\(key)\"".utf8), in: b) else { return nil }
        var i = k + key.utf8.count + 2
        while i < b.count, b[i] == 0x20 || b[i] == 0x3A || b[i] == 0x0A { i += 1 }
        guard i < b.count, b[i] == 0x7B else { return nil }
        let start = i
        var depth = 0, inStr = false
        while i < b.count {
            let c = b[i]
            if inStr { if c == 0x5C { i += 2; continue }; if c == 0x22 { inStr = false } }
            else if c == 0x22 { inStr = true }
            else if c == 0x7B || c == 0x5B { depth += 1 }
            else if c == 0x7D || c == 0x5D { depth -= 1; if depth == 0 { return String(decoding: b[start...i], as: UTF8.self) } }
            i += 1
        }
        return nil
    }

    private static func find(_ needle: [UInt8], in hay: [UInt8]) -> Int? {
        guard needle.count <= hay.count else { return nil }
        var i = 0
        while i <= hay.count - needle.count {
            if hay[i] == needle[0] && Array(hay[i..<(i + needle.count)]) == needle { return i }
            i += 1
        }
        return nil
    }
}
