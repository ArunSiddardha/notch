//
//  AnthropicClient.swift
//  Minimal raw-HTTP client for the Claude Messages API (no official Swift SDK).
//  Calls api.anthropic.com directly with the user's own key: nothing goes
//  through our servers.
//

import Foundation

typealias JSON = [String: Any]

struct AnthropicError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct AnthropicClient {
    let apiKey: String
    let model: String
    let effort: String

    func send(system: String, messages: [JSON], tools: [JSON]) async throws -> JSON {
        var body: JSON = [
            "model": model,
            "max_tokens": 16000,
            "system": system,
            "messages": messages,
            "tools": tools,
            "tool_choice": ["type": "auto"],
            "output_config": ["effort": effort],
        ]
        // Server-side fallback on safety refusals (Claude API only).
        body["fallbacks"] = "default"

        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard let json = try JSONSerialization.jsonObject(with: data) as? JSON else {
            throw AnthropicError(message: "Bad response (HTTP \(status))")
        }
        if status != 200 {
            let err = (json["error"] as? JSON)?["message"] as? String ?? "HTTP \(status)"
            throw AnthropicError(message: err)
        }
        return json
    }
}
