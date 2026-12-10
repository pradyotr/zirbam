import XCTest
@testable import ZirbamCore

/// Fixture passages are made up (the repo is public).
private func hit(_ id: Int64, _ text: String, title: String = "Festival notes", page: Int = 4, chapter: String? = nil) -> SearchHit {
    SearchHit(passage: Passage(id: id, sourceID: 1, ordinal: Int(id), pageStart: page, pageEnd: page,
                               chapter: chapter, verse: nil, text: text),
              sourceTitle: title, score: 1)
}

private let herath = hit(10, "Herath is the name used for the night of Shiva in the valley. It falls in Phalguna.", chapter: "Book I")
private let walnuts = hit(11, "Walnuts are soaked in water and kept with the vessels for the days that follow.", page: 5)

final class QuoteVerifierTests: XCTestCase {
    let passage = "Herath is the name used for the “night of Shiva” in the\nvalley — it falls in Phalguna."

    func testExactAndNormalizedMatches() {
        XCTAssertTrue(QuoteVerifier.contains(passage, quote: "the name used for the"))
        XCTAssertTrue(QuoteVerifier.contains(passage, quote: "HERATH is the   name"))
        XCTAssertTrue(QuoteVerifier.contains(passage, quote: "\"night of Shiva\" in the valley - it falls"))
        XCTAssertTrue(QuoteVerifier.contains(passage, quote: "“Herath is the name.”"))
    }

    func testEllipsisPartsInOrder() {
        XCTAssertTrue(QuoteVerifier.contains(passage, quote: "Herath is … falls in Phalguna"))
        XCTAssertTrue(QuoteVerifier.contains(passage, quote: "Herath is ... falls in Phalguna"))
        XCTAssertFalse(QuoteVerifier.contains(passage, quote: "falls in Phalguna … Herath is"))
    }

    func testRejectsFabricatedOrEmpty() {
        XCTAssertFalse(QuoteVerifier.contains(passage, quote: "Herath is celebrated with fireworks"))
        XCTAssertFalse(QuoteVerifier.contains(passage, quote: "  …  "))
    }

    func testDevanagari() {
        XCTAssertTrue(QuoteVerifier.contains("फाल्गुने कृष्णपक्षे शिवरात्रिः ।", quote: "कृष्णपक्षे शिवरात्रिः"))
    }
}

final class InlineCitationParserTests: XCTestCase {
    func testSegmentsAndVerification() {
        let raw = #"It is the night of Shiva. [[P1: "the name used for the night of Shiva"]] Walnuts are soaked. [[P2: "Walnuts are soaked in water"]][[P1: "made-up words"]] That is all."#
        let answer = InlineCitationParser.parse(raw, hits: [herath, walnuts])
        XCTAssertEqual(answer.segments.map(\.text), ["It is the night of Shiva. ", " Walnuts are soaked. ", " That is all."])
        XCTAssertEqual(answer.segments[0].citations.map(\.verified), [true])
        XCTAssertEqual(answer.segments[1].citations.map(\.passage.id), [11, 10])
        XCTAssertEqual(answer.segments[1].citations.map(\.verified), [true, false])
        XCTAssertEqual(answer.citedPassages.map(\.passage.id), [10, 11])
    }

    func testHidesUnfinishedMarkerAndDropsUnknownPassages() {
        let partial = InlineCitationParser.parse(#"Claim one. [[P1: "Herath is the na"#, hits: [herath])
        XCTAssertEqual(partial.text, "Claim one. ")
        XCTAssertEqual(InlineCitationParser.parse("Claim. [", hits: [herath]).text, "Claim. ")
        let unknown = InlineCitationParser.parse(#"Claim. [[P9: "x"]]"#, hits: [herath])
        XCTAssertEqual(unknown.text, "Claim. ")
        XCTAssertTrue(unknown.citations.isEmpty)
    }

    func testReferenceWithoutQuoteIsUnverified() {
        let answer = InlineCitationParser.parse("Claim. [[P1]]", hits: [herath])
        XCTAssertEqual(answer.citations.count, 1)
        XCTAssertEqual(answer.citations[0].quote, "")
        XCTAssertFalse(answer.citations[0].verified)
    }
}

final class AnswerAssemblerTests: XCTestCase {
    func testNativeCitations() {
        var assembler = AnswerAssembler(mode: .nativeCitations, hits: [herath, walnuts])
        for event: LLMEvent in [
            .blockStart, .text("Per your notes, "),
            .blockStart, .citation(LLMCitation(documentIndex: 0, citedText: "Herath is the name used for the night of Shiva in the valley.")),
            .text("Herath is the night of Shiva"),
            .blockStart, .citation(LLMCitation(documentIndex: 5, citedText: "nonexistent document")),
            .text("."),
        ] {
            assembler.consume(event)
        }
        let answer = assembler.answer
        XCTAssertEqual(answer.text, "Per your notes, Herath is the night of Shiva.")
        XCTAssertEqual(answer.segments[1].citations.first?.verified, true)
        XCTAssertEqual(answer.segments[1].citations.first?.sourceTitle, "Festival notes")
        XCTAssertTrue(answer.segments[2].citations.isEmpty)
    }

    func testUnsupportedFlag() {
        XCTAssertTrue(AnswerSegment(text: String(repeating: "A long claim with no source. ", count: 4)).isUnsupported)
        XCTAssertFalse(AnswerSegment(text: "According to your notes, ").isUnsupported)
    }
}

final class QueryExpanderTests: XCTestCase {
    func testParsesJSONVariants() {
        XCTAssertEqual(QueryExpander.parse(#"{"terms": ["Herath", "Shivaratri"]}"#), ["Herath", "Shivaratri"])
        XCTAssertEqual(QueryExpander.parse("Sure:\n```json\n{\"terms\":[\"Herath\"]}\n```"), ["Herath"])
        XCTAssertEqual(QueryExpander.parse(#"["a", "b"]"#), ["a", "b"])
        XCTAssertEqual(QueryExpander.parse("no json here"), [])
    }

    func testTermsMergeKeywordsWithoutDuplicates() {
        let terms = QueryExpander().terms(fromReply: #"{"terms":["Herath","Shivaratri","herath"]}"#,
                                          question: "Why do Kashmiri Pandits call Shivratri Herath?")
        XCTAssertEqual(terms, ["Herath", "Shivaratri", "Kashmiri", "Pandits", "Shivratri"])
    }

    func testKeywordsFallback() {
        XCTAssertEqual(QueryExpander().terms(fromReply: nil, question: "What does the book say about walnuts?"), ["walnuts"])
    }
}

final class ProviderDocumentTests: XCTestCase {
    func testAnthropicDocumentsWithCitations() throws {
        let provider = AnthropicProvider(apiKey: "sk-ant-test-000000000000000000000", http: FakeHTTP([]))
        let request = try provider.makeMessagesRequest(LLMRequest(
            model: "claude-opus-5-5",
            messages: [ChatMessage(role: .user, text: "earlier"), ChatMessage(role: .assistant, text: "reply"),
                       ChatMessage(role: .user, text: "Question: why?")],
            documents: [AnswerEngine.document(herath), AnswerEngine.document(walnuts)]))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages[0]["content"] as? String, "earlier")
        let content = try XCTUnwrap(messages[2]["content"] as? [[String: Any]])
        XCTAssertEqual(content.count, 3)
        XCTAssertEqual(content[0]["type"] as? String, "document")
        XCTAssertEqual(content[0]["title"] as? String, "Festival notes, p. 4")
        XCTAssertEqual(content[0]["context"] as? String, "Section: Book I")
        XCTAssertEqual((content[0]["citations"] as? [String: Any])?["enabled"] as? Bool, true)
        XCTAssertEqual((content[0]["source"] as? [String: Any])?["data"] as? String, herath.passage.text)
        XCTAssertNil(content[1]["context"])
        XCTAssertEqual(content[2]["text"] as? String, "Question: why?")
    }

    func testOpenAIInlinesNumberedPassages() throws {
        let provider = OpenAIProvider(apiKey: "sk-proj-test-00000000000000000000", http: FakeHTTP([]))
        let request = try provider.makeResponsesRequest(LLMRequest(
            model: "gpt-5", messages: [ChatMessage(role: .user, text: "Question: why?")],
            documents: [AnswerEngine.document(herath), AnswerEngine.document(walnuts)]))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        let text = try XCTUnwrap((body["input"] as? [[String: Any]])?.last?["content"] as? String)
        XCTAssertTrue(text.hasPrefix("<passages>\n[P1] Festival notes, p. 4 (Section: Book I)\nHerath is"))
        XCTAssertTrue(text.contains("[P2] Festival notes, p. 5\nWalnuts"))
        XCTAssertTrue(text.hasSuffix("</passages>\n\nQuestion: why?"))
    }

    func testAnthropicCitationDeltaDecoded() throws {
        var decoder = AnthropicStreamDecoder()
        let event = SSEEvent(name: "content_block_delta", data: #"{"type":"content_block_delta","index":1,"delta":{"type":"citations_delta","citation":{"type":"char_location","cited_text":"Herath is","document_index":0,"document_title":"Festival notes, p. 4","start_char_index":0,"end_char_index":9}}}"#)
        XCTAssertEqual(try decoder.consume(event), [.citation(LLMCitation(documentIndex: 0, citedText: "Herath is"))])
    }
}

final class AnswerEngineTests: XCTestCase {
    private func collect(_ stream: AsyncThrowingStream<AnswerUpdate, Error>) async throws -> [AnswerUpdate] {
        var updates: [AnswerUpdate] = []
        for try await update in stream { updates.append(update) }
        return updates
    }

    private static let anthropicExpansion = """
    data: {"type":"message_start","message":{"usage":{"input_tokens":30,"output_tokens":1}}}
    data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}
    data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"{\\"terms\\":[\\"Herath\\",\\"Shivaratri\\"]}"}}
    data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":15}}
    data: {"type":"message_stop"}
    """

    private static let anthropicAnswer = """
    data: {"type":"message_start","message":{"usage":{"input_tokens":900,"output_tokens":1}}}
    data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}
    data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"In your notes, "}}
    data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}
    data: {"type":"content_block_delta","index":1,"delta":{"type":"citations_delta","citation":{"type":"char_location","cited_text":"Herath is the name used for the night of Shiva in the valley.","document_index":0,"document_title":"Festival notes, p. 4","start_char_index":0,"end_char_index":61}}}
    data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Herath is the night of Shiva."}}
    data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":40}}
    data: {"type":"message_stop"}
    """

    private func anthropic(_ http: FakeHTTP) -> AnswerModels {
        AnswerModels(provider: AnthropicProvider(apiKey: "sk-ant-test-000000000000000000000", http: http),
                     answerModel: "claude-opus-5-5", helperModel: "claude-haiku-5-5")
    }

    func testAnthropicEndToEnd() async throws {
        let http = FakeHTTP([.init(body: Self.anthropicExpansion), .init(body: Self.anthropicAnswer)])
        let updates = try await collect(AnswerEngine().run(
            question: "Why is Shivratri called Herath?", models: anthropic(http),
            search: { terms, _ in terms.contains("Herath") ? [herath, walnuts] : [] }))

        XCTAssertEqual(updates.first, .expanding)
        XCTAssertEqual(updates[1], .searching(terms: ["Herath", "Shivaratri", "Shivratri"]))
        XCTAssertEqual(updates[2], .answering(passages: [herath, walnuts]))
        guard case .finished(let outcome) = updates.last, case .answer(let answer) = updates[updates.count - 2] else {
            return XCTFail("bad ending: \(updates.suffix(2))")
        }
        XCTAssertEqual(answer.text, "In your notes, Herath is the night of Shiva.")
        XCTAssertEqual(answer.citations.count, 1)
        XCTAssertTrue(answer.citations[0].verified)
        XCTAssertEqual(answer.citations[0].passage.id, 10)
        XCTAssertEqual(outcome.stop, .finished)
        XCTAssertEqual(outcome.helperUsage, LLMUsage(inputTokens: 30, outputTokens: 15))
        XCTAssertEqual(outcome.answerUsage, LLMUsage(inputTokens: 900, outputTokens: 40))

        XCTAssertEqual(http.body(0)["model"] as? String, "claude-haiku-5-5")
        XCTAssertEqual(http.body(1)["model"] as? String, "claude-opus-5-5")
        XCTAssertEqual(http.body(1)["system"] as? String, Prompts.groundedAnswerNative)
    }

    func testNoPassagesSkipsAnswerModel() async throws {
        let http = FakeHTTP([.init(body: Self.anthropicExpansion)])
        let updates = try await collect(AnswerEngine().run(question: "Anything about comets?", models: anthropic(http),
                                                           search: { _, _ in [] }))
        XCTAssertEqual(updates.last, .finished(AnswerOutcome(stop: .finished, helperUsage: LLMUsage(inputTokens: 30, outputTokens: 15),
                                                              noPassagesFound: true)))
        XCTAssertEqual(http.requests.count, 1)
    }

    func testExpansionFailureFallsBackToKeywords() async throws {
        let http = FakeHTTP([.init(status: 529, body: #"{"type":"error","error":{"type":"overloaded_error","message":"busy"}}"#),
                             .init(body: Self.anthropicAnswer)])
        let updates = try await collect(AnswerEngine().run(question: "Tell me about Herath", models: anthropic(http),
                                                           search: { _, _ in [herath] }))
        XCTAssertEqual(updates[1], .searching(terms: ["Herath"]))
        guard case .finished(let outcome) = updates.last else { return XCTFail() }
        XCTAssertEqual(outcome.stop, .finished)
    }

    func testBadKeyStopsBeforeSearching() async {
        let http = FakeHTTP([.init(status: 401, body: #"{"type":"error","error":{"type":"authentication_error","message":"bad"}}"#)])
        do {
            _ = try await collect(AnswerEngine().run(question: "Herath?", models: anthropic(http), search: { _, _ in [herath] }))
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? LLMError, .invalidKey(.anthropic))
        }
    }

    func testBudgetSelection() {
        var engine = AnswerEngine()
        engine.maxPassages = 2
        engine.maxPassageCharacters = 100
        let long = hit(1, String(repeating: "x", count: 90))
        let short1 = hit(2, "short one")
        let short2 = hit(3, "short two")
        XCTAssertEqual(engine.select([long, short1, short2]).map(\.passage.id), [1, 2])
        engine.maxPassages = 5
        engine.maxPassageCharacters = 20
        XCTAssertEqual(engine.select([long, short1, short2]).map(\.passage.id), [2, 3])
    }

    func testOpenAIEndToEndWithInlineMarkers() async throws {
        let expansion = """
        data: {"type":"response.output_text.delta","delta":"{\\"terms\\":[\\"walnuts\\"]}"}
        data: {"type":"response.completed","response":{"usage":{"input_tokens":20,"output_tokens":8}}}
        """
        let answer = """
        data: {"type":"response.output_text.delta","delta":"Walnuts are soaked. [[P1: \\"Walnuts are soaked"}
        data: {"type":"response.output_text.delta","delta":" in water\\"]]"}
        data: {"type":"response.completed","response":{"usage":{"input_tokens":700,"output_tokens":30}}}
        """
        let http = FakeHTTP([.init(body: expansion), .init(body: answer)])
        let models = AnswerModels(provider: OpenAIProvider(apiKey: "sk-proj-test-00000000000000000000", http: http),
                                  answerModel: "gpt-5", helperModel: "gpt-5-mini")
        let updates = try await collect(AnswerEngine().run(question: "What happens to walnuts?", models: models,
                                                           search: { _, _ in [walnuts] }))
        let answers = updates.compactMap { update -> GroundedAnswer? in
            if case .answer(let a) = update { return a } else { return nil }
        }
        // While the marker is half-streamed, it is hidden.
        XCTAssertEqual(answers.first?.text, "Walnuts are soaked. ")
        XCTAssertTrue(answers.first?.citations.isEmpty ?? false)
        let final = try XCTUnwrap(answers.last)
        XCTAssertEqual(final.citations.map(\.verified), [true])
        XCTAssertEqual(http.body(1)["instructions"] as? String, Prompts.groundedAnswerInline)
    }
}

final class ChatAppModeTests: XCTestCase {
    func testPromptContainsRulesPassagesAndQuestion() {
        let prompt = Prompts.chatAppPrompt(question: "Why Herath?", documents: [AnswerEngine.document(herath)])
        XCTAssertTrue(prompt.hasPrefix(Prompts.groundedAnswerInline))
        XCTAssertTrue(prompt.contains("Do not search the web"))
        XCTAssertTrue(prompt.contains("[P1] Festival notes, p. 4 (Section: Book I)\nHerath is the name"))
        XCTAssertTrue(prompt.hasSuffix("Question: Why Herath?"))
    }

    func testRetrieveWithoutModelUsesKeywords() async throws {
        let result = try await AnswerEngine().retrieveWithoutModel(question: "Why is it called Herath?") { terms, _ in
            terms == ["Herath"] ? [herath] : []
        }
        XCTAssertEqual(result.terms, ["Herath"])
        XCTAssertEqual(result.hits, [herath])
        let none = try await AnswerEngine().retrieveWithoutModel(question: "why is it?") { _, _ in [herath] }
        XCTAssertEqual(none.hits, [])
    }

    func testParsePastedAnswerWithSmartQuotesAndMarkdown() {
        // Copying from a chat app can turn straight quotes curly and keep markdown.
        let pasted = "\n**Herath** is the night of Shiva. [[P1: “the name used for the night of Shiva”]]\n"
        let answer = AnswerEngine.parsePastedAnswer(pasted, hits: [herath])
        XCTAssertEqual(answer.citations.map(\.verified), [true])
        XCTAssertEqual(answer.segments.first?.text, "**Herath** is the night of Shiva. ")
    }
}
