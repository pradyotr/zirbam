import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import ZirbamCore

/// Fake network: returns canned responses and records requests.
final class FakeHTTP: HTTPClient, @unchecked Sendable {
    struct Reply {
        var status = 200
        var body = ""
    }

    private let lock = NSLock()
    private var replies: [Reply]
    private(set) var requests: [URLRequest] = []

    init(_ replies: [Reply]) { self.replies = replies }

    private func next(_ request: URLRequest) -> (Reply, HTTPURLResponse) {
        lock.lock()
        defer { lock.unlock() }
        requests.append(request)
        let reply = replies.isEmpty ? Reply(status: 500, body: "no reply") : replies.removeFirst()
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: [:])!
        return (reply, response)
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (reply, response) = next(request)
        return (Data(reply.body.utf8), response)
    }

    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        let (reply, response) = next(request)
        // Like URLSession's `lines`: blank lines are dropped.
        let lines = reply.body.components(separatedBy: "\n").filter { !$0.isEmpty }
        let stream = AsyncThrowingStream<String, Error> { continuation in
            for line in lines { continuation.yield(line) }
            continuation.finish()
        }
        return (response, stream)
    }

    func body(_ index: Int) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: requests[index].httpBody ?? Data())) as? [String: Any] ?? [:]
    }
}

private func collect(_ stream: AsyncThrowingStream<LLMEvent, Error>) async throws -> [LLMEvent] {
    var events: [LLMEvent] = []
    for try await event in stream { events.append(event) }
    return events
}

final class SSEParserTests: XCTestCase {
    func testEventsWithAndWithoutBlankLines() {
        var parser = SSEParser()
        let lines = [": comment", "event: message_start", "data: {\"a\":1}", "", "data:{\"b\":2}", "event: x", "data: y"]
        let events = lines.compactMap { parser.consume($0) }
        XCTAssertEqual(events, [
            SSEEvent(name: "message_start", data: "{\"a\":1}"),
            SSEEvent(name: nil, data: "{\"b\":2}"),
            SSEEvent(name: "x", data: "y"),
        ])
    }
}

final class ProviderKindTests: XCTestCase {
    func testKeyShapes() {
        let anthropicKey = "sk-ant-api03-" + String(repeating: "a", count: 40)
        let openAIKey = "sk-proj-" + String(repeating: "b", count: 40)
        XCTAssertEqual(ProviderKind.anthropic.normalizedKey("  \(anthropicKey)\n"), anthropicKey)
        XCTAssertNil(ProviderKind.openai.normalizedKey(anthropicKey))
        XCTAssertEqual(ProviderKind.openai.normalizedKey(openAIKey), openAIKey)
        XCTAssertNil(ProviderKind.anthropic.normalizedKey(openAIKey))
        XCTAssertNil(ProviderKind.anthropic.normalizedKey("sk-ant-short"))
        XCTAssertNil(ProviderKind.openai.normalizedKey("sk-proj abc def ghi jkl mno pqr"))
        XCTAssertEqual(ProviderKind.guess(forKey: anthropicKey), .anthropic)
        XCTAssertEqual(ProviderKind.guess(forKey: openAIKey), .openai)
        XCTAssertNil(ProviderKind.guess(forKey: "hello"))
    }
}

final class AnthropicProviderTests: XCTestCase {
    private let key = "sk-ant-test-0000000000000000000000"

    func testMessagesRequestShape() throws {
        let provider = AnthropicProvider(apiKey: key, http: FakeHTTP([]))
        let request = try provider.makeMessagesRequest(LLMRequest(
            model: "claude-opus-5-5", system: "Answer only from sources.",
            messages: [ChatMessage(role: .user, text: "Why Herath?")], maxTokens: 4000, effort: "medium"))
        XCTAssertEqual(request.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), key)
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2026-10-21")
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-beta"), "server-side-fallback-2026-07-01")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "claude-opus-5-5")
        XCTAssertEqual(body["max_tokens"] as? Int, 4000)
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertEqual(body["system"] as? String, "Answer only from sources.")
        XCTAssertEqual(body["fallbacks"] as? String, "default")
        XCTAssertEqual((body["output_config"] as? [String: Any])?["effort"] as? String, "medium")
        XCTAssertNil(body["temperature"]) // removed in API version 2026-10-21
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.first?["role"] as? String, "user")
        XCTAssertEqual(messages.first?["content"] as? String, "Why Herath?")
    }

    func testNoFallbacksForModelsWithoutThem() throws {
        let provider = AnthropicProvider(apiKey: key, http: FakeHTTP([]))
        let request = try provider.makeMessagesRequest(LLMRequest(model: "claude-haiku-5-5", messages: []))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        XCTAssertNil(body["fallbacks"])
        XCTAssertNil(request.value(forHTTPHeaderField: "anthropic-beta"))
    }

    func testStreamsTextAndUsage() async throws {
        let sse = """
        event: message_start
        data: {"type":"message_start","message":{"id":"msg_1","usage":{"input_tokens":120,"output_tokens":1,"cache_read_input_tokens":100}}}

        event: content_block_start
        data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

        event: ping
        data: {"type":"ping"}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hara"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"ratri"}}

        event: message_delta
        data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":12}}

        event: message_stop
        data: {"type":"message_stop"}
        """
        let provider = AnthropicProvider(apiKey: key, http: FakeHTTP([.init(body: sse)]))
        let events = try await collect(provider.stream(LLMRequest(model: "claude-opus-5-5", messages: [])))
        XCTAssertEqual(events, [
            .blockStart, .text("Hara"), .text("ratri"),
            .finished(.finished, LLMUsage(inputTokens: 120, outputTokens: 12, cachedInputTokens: 100)),
        ])
    }

    func testRefusalStopReason() async throws {
        let sse = """
        data: {"type":"message_delta","delta":{"stop_reason":"refusal"},"usage":{"output_tokens":0}}
        data: {"type":"message_stop"}
        """
        let provider = AnthropicProvider(apiKey: key, http: FakeHTTP([.init(body: sse)]))
        let events = try await collect(provider.stream(LLMRequest(model: "claude-opus-5-5", messages: [])))
        XCTAssertEqual(events.last, .finished(.refusal, LLMUsage()))
    }

    func testStreamErrorsMapped() async throws {
        let cases: [(FakeHTTP.Reply, LLMError)] = [
            (.init(status: 401, body: #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#), .invalidKey(.anthropic)),
            (.init(status: 429, body: #"{"type":"error","error":{"type":"rate_limit_error","message":"slow down"}}"#), .rateLimited(.anthropic)),
            (.init(status: 529, body: #"{"type":"error","error":{"type":"overloaded_error","message":"busy"}}"#), .overloaded(.anthropic)),
            (.init(status: 400, body: #"{"type":"error","error":{"type":"invalid_request_error","message":"Your credit balance is too low"}}"#),
             .billing(.anthropic, "Your credit balance is too low")),
            (.init(status: 200, body: #"data: {"type":"error","error":{"type":"overloaded_error","message":"busy"}}"#), .overloaded(.anthropic)),
            (.init(status: 200, body: #"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"cut"}}"#),
             .network("The answer stream ended early.")),
        ]
        for (reply, expected) in cases {
            let provider = AnthropicProvider(apiKey: key, http: FakeHTTP([reply]))
            do {
                _ = try await collect(provider.stream(LLMRequest(model: "claude-opus-5-5", messages: [])))
                XCTFail("expected \(expected)")
            } catch {
                XCTAssertEqual(error as? LLMError, expected)
            }
        }
    }

    func testListModelsPaginates() async throws {
        let page1 = #"{"data":[{"id":"claude-opus-5-5","display_name":"Claude Opus 5.5","created_at":"2026-09-01T00:00:00Z","type":"model"}],"has_more":true,"last_id":"claude-opus-5-5"}"#
        let page2 = #"{"data":[{"id":"claude-haiku-5-5","display_name":"Claude Haiku 5.5","type":"model"}],"has_more":false}"#
        let http = FakeHTTP([.init(body: page1), .init(body: page2)])
        let models = try await AnthropicProvider(apiKey: key, http: http).listModels()
        XCTAssertEqual(models.map(\.id), ["claude-opus-5-5", "claude-haiku-5-5"])
        XCTAssertEqual(models.first?.displayName, "Claude Opus 5.5")
        XCTAssertNotNil(models.first?.createdAt)
        XCTAssertEqual(http.requests[1].url?.query?.contains("after_id=claude-opus-5-5"), true)
    }

    func testListModelsBadKey() async {
        let http = FakeHTTP([.init(status: 401, body: #"{"type":"error","error":{"type":"authentication_error","message":"invalid"}}"#)])
        do {
            _ = try await AnthropicProvider(apiKey: key, http: http).listModels()
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? LLMError, .invalidKey(.anthropic))
        }
    }
}

final class OpenAIProviderTests: XCTestCase {
    private let key = "sk-proj-test-00000000000000000000000"

    func testResponsesRequestShape() throws {
        let provider = OpenAIProvider(apiKey: key, http: FakeHTTP([]))
        let request = try provider.makeResponsesRequest(LLMRequest(
            model: "gpt-5", system: "Answer only from sources.", messages: [ChatMessage(role: .user, text: "Why?")],
            maxTokens: 2000, effort: "low"))
        XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/responses")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(key)")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        XCTAssertEqual(body["instructions"] as? String, "Answer only from sources.")
        XCTAssertEqual(body["max_output_tokens"] as? Int, 2000)
        XCTAssertEqual(body["store"] as? Bool, false)
        XCTAssertEqual((body["reasoning"] as? [String: Any])?["effort"] as? String, "low")
        XCTAssertEqual((body["input"] as? [[String: Any]])?.first?["content"] as? String, "Why?")

        let nonReasoning = try provider.makeResponsesRequest(LLMRequest(model: "gpt-4.1", messages: [], effort: "low"))
        let body2 = try XCTUnwrap(JSONSerialization.jsonObject(with: nonReasoning.httpBody!) as? [String: Any])
        XCTAssertNil(body2["reasoning"])
    }

    func testStreamsText() async throws {
        let sse = """
        event: response.created
        data: {"type":"response.created","response":{"id":"resp_1"}}

        event: response.output_text.delta
        data: {"type":"response.output_text.delta","delta":"Hara"}

        event: response.output_text.delta
        data: {"type":"response.output_text.delta","delta":"ratri"}

        event: response.completed
        data: {"type":"response.completed","response":{"status":"completed","usage":{"input_tokens":50,"output_tokens":7,"input_tokens_details":{"cached_tokens":10}}}}
        """
        let provider = OpenAIProvider(apiKey: key, http: FakeHTTP([.init(body: sse)]))
        let events = try await collect(provider.stream(LLMRequest(model: "gpt-5", messages: [])))
        XCTAssertEqual(events, [.text("Hara"), .text("ratri"),
                                .finished(.finished, LLMUsage(inputTokens: 50, outputTokens: 7, cachedInputTokens: 10))])
    }

    func testIncompleteMaxTokens() async throws {
        let sse = #"data: {"type":"response.incomplete","response":{"incomplete_details":{"reason":"max_output_tokens"},"usage":{"input_tokens":5,"output_tokens":9}}}"#
        let provider = OpenAIProvider(apiKey: key, http: FakeHTTP([.init(body: sse)]))
        let events = try await collect(provider.stream(LLMRequest(model: "gpt-5", messages: [])))
        XCTAssertEqual(events, [.finished(.maxTokens, LLMUsage(inputTokens: 5, outputTokens: 9))])
    }

    func testErrorsMapped() async throws {
        let cases: [(FakeHTTP.Reply, LLMError)] = [
            (.init(status: 401, body: #"{"error":{"message":"Incorrect API key","code":"invalid_api_key"}}"#), .invalidKey(.openai)),
            (.init(status: 429, body: #"{"error":{"message":"quota","code":"insufficient_quota"}}"#), .billing(.openai, "quota")),
            (.init(status: 429, body: #"{"error":{"message":"slow","code":"rate_limit_exceeded"}}"#), .rateLimited(.openai)),
            (.init(status: 200, body: #"data: {"type":"response.failed","response":{"error":{"message":"server broke"}}}"#),
             .http(.openai, status: 0, message: "server broke")),
        ]
        for (reply, expected) in cases {
            do {
                _ = try await collect(OpenAIProvider(apiKey: key, http: FakeHTTP([reply])).stream(LLMRequest(model: "gpt-5", messages: [])))
                XCTFail("expected \(expected)")
            } catch {
                XCTAssertEqual(error as? LLMError, expected)
            }
        }
    }

    func testListModelsFiltersAndSorts() async throws {
        let body = #"{"object":"list","data":[{"id":"gpt-4.1","created":100},{"id":"text-embedding-3-small","created":300},{"id":"gpt-5","created":200},{"id":"o3","created":150},{"id":"whisper-1","created":50},{"id":"gpt-4o-realtime-preview","created":400},{"id":"omni-moderation-latest","created":500}]}"#
        let models = try await OpenAIProvider(apiKey: key, http: FakeHTTP([.init(body: body)])).listModels()
        XCTAssertEqual(models.map(\.id), ["gpt-5", "o3", "gpt-4.1"])
    }

    func testCompleteHelperJoinsText() async throws {
        let sse = """
        data: {"type":"response.output_text.delta","delta":"a"}
        data: {"type":"response.output_text.delta","delta":"b"}
        data: {"type":"response.completed","response":{"usage":{"input_tokens":1,"output_tokens":2}}}
        """
        let result = try await OpenAIProvider(apiKey: key, http: FakeHTTP([.init(body: sse)]))
            .complete(LLMRequest(model: "gpt-5", messages: []))
        XCTAssertEqual(result.text, "ab")
        XCTAssertEqual(result.stop, .finished)
        XCTAssertEqual(result.usage.outputTokens, 2)
    }
}

final class ModelChoiceTests: XCTestCase {
    private func models(_ ids: [String], _ kind: ProviderKind) -> [LLMModel] {
        ids.map { LLMModel(id: $0, displayName: $0, provider: kind) }
    }

    func testAnthropicPrefersOpusAndHaiku() {
        let list = models(["claude-fable-5-2", "claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"], .anthropic)
        XCTAssertEqual(ModelChoice.defaultAnswerModel(for: .anthropic, in: list), "claude-opus-5-5")
        XCTAssertEqual(ModelChoice.defaultHelperModel(for: .anthropic, in: list), "claude-haiku-5-5")
    }

    func testAnthropicFallsBackWhenPreferredMissing() {
        let list = models(["claude-sonnet-5-5", "claude-haiku-4-5"], .anthropic)
        XCTAssertEqual(ModelChoice.defaultAnswerModel(for: .anthropic, in: list), "claude-sonnet-5-5")
        XCTAssertEqual(ModelChoice.defaultHelperModel(for: .anthropic, in: list), "claude-haiku-4-5")
    }

    func testOpenAISkipsDatedAndSmallForAnswers() {
        let list = models(["gpt-5-nano", "gpt-5-2026-08-07", "gpt-5-mini", "gpt-5", "gpt-4.1-mini"], .openai)
        XCTAssertEqual(ModelChoice.defaultAnswerModel(for: .openai, in: list), "gpt-5")
        XCTAssertEqual(ModelChoice.defaultHelperModel(for: .openai, in: list), "gpt-5-mini")
    }

    func testKeep() {
        let list = models(["a", "b"], .openai)
        XCTAssertEqual(ModelChoice.keep("b", in: list, else: "a"), "b")
        XCTAssertEqual(ModelChoice.keep("gone", in: list, else: "a"), "a")
        XCTAssertNil(ModelChoice.defaultAnswerModel(for: .openai, in: []))
    }
}
