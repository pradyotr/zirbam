import Foundation

/// Checks that a quote really appears in a passage.
///
/// Matching ignores what PDFs and models change without changing the words: letter case, spacing and
/// line breaks, curly vs straight quotes, dash styles, soft hyphens, Unicode composition, and leading or
/// trailing punctuation. A quote with an ellipsis ("…" or "...") matches if every part appears in order.
public enum QuoteVerifier {
    public static func contains(_ passage: String, quote: String) -> Bool {
        let haystack = normalize(passage)
        let parts = splitOnEllipsis(quote).map(normalize).filter { !$0.isEmpty }
        guard !parts.isEmpty else { return false }
        var searchStart = haystack.startIndex
        for part in parts {
            guard let range = haystack.range(of: part, range: searchStart..<haystack.endIndex) else { return false }
            searchStart = range.upperBound
        }
        return true
    }

    private static let replacements: [(String, String)] = [
        ("\u{2018}", "'"), ("\u{2019}", "'"), ("\u{201A}", "'"), ("\u{2032}", "'"),
        ("\u{201C}", "\""), ("\u{201D}", "\""), ("\u{201E}", "\""), ("\u{2033}", "\""),
        ("\u{2010}", "-"), ("\u{2011}", "-"), ("\u{2012}", "-"), ("\u{2013}", "-"), ("\u{2014}", "-"), ("\u{2212}", "-"),
        ("\u{00AD}", ""), ("\u{200B}", ""), ("\u{FEFF}", ""),
        ("ﬀ", "ff"), ("ﬁ", "fi"), ("ﬂ", "fl"), ("ﬃ", "ffi"), ("ﬄ", "ffl"),
    ]

    private static let whitespace = try! NSRegularExpression(pattern: "\\s+")
    private static let edgePunctuation = CharacterSet(charactersIn: "\"'.,;:!?()[]«»-–— ").union(.whitespacesAndNewlines)

    static func normalize(_ text: String) -> String {
        var result = text.precomposedStringWithCanonicalMapping.lowercased()
        for (from, to) in replacements {
            result = result.replacingOccurrences(of: from, with: to)
        }
        result = whitespace.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result),
                                                     withTemplate: " ")
        return result.trimmingCharacters(in: edgePunctuation)
    }

    static func splitOnEllipsis(_ quote: String) -> [String] {
        quote.replacingOccurrences(of: "…", with: "...")
            .components(separatedBy: "...")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
