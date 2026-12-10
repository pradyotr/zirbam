import Foundation
import PDFKit
import ZirbamCore

enum PDFExtractionError: LocalizedError {
    case unreadable
    case locked

    var errorDescription: String? {
        switch self {
        case .unreadable: return "This file could not be opened as a PDF."
        case .locked: return "This PDF is password-protected. Remove the password and import it again."
        }
    }
}

/// Reads the text layer of a PDF with PDFKit. Scanned pages come back (nearly) empty; OCR is a later step.
enum PDFTextExtractor {
    struct Info {
        var title: String?
        var author: String?
        var pageCount: Int
    }

    static func info(of url: URL) -> Info? {
        guard let document = PDFDocument(url: url) else { return nil }
        let attributes = document.documentAttributes ?? [:]
        func attribute(_ key: PDFDocumentAttribute) -> String? {
            guard let value = attributes[key] as? String else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return Info(title: attribute(.titleAttribute), author: attribute(.authorAttribute), pageCount: document.pageCount)
    }

    /// Extracts every page's text. `progress(done, total)` is called after each page.
    /// Call off the main thread: a 500-page book takes several seconds.
    static func pages(of url: URL, progress: (Int, Int) -> Void) throws -> [PageText] {
        guard let document = PDFDocument(url: url) else { throw PDFExtractionError.unreadable }
        if document.isLocked { throw PDFExtractionError.locked }
        let total = document.pageCount
        var pages: [PageText] = []
        pages.reserveCapacity(total)
        for index in 0..<total {
            let text: String = autoreleasepool {
                document.page(at: index)?.string ?? ""
            }
            pages.append(PageText(number: index + 1, text: text))
            progress(index + 1, total)
        }
        return pages
    }
}
