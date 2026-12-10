import Foundation

/// Progress of one question through the pipeline.
public enum AnswerUpdate: Equatable, Sendable {
    case expanding
    case searching(terms: [String])
    /// The passages that will be sent to the answer model, best first.
    case answering(passages: [SearchHit])
    /// The answer so far (sent repeatedly while it streams).
    case answer(GroundedAnswer)
    case finished(AnswerOutcome)
}

public struct AnswerOutcome: Equatable, Sendable {
    public var stop: StopReason
    public var helperUsage: LLMUsage
    public var answerUsage: LLMUsage
    /// Nothing in the library matched, so no answer model was called.
    public var noPassagesFound: Bool

    public init(stop: StopReason, helperUsage: LLMUsage = LLMUsage(), answerUsage: LLMUsage = LLMUsage(),
                noPassagesFound: Bool = false) {
        self.stop = stop
        self.helperUsage = helperUsage
        self.answerUsage = answerUsage
        self.noPassagesFound = noPassagesFound
    }
}

/// Which models to use for a question.
public struct AnswerModels: Sendable {
    public var provider: LLMProvider
    public var answerModel: String
    public var helperModel: String

    public init(provider: LLMProvider, answerModel: String, helperModel: String) {
        self.provider = provider
        self.answerModel = answerModel
        self.helperModel = helperModel
    }
}

/// Question → search terms → library passages → grounded, cited answer.
public struct AnswerEngine: Sendable {
    /// Most passages sent to the answer model.
    public var maxPassages = 16
    /// Most characters of passage text sent (~10k tokens of English).
    public var maxPassageCharacters = 40_000
    /// How many search hits to consider.
    public var searchLimit = 40
    public var answerMaxTokens = 8000

    public init() {}

    /// Runs the pipeline. `search(terms, limit)` searches the library (the app routes it through its database actor).
    /// `history` holds earlier turns of the conversation as plain text.
    public func run(question: String, history: [ChatMessage] = [], models: AnswerModels,
                    search: @escaping @Sendable ([String], Int) async throws -> [SearchHit]) -> AsyncThrowingStream<AnswerUpdate, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    // 1. Search terms from the helper model (falls back to the question's keywords).
                    continuation.yield(.expanding)
                    let expander = QueryExpander()
                    var helperUsage = LLMUsage()
                    var reply: String?
                    do {
                        let result = try await models.provider.complete(expander.request(for: question, model: models.helperModel))
                        reply = result.text
                        helperUsage = result.usage
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch let error as LLMError where Self.isFatal(error) {
                        throw error
                    } catch {
                        reply = nil
                    }
                    let terms = expander.terms(fromReply: reply, question: question)
                    try Task.checkCancellation()

                    // 2. Library search.
                    continuation.yield(.searching(terms: terms))
                    let hits = select(try await search(terms, searchLimit))
                    guard !hits.isEmpty else {
                        continuation.yield(.finished(AnswerOutcome(stop: .finished, helperUsage: helperUsage, noPassagesFound: true)))
                        continuation.finish()
                        return
                    }

                    // 3. Grounded answer.
                    continuation.yield(.answering(passages: hits))
                    let native = models.provider.kind == .anthropic
                    let request = LLMRequest(
                        model: models.answerModel,
                        system: native ? Prompts.groundedAnswerNative : Prompts.groundedAnswerInline,
                        messages: history + [ChatMessage(role: .user, text: Prompts.question(question))],
                        maxTokens: answerMaxTokens,
                        effort: native ? "medium" : nil,
                        documents: hits.map(Self.document))
                    var assembler = AnswerAssembler(mode: native ? .nativeCitations : .inlineMarkers, hits: hits)
                    var outcome = AnswerOutcome(stop: .other("no end of stream"), helperUsage: helperUsage)
                    for try await event in models.provider.stream(request) {
                        if case .finished(let stop, let usage) = event {
                            outcome.stop = stop
                            outcome.answerUsage = usage
                        } else {
                            assembler.consume(event)
                            if event != .blockStart { continuation.yield(.answer(assembler.answer)) }
                        }
                    }
                    continuation.yield(.answer(assembler.answer))
                    continuation.yield(.finished(outcome))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The no-API path (answering in a chat app): search with the question's own keywords and pick
    /// passages. Returns the terms used and the passages to put in the prompt (empty if nothing matched).
    public func retrieveWithoutModel(question: String,
                                     search: @Sendable ([String], Int) async throws -> [SearchHit]) async throws -> (terms: [String], hits: [SearchHit]) {
        let terms = QueryExpander().terms(fromReply: nil, question: question)
        guard !terms.isEmpty else { return (terms, []) }
        return (terms, select(try await search(terms, searchLimit)))
    }

    /// Turns an answer pasted back from a chat app into a grounded answer, checking every quote.
    public static func parsePastedAnswer(_ text: String, hits: [SearchHit]) -> GroundedAnswer {
        InlineCitationParser.parse(text.trimmingCharacters(in: .whitespacesAndNewlines), hits: hits)
    }

    /// Errors that would also break the answer call: stop instead of answering from keywords alone.
    static func isFatal(_ error: LLMError) -> Bool {
        switch error {
        case .invalidKey, .billing: return true
        default: return false
        }
    }

    /// Best hits first, within the passage and character budgets.
    func select(_ hits: [SearchHit]) -> [SearchHit] {
        var chosen: [SearchHit] = []
        var characters = 0
        for hit in hits {
            guard chosen.count < maxPassages else { break }
            let length = hit.passage.text.count
            if characters + length > maxPassageCharacters { continue }
            chosen.append(hit)
            characters += length
        }
        return chosen
    }

    public static func document(_ hit: SearchHit) -> LLMDocument {
        LLMDocument(title: "\(hit.sourceTitle), \(hit.passage.pageLabel)", text: hit.passage.text,
                    context: hit.passage.chapter.map { "Section: \($0)" })
    }
}
