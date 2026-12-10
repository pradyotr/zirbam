import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// OpenAI models through the Responses API (raw HTTPS).
public struct OpenAIProvider: LLMProvider {
    public let kind = ProviderKind.openai
    let apiKey: String
    let http: HTTPClient
    let baseURL = URL(string: "https://api.openai.com/v1/")!

    public init(apiKey: String, http: HTTPClient) {
        self.apiKey = apiKey
        self.http = http
    }

    // MARK: Requests

    func makeRequest(path: String, method: String = "GET", body: [String: Any]? = nil) throws -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSON.body(body)
        }
        request.timeoutInterval = 600
        return request
    }

    func makeResponsesRequest(_ llm: LLMRequest) throws -> URLRequest {
        var input: [[String: Any]] = llm.messages.map { ["role": $0.role.rawValue, "content": $0.text] }
        // No native citations: documents become numbered passages ([P1], [P2], …) before the question.
        if !llm.documents.isEmpty, let last = llm.messages.indices.last, llm.messages[last].role == .user {
            input[last] = ["role": "user", "content": Self.inline(llm.documents) + "\n\n" + llm.messages[last].text]
        }
        var body: [String: Any] = [
            "model": llm.model,
            "max_output_tokens": llm.maxTokens,
            "stream": true,
            "store": false,
            "input": input,
        ]
        if let system = llm.system { body["instructions"] = system }
        if let effort = llm.effort, Self.isReasoningModel(llm.model) { body["reasoning"] = ["effort": effort] }
        return try makeRequest(path: "responses", method: "POST", body: body)
    }

    /// Documents as numbered passages. `[P1]` is `documents[0]`.
    static func inline(_ documents: [LLMDocument]) -> String {
        let passages = documents.enumerated().map { index, document in
            var header = "[P\(index + 1)] \(document.title)"
            if let context = document.context { header += " (\(context))" }
            return header + "\n" + document.text
        }
        return "<passages>\n" + passages.joined(separator: "\n\n") + "\n</passages>"
    }

    /// Reasoning-effort settings are only accepted by reasoning models (o-series and GPT-5 family).
    static func isReasoningModel(_ id: String) -> Bool {
        id.hasPrefix("o") || id.hasPrefix("gpt-5")
    }

    // MARK: Models

    public func listModels() async throws -> [LLMModel] {
        let (data, response) = try await send(try makeRequest(path: "models"))
        try Self.check(response, data: data)
        return try Self.parseModels(data)
    }

    /// Words in model ids that mean "not a text chat model".
    static let nonChatMarkers = ["embedding", "tts", "whisper", "dall-e", "image", "audio", "realtime", "transcribe",
                                 "moderation", "search", "instruct", "davinci", "babbage", "computer-use", "codex", "sora"]

    static func isChatModel(_ id: String) -> Bool {
        let lower = id.lowercased()
        let family = lower.hasPrefix("gpt-") || lower.hasPrefix("chatgpt-")
            || (lower.hasPrefix("o") && lower.dropFirst().first?.isNumber == true)
        return family && !nonChatMarkers.contains { lower.contains($0) }
    }

    static func parseModels(_ data: Data) throws -> [LLMModel] {
        guard let object = JSON.object(data), let list = object["data"] as? [[String: Any]] else {
            throw LLMError.badResponse(.openai, "model list")
        }
        return list.compactMap { item -> LLMModel? in
            guard let id = item["id"] as? String, isChatModel(id) else { return nil }
            let created = (item["created"] as? Double).map { Date(timeIntervalSince1970: $0) }
            return LLMModel(id: id, displayName: id, provider: .openai, createdAt: created)
        }
        .sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
    }

    // MARK: Streaming

    public func stream(_ llm: LLMRequest) -> AsyncThrowingStream<LLMEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try makeResponsesRequest(llm)
                    let (response, lines): (HTTPURLResponse, AsyncThrowingStream<String, Error>)
                    do { (response, lines) = try await http.lines(for: request) } catch {
                        throw LLMError.network(error.localizedDescription)
                    }
                    if !(200..<300).contains(response.statusCode) {
                        let body = await lines.joined()
                        throw Self.error(status: response.statusCode, body: Data(body.utf8))
                    }
                    var parser = SSEParser()
                    var decoder = OpenAIStreamDecoder()
                    for try await line in lines {
                        guard let event = parser.consume(line) else { continue }
                        for output in try decoder.consume(event) {
                            continuation.yield(output)
                        }
                        if decoder.isDone { break }
                    }
                    if !decoder.isDone {
                        throw LLMError.network("The answer stream ended early.")
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Errors

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do { return try await http.data(for: request) } catch {
            throw LLMError.network(error.localizedDescription)
        }
    }

    static func check(_ response: HTTPURLResponse, data: Data) throws {
        guard (200..<300).contains(response.statusCode) else { throw error(status: response.statusCode, body: data) }
    }

    static func error(status: Int, body: Data) -> LLMError {
        let error = JSON.object(body)?["error"] as? [String: Any]
        let code = (error?["code"] as? String) ?? (error?["type"] as? String) ?? ""
        let message = error?["message"] as? String ?? String(decoding: body.prefix(300), as: UTF8.self)
        switch (status, code) {
        case (401, _), (403, _), (_, "invalid_api_key"): return .invalidKey(.openai)
        case (429, "insufficient_quota"), (_, "insufficient_quota"): return .billing(.openai, message)
        case (429, _): return .rateLimited(.openai)
        case (503, _), (502, _): return .overloaded(.openai)
        default: return .http(.openai, status: status, message: message)
        }
    }
}

/// Turns Responses API stream events into `LLMEvent`s.
struct OpenAIStreamDecoder {
    private(set) var isDone = false

    mutating func consume(_ event: SSEEvent) throws -> [LLMEvent] {
        guard let object = JSON.object(event.data) else { return [] }
        let type = object["type"] as? String ?? event.name ?? ""
        switch type {
        case "response.output_text.delta":
            guard let delta = object["delta"] as? String, !delta.isEmpty else { return [] }
            return [.text(delta)]
        case "response.completed", "response.incomplete":
            isDone = true
            let response = object["response"] as? [String: Any]
            let stop: StopReason
            if type == "response.completed" {
                stop = .finished
            } else {
                let reason = (response?["incomplete_details"] as? [String: Any])?["reason"] as? String
                stop = reason == "max_output_tokens" ? .maxTokens : (reason == "content_filter" ? .refusal : .other(reason ?? "incomplete"))
            }
            return [.finished(stop, Self.usage(response?["usage"] as? [String: Any]))]
        case "response.refusal.done":
            return []
        case "response.failed":
            let response = object["response"] as? [String: Any]
            let message = (response?["error"] as? [String: Any])?["message"] as? String ?? "The request failed."
            throw LLMError.http(.openai, status: 0, message: message)
        case "error":
            let message = object["message"] as? String
                ?? (object["error"] as? [String: Any])?["message"] as? String ?? "stream error"
            throw LLMError.http(.openai, status: 0, message: message)
        default:
            return []
        }
    }

    static func usage(_ u: [String: Any]?) -> LLMUsage {
        guard let u else { return LLMUsage() }
        let cached = (u["input_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0
        return LLMUsage(inputTokens: u["input_tokens"] as? Int ?? 0, outputTokens: u["output_tokens"] as? Int ?? 0,
                        cachedInputTokens: cached)
    }
}
