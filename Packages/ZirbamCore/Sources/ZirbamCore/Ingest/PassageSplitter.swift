import Foundation

/// Cuts page texts into passages: the unit that is searched, sent to the LLM and quoted.
///
/// - Paragraphs (blank-line separated) are kept whole where possible and grouped up to `targetLength`.
/// - A paragraph longer than `maxLength` is cut at sentence ends (`.`, `!`, `?`, Devanagari `।` and `॥`),
///   and a sentence longer than `maxLength` at spaces.
/// - A passage may run across pages (`pageStart`...`pageEnd`) but never across chapters.
/// - Whitespace inside a paragraph is collapsed to single spaces; paragraphs are joined with a blank line.
public struct PassageSplitter {
    /// Preferred passage length in characters (~250–300 tokens of English).
    public var targetLength: Int
    /// No passage is longer than this, unless a single word is.
    public var maxLength: Int

    public init(targetLength: Int = 1200, maxLength: Int = 2000) {
        precondition(targetLength > 0 && maxLength >= targetLength)
        self.targetLength = targetLength
        self.maxLength = maxLength
    }

    private struct Piece {
        let page: Int
        let chapter: String?
        let text: String
    }

    public func split(_ pages: [PageText]) -> [PassageDraft] {
        var pieces: [Piece] = []
        for page in pages {
            for paragraph in Self.paragraphs(in: page.text) {
                for part in cut(paragraph) {
                    pieces.append(Piece(page: page.number, chapter: page.chapter, text: part))
                }
            }
        }

        var passages: [PassageDraft] = []
        var current: [Piece] = []
        var currentLength = 0

        func flush() {
            guard let first = current.first, let last = current.last else { return }
            passages.append(PassageDraft(pageStart: first.page, pageEnd: last.page, chapter: first.chapter,
                                         text: current.map(\.text).joined(separator: "\n\n")))
            current = []
            currentLength = 0
        }

        for piece in pieces {
            let addedLength = piece.text.count + (current.isEmpty ? 0 : 2)
            let chapterChanged = !current.isEmpty && current[0].chapter != piece.chapter
            let wouldOverflow = !current.isEmpty && currentLength + addedLength > targetLength
            if chapterChanged || wouldOverflow { flush() }
            currentLength += piece.text.count + (current.isEmpty ? 0 : 2)
            current.append(piece)
        }
        flush()
        return passages
    }

    // MARK: Paragraphs and sentences

    private static let blankLines = try! NSRegularExpression(pattern: "\\n[ \\t]*\\n")
    private static let whitespace = try! NSRegularExpression(pattern: "\\s+")
    private static let sentenceEnd = try! NSRegularExpression(pattern: "(?<=[.!?।॥])\\s+")

    static func paragraphs(in text: String) -> [String] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return splitKeepingText(normalized, on: blankLines)
            .map { collapse($0) }
            .filter { !$0.isEmpty }
    }

    static func collapse(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return whitespace.stringByReplacingMatches(in: text, range: range, withTemplate: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    /// Cuts one paragraph into parts of at most `maxLength`, preferring sentence ends, then spaces.
    private func cut(_ paragraph: String) -> [String] {
        guard paragraph.count > maxLength else { return [paragraph] }
        var parts: [String] = []
        var current = ""
        for sentence in Self.splitKeepingText(paragraph, on: Self.sentenceEnd) {
            for chunk in cutAtSpaces(sentence) {
                if current.isEmpty {
                    current = chunk
                } else if current.count + 1 + chunk.count <= targetLength {
                    current += " " + chunk
                } else {
                    parts.append(current)
                    current = chunk
                }
            }
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    private func cutAtSpaces(_ sentence: String) -> [String] {
        guard sentence.count > maxLength else { return [sentence] }
        var chunks: [String] = []
        var current = ""
        for word in sentence.split(separator: " ") {
            if current.isEmpty {
                current = String(word)
            } else if current.count + 1 + word.count <= targetLength {
                current += " " + word
            } else {
                chunks.append(current)
                current = String(word)
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    /// Splits `text` at every match of `regex`, dropping the matched separators and empty pieces.
    static func splitKeepingText(_ text: String, on regex: NSRegularExpression) -> [String] {
        let ns = text as NSString
        var pieces: [String] = []
        var location = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            pieces.append(ns.substring(with: NSRange(location: location, length: match.range.location - location)))
            location = match.range.location + match.range.length
        }
        pieces.append(ns.substring(from: location))
        return pieces.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}
