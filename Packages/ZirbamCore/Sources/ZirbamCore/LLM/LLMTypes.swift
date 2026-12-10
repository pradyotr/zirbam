import Foundation

/// The LLM services Zirbam can use. The user brings their own API key for each.
public enum ProviderKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case anthropic
    case openai

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .anthropic: return "Claude"
        case .openai: return "ChatGPT (OpenAI)"
        }
    }

    public var companyName: String {
        switch self {
        case .anthropic: return "Anthropic"
        case .openai: return "OpenAI"
        }
    }

    /// Where the user creates an API key.
    public var keyPageURL: URL {
        switch self {
        case .anthropic: return URL(string: "https://platform.claude.com/settings/keys")!
        case .openai: return URL(string: "https://platform.openai.com/api-keys")!
        }
    }

    /// Model used for answers until the user picks another (if the provider lists it).
    public var preferredAnswerModel: String? {
        switch self {
        case .anthropic: return "claude-opus-5-5"
        case .openai: return nil
        }
    }

    /// Cheap model for small helper calls such as query expansion (if the provider lists it).
    public var preferredHelperModel: String? {
        switch self {
        case .anthropic: return "claude-haiku-5-5"
        case .openai: return nil
        }
    }

    /// Trims a pasted key and checks it has the shape of this provider's keys.
    public func normalizedKey(_ raw: String) -> String? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.count >= 20, !key.contains(where: { $0.isWhitespace }) else { return nil }
        switch self {
        case .anthropic: return key.hasPrefix("sk-ant-") ? key : nil
        case .openai: return key.hasPrefix("sk-") && !key.hasPrefix("sk-ant-") ? key : nil
        }
    }

    /// Which provider a pasted key belongs to, judging by its prefix.
    public static func guess(forKey raw: String) -> ProviderKind? {
        allCases.first { $0.normalizedKey(raw) != nil }
    }
}

/// A model the provider offers.
public struct LLMModel: Identifiable, Equatable, Hashable, Codable, Sendable {
    public let id: String
    public let displayName: String
    public let provider: ProviderKind
    public let createdAt: Date?

    public init(id: String, displayName: String, provider: ProviderKind, createdAt: Date? = nil) {
        self.id = id
        self.displayName = displayName
        self.provider = provider
        self.createdAt = createdAt
    }
}

public struct ChatMessage: Equatable, Sendable {
    public enum Role: String, Sendable { case user, assistant }
    public var role: Role
    public var text: String

    public init(role: Role, text: String) {
        self.role = role
        self.text = text
    }
}

/// A source text attached to a request, e.g. a library passage.
public struct LLMDocument: Equatable, Sendable {
    /// Short label, e.g. "Rajatarangini, p. 12".
    public var title: String
    public var text: String
    /// Extra information the model may read but not cite (e.g. the chapter).
    public var context: String?

    public init(title: String, text: String, context: String? = nil) {
        self.title = title
        self.text = text
        self.context = context
    }
}

/// One request to an LLM, independent of provider.
public struct LLMRequest: Equatable, Sendable {
    public var model: String
    public var system: String?
    public var messages: [ChatMessage]
    public var maxTokens: Int
    /// Reasoning effort ("low", "medium", "high"), where the provider supports it.
    public var effort: String?
    /// Documents attached to the last user message. Claude cites them natively (`LLMEvent.citation`);
    /// providers without native citations get them as numbered text in the message.
    public var documents: [LLMDocument]

    public init(model: String, system: String? = nil, messages: [ChatMessage], maxTokens: Int = 16000,
                effort: String? = nil, documents: [LLMDocument] = []) {
        self.model = model
        self.system = system
        self.messages = messages
        self.maxTokens = maxTokens
        self.effort = effort
        self.documents = documents
    }
}

/// A native citation: the model quoted `citedText` from `documents[documentIndex]` of the request.
public struct LLMCitation: Equatable, Sendable {
    public var documentIndex: Int
    public var citedText: String

    public init(documentIndex: Int, citedText: String) {
        self.documentIndex = documentIndex
        self.citedText = citedText
    }
}

public struct LLMUsage: Equatable, Sendable {
    public var inputTokens: Int
    public var outputTokens: Int
    public var cachedInputTokens: Int

    public init(inputTokens: Int = 0, outputTokens: Int = 0, cachedInputTokens: Int = 0) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cachedInputTokens = cachedInputTokens
    }
}

public enum StopReason: Equatable, Sendable {
    /// The model finished its answer.
    case finished
    /// The answer was cut off at the token limit.
    case maxTokens
    /// The provider's safety system declined the request.
    case refusal
    case other(String)
}

/// What a streaming answer produces, in order: text pieces (grouped into blocks), citations, then `finished`.
public enum LLMEvent: Equatable, Sendable {
    /// A new text block starts. With native citations, each cited claim is its own block.
    case blockStart
    case text(String)
    /// A citation for the current text block.
    case citation(LLMCitation)
    case finished(StopReason, LLMUsage)
}

public enum LLMError: Error, Equatable, Sendable, LocalizedError {
    /// The key is wrong, revoked, or lacks permission.
    case invalidKey(ProviderKind)
    case rateLimited(ProviderKind)
    case overloaded(ProviderKind)
    /// The account has no credit / billing problem.
    case billing(ProviderKind, String)
    case http(ProviderKind, status: Int, message: String)
    case badResponse(ProviderKind, String)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .invalidKey(let p):
            return "\(p.companyName) rejected the API key. Check it was copied completely, or create a new one."
        case .rateLimited(let p):
            return "\(p.companyName) is limiting requests from this key right now. Wait a minute and try again."
        case .overloaded(let p):
            return "\(p.companyName)'s servers are busy. Try again shortly."
        case .billing(let p, let message):
            return "\(p.companyName) billing problem: \(message)"
        case .http(let p, let status, let message):
            return "\(p.companyName) returned an error (\(status)): \(message)"
        case .badResponse(let p, let message):
            return "Unexpected response from \(p.companyName): \(message)"
        case .network(let message):
            return "Network problem: \(message)"
        }
    }
}

/// A provider Zirbam can send requests to.
public protocol LLMProvider: Sendable {
    var kind: ProviderKind { get }
    /// Models available to this key, newest first. Also how a key is validated.
    func listModels() async throws -> [LLMModel]
    /// Streams an answer.
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMEvent, Error>
}

extension LLMProvider {
    /// Runs a request and returns the whole answer.
    public func complete(_ request: LLMRequest) async throws -> (text: String, stop: StopReason, usage: LLMUsage) {
        var text = ""
        var stop = StopReason.other("no end of stream")
        var usage = LLMUsage()
        for try await event in stream(request) {
            switch event {
            case .text(let piece): text += piece
            case .finished(let reason, let finalUsage):
                stop = reason
                usage = finalUsage
            case .blockStart, .citation: break
            }
        }
        return (text, stop, usage)
    }
}

public enum Providers {
    public static func make(_ kind: ProviderKind, apiKey: String, http: HTTPClient) -> LLMProvider {
        switch kind {
        case .anthropic: return AnthropicProvider(apiKey: apiKey, http: http)
        case .openai: return OpenAIProvider(apiKey: apiKey, http: http)
        }
    }
}
