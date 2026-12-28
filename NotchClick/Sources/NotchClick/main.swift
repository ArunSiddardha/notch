//
//  NotchClick: the optional "faster clicks" helper. A separate small program, started by Notch only when the user has
//  switched the feature on and a click needs it, so Notch itself never loads a model.
//  It runs UI-Venus-1.5-2B (Apache 2.0) with Apple's MLX, all on this Mac. It opens no network connection and writes
//  nothing to disk: Notch sends the picture over stdin and gets a point back.
//
//  In:  one line {"cmd": "click sign in", "bytes": 12345} followed by that many bytes of image
//  Out: one line {"x": 0.512, "y": 0.250, "ms": 700}  (fractions of the picture, from the top left) or {"error": "..."}
//  Ends when stdin closes.
//
import CoreImage
import Foundation
import MLX
import MLXLMCommon
import MLXVLM
import Tokenizers

struct LocalTokenizer: MLXLMCommon.Tokenizer {
    let t: any Tokenizers.Tokenizer
    func encode(text: String, addSpecialTokens: Bool) -> [Int] { t.encode(text: text, addSpecialTokens: addSpecialTokens) }
    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String { t.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens) }
    func convertTokenToId(_ token: String) -> Int? { t.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { t.convertIdToToken(id) }
    var bosToken: String? { t.bosToken }
    var eosToken: String? { t.eosToken }
    var unknownToken: String? { t.unknownToken }
    func applyChatTemplate(messages: [[String: any Sendable]], tools: [[String: any Sendable]]?, additionalContext: [String: any Sendable]?) throws -> [Int] {
        try t.applyChatTemplate(messages: messages, tools: tools, additionalContext: additionalContext)
    }
}
struct LocalTokenizerLoader: TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer { LocalTokenizer(t: try await AutoTokenizer.from(modelFolder: directory)) }
}

func say(_ o: [String: Any]) {
    guard var d = try? JSONSerialization.data(withJSONObject: o) else { return }
    d.append(0x0A); FileHandle.standardOutput.write(d)
}
func readExactly(_ n: Int) -> Data? {
    var d = Data(); while d.count < n { guard let c = try? FileHandle.standardInput.read(upToCount: n - d.count), !c.isEmpty else { return nil }; d.append(c) }
    return d
}
func readHeader() -> [String: Any]? {
    var d = Data()
    while let b = try? FileHandle.standardInput.read(upToCount: 1), !b.isEmpty { if b[0] == 0x0A { return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] }; d.append(b); if d.count > 20_000 { return nil } }
    return nil
}

guard CommandLine.arguments.count > 1 else { say(["error": "no model folder"]); exit(2) }
MLX.GPU.set(cacheLimit: 256 << 20)
do {
    let t0 = Date()
    let model = try await loadModelContainer(from: URL(fileURLWithPath: CommandLine.arguments[1]), using: LocalTokenizerLoader())
    say(["ready": true, "ms": Int(Date().timeIntervalSince(t0) * 1000)])
    while let h = readHeader() {
        guard let cmd = h["cmd"] as? String, let n = h["bytes"] as? Int, n > 0, n < 60_000_000, let img = readExactly(n) else { say(["error": "bad request"]); break }
        guard var ci = CIImage(data: img) else { say(["error": "bad picture"]); continue }
        let t = Date()
        let long = max(ci.extent.width, ci.extent.height)
        if long > 1280 { ci = ci.applyingFilter("CILanczosScaleTransform", parameters: ["inputScale": 1280 / long, "inputAspectRatio": 1]) }
        func reply(_ ask: String, _ max: Int) async throws -> String {
            let input = try await model.prepare(input: UserInput(chat: [.user(ask, images: [.ciImage(ci)])]))
            var text = ""
            for await g in try await model.generate(input: input, parameters: GenerateParameters(maxTokens: max, temperature: 0)) { if let c = g.chunk { text += c } }
            return text
        }
        // Asked only to point, this model points at something even when the thing isn't there (59 of 60 times in our test).
        // So first: is it there at all? Then a question it may also refuse.
        let there = try await reply("Look at the screenshot. Is there something on this screen that matches this request: \"\(cmd)\"? Answer only yes or no.", 4)
        guard there.lowercased().contains("yes") else { say(["absent": true, "ms": Int(Date().timeIntervalSince(t) * 1000)]); continue }
        let text = try await reply("Output the center point of the position corresponding to the following instruction: \n\(cmd). \n\nThe output should just be the coordinates of a point, in the format [x,y]. Additionally, if the target does not exist in the image (the task is infeasible), output [-1,-1].", 40)
        let v = text.matches(of: /-?\d+(?:\.\d+)?/).compactMap { Double(String($0.output)) }
        if v.count >= 2, (0...1000).contains(v[0]), (0...1000).contains(v[1]) {
            say(["x": v[0] / 1000, "y": v[1] / 1000, "ms": Int(Date().timeIntervalSince(t) * 1000)])
        } else { say(["absent": true, "ms": Int(Date().timeIntervalSince(t) * 1000)]) }
    }
} catch { say(["error": "\(error)"]); exit(1) }
