import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Claude through the Anthropic Messages API (raw HTTPS; there is no official Swift SDK).
public struct AnthropicProvider: LLMProvider {
    public let kind = ProviderKind.anthropic
    let apiKey: String
    let http: HTTPClient
    let baseURL = URL(string: "https://api.anthropic.com/v1/")!
    static let apiVersion = "2026-10-21"

    /// Models that accept server-side refusal fallbacks: if the model's safety system declines,
    /// the API retries on a fallback model inside the same request instead of stopping.
    static let fallbackModels: Set<String> = [
        "claude-fable-5-2", "claude-fable-5-1", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5",
    ]
    static let fallbackBeta = "server-side-fallback-2026-07-01"

    public init(apiKey: String, http: HTTPClient) {
        self.apiKey = apiKey
        self.http = http
    }

    // MARK: Requests

    func makeRequest(path: String, method: String = "GET", body: [String: Any]? = nil, betas: [String] = []) throws -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        if !betas.isEmpty { request.setValue(betas.joined(separator: ","), forHTTPHeaderField: "anthropic-beta") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "content-type")
            request.httpBody = try JSON.body(body)
        }
        request.timeoutInterval = 600
        return request
    }

    func makeMessagesRequest(_ llm: LLMRequest) throws -> URLRequest {
        var messages: [[String: Any]] = llm.messages.map { ["role": $0.role.rawValue, "content": $0.text] }
        // Documents go before the question in the last user message, each with citations enabled
        // (a request can't mix cited and uncited documents).
        if !llm.documents.isEmpty, let last = llm.messages.indices.last, llm.messages[last].role == .user {
            var content: [[String: Any]] = llm.documents.map { document in
                var block: [String: Any] = [
                    "type": "document",
                    "source": ["type": "text", "media_type": "text/plain", "data": document.text],
                    "title": String(document.title.prefix(250)),
                    "citations": ["enabled": true],
                ]
                if let context = document.context { block["context"] = context }
                return block
            }
            content.append(["type": "text", "text": llm.messages[last].text])
            messages[last] = ["role": "user", "content": content]
        }
        var body: [String: Any] = [
            "model": llm.model,
            "max_tokens": llm.maxTokens,
            "stream": true,
            "messages": messages,
        ]
        if let system = llm.system { body["system"] = system }
        if let effort = llm.effort { body["output_config"] = ["effort": effort] }
        var betas: [String] = []
        if Self.fallbackModels.contains(llm.model) {
            body["fallbacks"] = "default"
            betas.append(Self.fallbackBeta)
        }
        return try makeRequest(path: "messages", method: "POST", body: body, betas: betas)
    }

    // MARK: Models

    public func listModels() async throws -> [LLMModel] {
        var models: [LLMModel] = []
        var afterID: String?
        repeat {
            var request = try makeRequest(path: "models")
            var components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            components.queryItems = [URLQueryItem(name: "limit", value: "100")]
                + (afterID.map { [URLQueryItem(name: "after_id", value: $0)] } ?? [])
            request.url = components.url
            let (data, response) = try await send(request)
            try Self.check(response, data: data)
            let page = try Self.parseModels(data)
            models += page.models
            afterID = page.hasMore ? page.lastID : nil
        } while afterID != nil
        return models
    }

    static func parseModels(_ data: Data) throws -> (models: [LLMModel], hasMore: Bool, lastID: String?) {
        guard let object = JSON.object(data), let list = object["data"] as? [[String: Any]] else {
            throw LLMError.badResponse(.anthropic, "model list")
        }
        let formatter = ISO8601DateFormatter()
        let models = list.compactMap { item -> LLMModel? in
            guard let id = item["id"] as? String else { return nil }
            let created = (item["created_at"] as? String).flatMap { formatter.date(from: $0) }
            return LLMModel(id: id, displayName: item["display_name"] as? String ?? id, provider: .anthropic, createdAt: created)
        }
        return (models, object["has_more"] as? Bool ?? false, object["last_id"] as? String)
    }

    // MARK: Streaming

    public func stream(_ llm: LLMRequest) -> AsyncThrowingStream<LLMEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try makeMessagesRequest(llm)
                    let (response, lines) = try await openLines(request)
                    if !(200..<300).contains(response.statusCode) {
                        let body = await lines.joined()
                        throw Self.error(status: response.statusCode, body: Data(body.utf8))
                    }
                    var parser = SSEParser()
                    var decoder = AnthropicStreamDecoder()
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
        do { return try await http.data(for: request) } catch let error as LLMError { throw error } catch {
            throw LLMError.network(error.localizedDescription)
        }
    }

    private func openLines(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        do { return try await http.lines(for: request) } catch let error as LLMError { throw error } catch {
            throw LLMError.network(error.localizedDescription)
        }
    }

    static func check(_ response: HTTPURLResponse, data: Data) throws {
        guard (200..<300).contains(response.statusCode) else { throw error(status: response.statusCode, body: data) }
    }

    static func error(status: Int, body: Data) -> LLMError {
        let error = JSON.object(body)?["error"] as? [String: Any]
        let type = error?["type"] as? String ?? ""
        let message = error?["message"] as? String ?? String(decoding: body.prefix(300), as: UTF8.self)
        switch (status, type) {
        case (401, _), (403, _), (_, "authentication_error"), (_, "permission_error"): return .invalidKey(.anthropic)
        case (429, _), (_, "rate_limit_error"): return .rateLimited(.anthropic)
        case (529, _), (503, _), (_, "overloaded_error"): return .overloaded(.anthropic)
        case (402, _), (_, "billing_error"): return .billing(.anthropic, message)
        case (400, _) where message.lowercased().contains("credit balance"): return .billing(.anthropic, message)
        default: return .http(.anthropic, status: status, message: message)
        }
    }
}

/// Turns Anthropic stream events into `LLMEvent`s.
struct AnthropicStreamDecoder {
    private(set) var isDone = false
    private var usage = LLMUsage()
    private var stopReason: String?

    mutating func consume(_ event: SSEEvent) throws -> [LLMEvent] {
        guard let object = JSON.object(event.data) else { return [] }
        let type = object["type"] as? String ?? event.name ?? ""
        switch type {
        case "message_start":
            if let message = object["message"] as? [String: Any], let u = message["usage"] as? [String: Any] {
                merge(u)
            }
            return []
        case "content_block_start":
            guard let block = object["content_block"] as? [String: Any], block["type"] as? String == "text" else { return [] }
            let initial = block["text"] as? String ?? ""
            return initial.isEmpty ? [.blockStart] : [.blockStart, .text(initial)]
        case "content_block_delta":
            guard let delta = object["delta"] as? [String: Any] else { return [] }
            switch delta["type"] as? String {
            case "text_delta":
                guard let text = delta["text"] as? String, !text.isEmpty else { return [] }
                return [.text(text)]
            case "citations_delta":
                guard let citation = delta["citation"] as? [String: Any],
                      let index = citation["document_index"] as? Int,
                      let cited = citation["cited_text"] as? String else { return [] }
                return [.citation(LLMCitation(documentIndex: index, citedText: cited))]
            default:
                return []
            }
        case "message_delta":
            if let delta = object["delta"] as? [String: Any], let reason = delta["stop_reason"] as? String {
                stopReason = reason
            }
            if let u = object["usage"] as? [String: Any] { merge(u) }
            return []
        case "message_stop":
            isDone = true
            return [.finished(Self.stop(stopReason), usage)]
        case "error":
            let error = object["error"] as? [String: Any]
            let errorType = error?["type"] as? String ?? ""
            let message = error?["message"] as? String ?? "stream error"
            switch errorType {
            case "overloaded_error": throw LLMError.overloaded(.anthropic)
            case "rate_limit_error": throw LLMError.rateLimited(.anthropic)
            default: throw LLMError.http(.anthropic, status: 0, message: message)
            }
        default:
            // ping, content_block_stop, thinking and fallback blocks: nothing to show.
            return []
        }
    }

    private mutating func merge(_ u: [String: Any]) {
        if let input = u["input_tokens"] as? Int { usage.inputTokens = input }
        if let output = u["output_tokens"] as? Int { usage.outputTokens = output }
        if let cached = u["cache_read_input_tokens"] as? Int { usage.cachedInputTokens = cached }
    }

    static func stop(_ reason: String?) -> StopReason {
        switch reason {
        case "end_turn", "stop_sequence": return .finished
        case "max_tokens": return .maxTokens
        case "refusal": return .refusal
        case let other?: return .other(other)
        case nil: return .other("unknown")
        }
    }
}
