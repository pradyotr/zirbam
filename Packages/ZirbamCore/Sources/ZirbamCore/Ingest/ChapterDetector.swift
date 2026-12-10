import Foundation

/// Finds chapter-like headings ("Book II", "CHAPTER 3", "Taraṅga IV", "Adhyāya 12") in cleaned pages and
/// labels every page with the heading in effect.
///
/// A heading is a short paragraph (at most `maxHeadingLength` characters) that starts with one of the
/// heading words followed by a number. When a heading appears mid-page, the page is split in two so the
/// text before it keeps the previous chapter. Pages before the first heading keep their existing chapter.
public struct ChapterDetector {
    public static let maxHeadingLength = 60

    public init() {}

    private static let heading = try! NSRegularExpression(
        pattern: "^(chapter|book|part|canto|section|taranga|taraṅga|tarang|adhyaya|adhyāya|kanda|kāṇḍa|sarga)\\s+([0-9]+|[ivxlcdm]+)\\b",
        options: [.caseInsensitive])

    public func label(_ pages: [PageText]) -> [PageText] {
        var result: [PageText] = []
        var current: String?
        for page in pages {
            let paragraphs = PassageSplitter.paragraphs(in: page.text)
            var buffer: [String] = []
            for paragraph in paragraphs {
                if Self.isHeading(paragraph) {
                    if !buffer.isEmpty {
                        result.append(PageText(number: page.number, text: buffer.joined(separator: "\n\n"),
                                               chapter: current ?? page.chapter))
                        buffer = []
                    }
                    current = paragraph.trimmingCharacters(in: CharacterSet(charactersIn: " .:;,-–—"))
                }
                buffer.append(paragraph)
            }
            if !buffer.isEmpty || paragraphs.isEmpty {
                result.append(PageText(number: page.number, text: buffer.joined(separator: "\n\n"),
                                       chapter: current ?? page.chapter))
            }
        }
        return result
    }

    static func isHeading(_ paragraph: String) -> Bool {
        guard paragraph.count <= maxHeadingLength else { return false }
        let folded = paragraph.precomposedStringWithCanonicalMapping
        return Self.heading.firstMatch(in: folded, range: NSRange(folded.startIndex..., in: folded)) != nil
    }
}
