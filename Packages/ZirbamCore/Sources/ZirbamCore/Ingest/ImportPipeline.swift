import Foundation

public enum ImportError: Error, Equatable, Sendable, CustomStringConvertible {
    /// No page has extractable text: the PDF is a scan (or images only).
    case noTextLayer(pageCount: Int)
    /// Text was found but produced no passages.
    case empty

    public var description: String {
        switch self {
        case .noTextLayer(let count):
            return "This PDF has no text layer on any of its \(count) pages (it looks scanned). Scanned books need OCR, which comes in a later version."
        case .empty:
            return "No text could be extracted from this file."
        }
    }
}

public struct ImportSummary: Equatable, Sendable {
    public let pageCount: Int
    /// Pages that had (almost) no text: probably scanned pages or images.
    public let pagesWithoutText: [Int]
    public let passageCount: Int

    /// A note for the user, or nil if everything imported cleanly.
    public var note: String? {
        guard !pagesWithoutText.isEmpty else { return nil }
        let shown = pagesWithoutText.prefix(10).map(String.init).joined(separator: ", ")
        let more = pagesWithoutText.count > 10 ? " and \(pagesWithoutText.count - 10) more" : ""
        return "\(pagesWithoutText.count) of \(pageCount) pages had no text (scanned pages or images): \(shown)\(more). They are not searchable yet."
    }
}

/// Raw page texts → cleaned, chapter-labelled passages stored for a source, which is then marked ready.
///
/// Re-running it for the same source replaces its passages, so an interrupted import can simply be restarted.
public struct ImportPipeline {
    public var cleaner = PageCleaner()
    public var chapters = ChapterDetector()
    public var splitter = PassageSplitter()
    /// A page with fewer non-space characters than this counts as having no text.
    public var minimumPageCharacters = 20
    public var batchSize = 200

    public init() {}

    @discardableResult
    public func run(rawPages: [PageText], sourceID: Int64, store: LibraryStore) throws -> ImportSummary {
        let pagesWithoutText = rawPages.filter { page in
            page.text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count < minimumPageCharacters
        }.map(\.number)
        if !rawPages.isEmpty, pagesWithoutText.count == rawPages.count {
            throw ImportError.noTextLayer(pageCount: rawPages.count)
        }

        let passages = splitter.split(chapters.label(cleaner.clean(rawPages)))
        guard !passages.isEmpty else { throw ImportError.empty }

        try store.deletePassages(of: sourceID)
        var start = 0
        while start < passages.count {
            let end = min(start + batchSize, passages.count)
            try store.addPassages(Array(passages[start..<end]), to: sourceID)
            start = end
        }
        let summary = ImportSummary(pageCount: rawPages.count, pagesWithoutText: pagesWithoutText,
                                    passageCount: passages.count)
        try store.finishImport(sourceID: sourceID, pageCount: rawPages.count, note: summary.note)
        return summary
    }
}
