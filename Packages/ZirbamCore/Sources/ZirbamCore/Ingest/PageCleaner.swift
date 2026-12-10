import Foundation

/// Cleans raw text extracted from PDF pages before it is split into passages.
///
/// 1. Normalizes characters: NFC, ligatures (ﬁ → fi), soft hyphens removed, odd spaces → space.
/// 2. Removes running headers/footers (lines repeated at the top or bottom of many pages) and bare page numbers.
/// 3. Rebuilds paragraphs: PDF text comes as visual lines. A paragraph ends at a blank line, or at a line that
///    ends a sentence and is clearly shorter than the page's typical line.
/// 4. Joins lines: "festi-" + "val" → "festival" (lowercase on both sides); otherwise with a space.
///
/// Output pages hold paragraphs separated by a blank line, which `PassageSplitter` expects.
public struct PageCleaner {
    /// A top/bottom line repeated on at least this share of pages (and at least 3 pages) is a running header/footer.
    public var repeatedLineShare: Double = 0.25
    /// How many non-empty lines at the top and bottom of a page can be headers/footers.
    public var edgeLines = 2

    public init() {}

    public func clean(_ pages: [PageText]) -> [PageText] {
        let lineSets = pages.map { Self.lines(of: Self.normalizeCharacters($0.text)) }
        let repeated = repeatedEdgeLines(lineSets)
        return zip(pages, lineSets).map { page, lines in
            var kept = lines
            removeEdgeLines(from: &kept, repeated: repeated)
            return PageText(number: page.number, text: Self.paragraphs(from: kept).joined(separator: "\n\n"),
                            chapter: page.chapter)
        }
    }

    // MARK: Characters

    private static let replacements: [(String, String)] = [
        ("\r\n", "\n"), ("\r", "\n"), ("\t", " "),
        ("\u{00AD}", ""),                                  // soft hyphen
        ("\u{00A0}", " "), ("\u{2007}", " "), ("\u{202F}", " "), ("\u{2009}", " "), // odd spaces
        ("\u{FEFF}", ""), ("\u{200B}", ""),                // BOM, zero-width space
        ("ﬀ", "ff"), ("ﬁ", "fi"), ("ﬂ", "fl"), ("ﬃ", "ffi"), ("ﬄ", "ffl"), ("ﬅ", "st"), ("ﬆ", "st"),
    ]

    static func normalizeCharacters(_ text: String) -> String {
        var result = text.precomposedStringWithCanonicalMapping
        for (from, to) in replacements {
            result = result.replacingOccurrences(of: from, with: to)
        }
        return result
    }

    static func lines(of text: String) -> [String] {
        text.components(separatedBy: "\n").map { PassageSplitter.collapse($0) }
    }

    // MARK: Headers and footers

    private static let digits = try! NSRegularExpression(pattern: "[0-9]+")
    private static let pageNumber = try! NSRegularExpression(
        pattern: "^[\\[(\\-–—\\s]*([0-9]{1,4}|[ivxlcdm]{1,7})[\\])\\-–—\\s]*$")

    /// A line's identity for repetition counting: case and page numbers ignored.
    static func edgeKey(_ line: String) -> String {
        let lower = line.lowercased()
        return digits.stringByReplacingMatches(in: lower, range: NSRange(lower.startIndex..., in: lower), withTemplate: "#")
    }

    static func isPageNumber(_ line: String) -> Bool {
        pageNumber.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }

    private func edgeIndices(_ lines: [String]) -> [Int] {
        let nonEmpty = lines.indices.filter { !lines[$0].isEmpty }
        return Array(Set(nonEmpty.prefix(edgeLines) + nonEmpty.suffix(edgeLines))).sorted()
    }

    private func repeatedEdgeLines(_ lineSets: [[String]]) -> Set<String> {
        guard lineSets.count >= 3 else { return [] }
        var pageCounts: [String: Int] = [:]
        for lines in lineSets {
            let keys = Set(edgeIndices(lines).map { Self.edgeKey(lines[$0]) })
            for key in keys { pageCounts[key, default: 0] += 1 }
        }
        let threshold = max(3, Int((Double(lineSets.count) * repeatedLineShare).rounded(.up)))
        return Set(pageCounts.filter { $0.value >= threshold }.map(\.key))
    }

    private func removeEdgeLines(from lines: inout [String], repeated: Set<String>) {
        for index in edgeIndices(lines).reversed() {
            let line = lines[index]
            if Self.isPageNumber(line) || repeated.contains(Self.edgeKey(line)) {
                lines.remove(at: index)
            }
        }
    }

    // MARK: Paragraphs

    private static let sentenceEndCharacters: Set<Character> = [".", "!", "?", ":", "\"", "”", "’", ")", "]", "।", "॥"]

    /// Groups visual lines into paragraphs and joins each paragraph's lines.
    static func paragraphs(from lines: [String]) -> [String] {
        let lengths = lines.filter { !$0.isEmpty }.map(\.count).sorted()
        // With few lines the "typical" length means little; then only blank lines end paragraphs.
        let typical = lengths.count >= 5 ? lengths[lengths.count / 2] : Int.max

        var paragraphs: [String] = []
        var current: [String] = []
        func flush() {
            if !current.isEmpty { paragraphs.append(join(current)) }
            current = []
        }
        for line in lines {
            if line.isEmpty { flush(); continue }
            // Chapter headings stay on their own, so ChapterDetector can find them.
            if ChapterDetector.isHeading(line) {
                flush()
                paragraphs.append(line)
                continue
            }
            current.append(line)
            if let last = line.last, sentenceEndCharacters.contains(last),
               typical != Int.max, Double(line.count) < Double(typical) * 0.75 {
                flush()
            }
        }
        flush()
        return paragraphs
    }

    /// Joins the lines of one paragraph, undoing end-of-line hyphenation between lowercase letters.
    static func join(_ lines: [String]) -> String {
        var result = ""
        for line in lines {
            if result.isEmpty {
                result = line
            } else if result.hasSuffix("-"),
                      let beforeHyphen = result.dropLast().last, beforeHyphen.isLowercase,
                      let next = line.first, next.isLowercase {
                result.removeLast()
                result += line
            } else {
                result += " " + line
            }
        }
        return result
    }
}
