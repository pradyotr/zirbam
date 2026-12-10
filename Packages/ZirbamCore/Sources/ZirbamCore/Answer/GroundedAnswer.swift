import Foundation

/// A quote from a library passage that supports part of an answer.
public struct AnswerCitation: Equatable, Hashable, Sendable, Identifiable {
    public let passage: Passage
    public let sourceTitle: String
    /// The quoted words. Empty if the model only referred to the passage without quoting.
    public let quote: String
    /// True if `quote` was found word for word in the stored passage text.
    public let verified: Bool

    public var id: String { "\(passage.id)|\(quote)" }

    public init(passage: Passage, sourceTitle: String, quote: String, verified: Bool) {
        self.passage = passage
        self.sourceTitle = sourceTitle
        self.quote = quote
        self.verified = verified
    }
}

/// A piece of answer text and the citations that support it.
public struct AnswerSegment: Equatable, Sendable {
    public var text: String
    public var citations: [AnswerCitation]

    public init(text: String, citations: [AnswerCitation] = []) {
        self.text = text
        self.citations = citations
    }

    /// A sizeable statement with no supporting quote: shown as "not backed by your sources".
    public var isUnsupported: Bool {
        citations.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 80
    }

    /// Has citations, but none of their quotes could be found in the passages.
    public var hasOnlyUnverifiedQuotes: Bool {
        !citations.isEmpty && citations.allSatisfy { !$0.verified }
    }
}

/// An answer built from library passages.
public struct GroundedAnswer: Equatable, Sendable {
    public var segments: [AnswerSegment]

    public init(segments: [AnswerSegment] = []) {
        self.segments = segments
    }

    public var text: String { segments.map(\.text).joined() }

    public var citations: [AnswerCitation] { segments.flatMap(\.citations) }

    /// Distinct passages cited, in order of first citation.
    public var citedPassages: [AnswerCitation] {
        var seen = Set<Int64>()
        return citations.filter { seen.insert($0.passage.id).inserted }
    }
}

/// Builds a `GroundedAnswer` while the answer streams in.
public struct AnswerAssembler {
    public enum Mode: Sendable {
        /// Claude: text blocks + native citations pointing at documents.
        case nativeCitations
        /// Other providers: `[[P3: "quote"]]` markers inside the text.
        case inlineMarkers
    }

    private let mode: Mode
    private let hits: [SearchHit]
    private var segments: [AnswerSegment] = []
    private var raw = ""

    public init(mode: Mode, hits: [SearchHit]) {
        self.mode = mode
        self.hits = hits
    }

    public mutating func consume(_ event: LLMEvent) {
        switch (mode, event) {
        case (.nativeCitations, .blockStart):
            segments.append(AnswerSegment(text: ""))
        case (.nativeCitations, .text(let piece)):
            if segments.isEmpty { segments.append(AnswerSegment(text: "")) }
            segments[segments.count - 1].text += piece
        case (.nativeCitations, .citation(let citation)):
            guard hits.indices.contains(citation.documentIndex) else { return }
            if segments.isEmpty { segments.append(AnswerSegment(text: "")) }
            let hit = hits[citation.documentIndex]
            segments[segments.count - 1].citations.append(AnswerCitation(
                passage: hit.passage, sourceTitle: hit.sourceTitle, quote: citation.citedText,
                verified: QuoteVerifier.contains(hit.passage.text, quote: citation.citedText)))
        case (.inlineMarkers, .text(let piece)):
            raw += piece
        default:
            break
        }
    }

    public var answer: GroundedAnswer {
        switch mode {
        case .nativeCitations:
            return GroundedAnswer(segments: segments.filter { !$0.text.isEmpty || !$0.citations.isEmpty })
        case .inlineMarkers:
            return InlineCitationParser.parse(raw, hits: hits)
        }
    }
}

/// Parses `[[P3: "exact words"]]` citation markers (used with providers that lack native citations).
public enum InlineCitationParser {
    private static let marker = try! NSRegularExpression(
        pattern: "\\[\\[\\s*P(\\d+)\\s*(?::\\s*[\"“](.*?)[\"”]\\s*)?\\]\\]",
        options: [.dotMatchesLineSeparators])

    /// Each marker supports the text before it (since the previous marker). An unfinished marker at the end
    /// (still streaming) is hidden. Markers naming a passage that doesn't exist are dropped.
    public static func parse(_ raw: String, hits: [SearchHit]) -> GroundedAnswer {
        var text = raw
        if let open = text.range(of: "[[", options: .backwards), text.range(of: "]]", range: open.upperBound..<text.endIndex) == nil {
            text = String(text[..<open.lowerBound])
        }
        if text.hasSuffix("[") { text.removeLast() }
        let ns = text as NSString
        var segments: [AnswerSegment] = []
        var location = 0
        for match in marker.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let before = ns.substring(with: NSRange(location: location, length: match.range.location - location))
            location = match.range.location + match.range.length
            let number = Int(ns.substring(with: match.range(at: 1))) ?? 0
            let quote = match.range(at: 2).location == NSNotFound ? "" : ns.substring(with: match.range(at: 2))
            if !before.isEmpty || segments.isEmpty {
                segments.append(AnswerSegment(text: before))
            }
            guard hits.indices.contains(number - 1) else { continue }
            let hit = hits[number - 1]
            let verified = quote.isEmpty ? false : QuoteVerifier.contains(hit.passage.text, quote: quote)
            segments[segments.count - 1].citations.append(AnswerCitation(
                passage: hit.passage, sourceTitle: hit.sourceTitle, quote: quote, verified: verified))
        }
        let rest = ns.substring(from: location)
        if !rest.isEmpty { segments.append(AnswerSegment(text: rest)) }
        return GroundedAnswer(segments: segments.filter { !$0.text.isEmpty || !$0.citations.isEmpty })
    }
}
