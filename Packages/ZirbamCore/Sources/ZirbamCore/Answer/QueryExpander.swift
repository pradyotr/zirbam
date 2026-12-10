import Foundation

/// Asks the helper model for search terms (spelling variants, transliterations, related names).
/// Never fails: if the model can't be reached or answers badly, the question's own keywords are used.
public struct QueryExpander {
    public var maxTerms = 20

    public init() {}

    public func request(for question: String, model: String) -> LLMRequest {
        LLMRequest(model: model, system: Prompts.queryExpansion,
                   messages: [ChatMessage(role: .user, text: question)], maxTokens: 1500, effort: "low")
    }

    /// Terms from the model's reply, followed by the question's own keywords, without duplicates.
    public func terms(fromReply reply: String?, question: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for term in (reply.map(Self.parse) ?? []) + Self.keywords(in: question) {
            let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 60, seen.insert(trimmed.lowercased()).inserted else { continue }
            result.append(trimmed)
            if result.count == maxTerms { break }
        }
        return result
    }

    /// Reads `{"terms": [...]}` or a bare JSON array, also inside a ```json fence or surrounding prose.
    static func parse(_ reply: String) -> [String] {
        if let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end,
           let object = JSON.object(String(reply[start...end])), let terms = object["terms"] as? [Any] {
            return terms.compactMap { $0 as? String }
        }
        if let start = reply.firstIndex(of: "["), let end = reply.lastIndex(of: "]"), start < end,
           let array = (try? JSONSerialization.jsonObject(with: Data(reply[start...end].utf8))) as? [Any] {
            return array.compactMap { $0 as? String }
        }
        return []
    }

    private static let stopwords: Set<String> = [
        "about", "after", "also", "among", "and", "are", "because", "been", "before", "being", "between", "both",
        "called", "call", "calls", "can", "could", "did", "does", "doing", "done", "during", "each", "explain",
        "for", "from", "give", "have", "how", "into", "its", "know", "made", "make", "many", "mean", "means",
        "more", "most", "much", "name", "named", "only", "other", "over", "said", "same", "says", "should", "some",
        "such", "tell", "than", "that", "the", "their", "them", "then", "there", "these", "they", "this", "those",
        "through", "under", "until", "upon", "very", "was", "were", "what", "when", "where", "which", "while",
        "who", "whom", "whose", "why", "will", "with", "would", "your", "according", "source", "sources", "book",
        "books", "text", "texts", "please", "say", "get", "use", "used", "way", "any", "all", "not", "but",
        "you", "our", "has", "had", "his", "her", "one", "two", "let", "see", "find",
    ]

    /// Words of 3+ letters from the question that aren't common English words.
    public static func keywords(in question: String) -> [String] {
        question
            .components(separatedBy: CharacterSet.alphanumerics.union(.nonBaseCharacters).inverted)
            .filter { $0.count >= 3 && !stopwords.contains($0.lowercased()) }
    }
}
