import Foundation

/// A named collection of sources the user has "taught" Zirbam. Questions are asked against one library.
public struct Library: Identifiable, Equatable, Hashable, Sendable {
    public let id: Int64
    public var name: String
    public let createdAt: Date
}

public enum SourceStatus: String, Equatable, Sendable {
    /// Text is still being extracted or indexed; not searchable yet.
    case importing
    /// Fully indexed and searchable.
    case ready
    /// Import failed; kept so the user can see why and retry or delete it.
    case failed
}

/// One book, paper or article in a library.
public struct Source: Identifiable, Equatable, Hashable, Sendable {
    public let id: Int64
    public let libraryID: Int64
    public var title: String
    public var author: String?
    public var edition: String?
    /// File name of the stored original (e.g. the PDF), relative to the app's sources folder.
    public var fileName: String?
    public var pageCount: Int
    public var status: SourceStatus
    /// A message for the user: why the import failed, or what was skipped (e.g. pages without text).
    public var note: String?
    public let addedAt: Date
}

/// What the app knows about a source before it is stored.
public struct SourceDraft: Equatable, Sendable {
    public var title: String
    public var author: String?
    public var edition: String?
    public var fileName: String?
    public var pageCount: Int

    public init(title: String, author: String? = nil, edition: String? = nil, fileName: String? = nil, pageCount: Int = 0) {
        self.title = title
        self.author = author
        self.edition = edition
        self.fileName = fileName
        self.pageCount = pageCount
    }
}

/// The text of one page of a source, as extracted (step 2 fills these from PDFs).
public struct PageText: Equatable, Sendable {
    /// 1-based page number in the file. This is what citations link to.
    public var number: Int
    public var text: String
    /// Chapter/section heading in effect on this page, if known.
    public var chapter: String?

    public init(number: Int, text: String, chapter: String? = nil) {
        self.number = number
        self.text = text
        self.chapter = chapter
    }
}

/// A passage ready to be stored: the unit that is searched, sent to the LLM and quoted.
public struct PassageDraft: Equatable, Sendable {
    public var pageStart: Int
    public var pageEnd: Int
    public var chapter: String?
    public var verse: String?
    public var text: String

    public init(pageStart: Int, pageEnd: Int, chapter: String? = nil, verse: String? = nil, text: String) {
        self.pageStart = pageStart
        self.pageEnd = pageEnd
        self.chapter = chapter
        self.verse = verse
        self.text = text
    }
}

/// A stored passage. `text` is the exact stored text that quotes are verified against.
public struct Passage: Identifiable, Equatable, Hashable, Sendable {
    public let id: Int64
    public let sourceID: Int64
    /// Position within the source, starting at 0.
    public let ordinal: Int
    public let pageStart: Int
    public let pageEnd: Int
    public let chapter: String?
    public let verse: String?
    public let text: String

    /// "p. 12" or "pp. 12–13".
    public var pageLabel: String {
        pageStart == pageEnd ? "p. \(pageStart)" : "pp. \(pageStart)–\(pageEnd)"
    }
}

/// One search result.
public struct SearchHit: Equatable, Sendable {
    public let passage: Passage
    public let sourceTitle: String
    /// Higher is more relevant (negated BM25).
    public let score: Double
}
