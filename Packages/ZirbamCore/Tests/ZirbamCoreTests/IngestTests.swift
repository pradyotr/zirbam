import XCTest
@testable import ZirbamCore

/// All fixture text is made up (the repo is public).
final class PageCleanerTests: XCTestCase {
    private let cleaner = PageCleaner()

    private static let places = ["valley", "village", "town", "city", "garden", "temple", "house", "river", "lake"]

    /// A page body of `count` full-length lines, the last one ending a paragraph. Lines differ from page to
    /// page (only digits would not do: digits are ignored when spotting repeated headers).
    private func body(_ count: Int, page: Int = 0) -> [String] {
        let place = Self.places[page % Self.places.count]
        return (0..<count).map { i in
            i == count - 1 ? "So the rite ends in the \(place)." : "In the \(place) the families keep the night of fasting and prayer \(i)"
        }
    }

    func testNormalizesCharacters() {
        let text = "ﬁrst ﬂower\u{00AD}s and\u{00A0}Śiva\u{0301}"
        let cleaned = PageCleaner.normalizeCharacters(text)
        XCTAssertEqual(cleaned, "first flowers and Śivá")
        XCTAssertEqual(cleaned, cleaned.precomposedStringWithCanonicalMapping)
    }

    func testJoinsHyphenatedLinesOnlyBetweenLowercase() {
        XCTAssertEqual(PageCleaner.join(["the festi-", "val of lights"]), "the festival of lights")
        XCTAssertEqual(PageCleaner.join(["called Hara-", "Ratri by some"]), "called Hara- Ratri by some")
        XCTAssertEqual(PageCleaner.join(["one", "two"]), "one two")
    }

    func testRebuildsParagraphsFromVisualLines() {
        let lines = [
            "The night of Shiva is kept in the month of Phalguna by",
            "every household of the valley with great care and much",
            "preparation over many days.",
            "Pots of water are set out and walnuts are soaked in them",
            "for the days of the feast that follows the main night.",
        ]
        let paragraphs = PageCleaner.paragraphs(from: lines)
        XCTAssertEqual(paragraphs.count, 2)
        XCTAssertTrue(paragraphs[0].hasSuffix("over many days."))
        XCTAssertTrue(paragraphs[1].hasPrefix("Pots of water"))
    }

    func testRemovesRunningHeadersFootersAndPageNumbers() {
        let pages = (1...6).map { n -> PageText in
            let header = n % 2 == 0 ? "NOTES ON THE VALLEY" : "CHAPTER ONE: FESTIVALS"
            let lines = [header] + body(6, page: n) + ["\(n + 10)"]
            return PageText(number: n, text: lines.joined(separator: "\n"))
        }
        let cleaned = cleaner.clean(pages)
        for page in cleaned {
            XCTAssertFalse(page.text.contains("NOTES ON THE VALLEY"), page.text)
            XCTAssertFalse(page.text.contains("CHAPTER ONE"), page.text)
            XCTAssertFalse(page.text.contains("\(page.number + 10)"), page.text)
            XCTAssertTrue(page.text.hasSuffix("ends in the \(Self.places[page.number % Self.places.count])."), page.text)
            XCTAssertTrue(page.text.hasPrefix("In the \(Self.places[page.number % Self.places.count])"), page.text)
        }
    }

    func testKeepsLinesThatRepeatOnFewPages() {
        var pages = (1...8).map { PageText(number: $0, text: body(6, page: $0).joined(separator: "\n")) }
        pages[2].text = "A unique opening line about walnuts\n" + pages[2].text
        pages[5].text = "A unique opening line about walnuts\n" + pages[5].text
        let cleaned = cleaner.clean(pages)
        XCTAssertTrue(cleaned[2].text.contains("A unique opening line about walnuts"))
    }

    func testHeadingStaysOwnParagraph() {
        let lines = ["BOOK II"] + body(6)
        let paragraphs = PageCleaner.paragraphs(from: lines)
        XCTAssertEqual(paragraphs.first, "BOOK II")
    }

    func testPageNumberDetection() {
        XCTAssertTrue(PageCleaner.isPageNumber("12"))
        XCTAssertTrue(PageCleaner.isPageNumber("- 12 -"))
        XCTAssertTrue(PageCleaner.isPageNumber("[xiv]"))
        XCTAssertFalse(PageCleaner.isPageNumber("12 walnuts"))
        XCTAssertFalse(PageCleaner.isPageNumber("Herath"))
    }
}

final class ChapterDetectorTests: XCTestCase {
    func testLabelsPagesAndSplitsMidPage() {
        let pages = [
            PageText(number: 1, text: "Preface text."),
            PageText(number: 2, text: "Book I\n\nFirst book text."),
            PageText(number: 3, text: "More of book one.\n\nTaraṅga II.\n\nSecond book text."),
            PageText(number: 4, text: "Still book two."),
        ]
        let labelled = ChapterDetector().label(pages)
        XCTAssertEqual(labelled.map(\.number), [1, 2, 3, 3, 4])
        XCTAssertEqual(labelled.map(\.chapter), [nil, "Book I", "Book I", "Taraṅga II", "Taraṅga II"])
        XCTAssertEqual(labelled[2].text, "More of book one.")
        XCTAssertEqual(labelled[3].text, "Taraṅga II.\n\nSecond book text.")
    }

    func testIgnoresLongParagraphsStartingWithHeadingWords() {
        XCTAssertFalse(ChapterDetector.isHeading("Book I describes the founding of the valley and its many kings in detail."))
        XCTAssertTrue(ChapterDetector.isHeading("CHAPTER 12"))
        XCTAssertTrue(ChapterDetector.isHeading("Adhyāya 3: The Nāgas"))
        XCTAssertFalse(ChapterDetector.isHeading("Bookish people"))
    }
}

final class ImportPipelineTests: XCTestCase {
    private var store: LibraryStore!
    private var source: Source!

    override func setUpWithError() throws {
        store = try LibraryStore.inMemory()
        let library = try store.createLibrary(name: "Test")
        source = try store.addSource(SourceDraft(title: "Made-up festival book", fileName: "a.pdf"), to: library.id)
    }

    private func pages() -> [PageText] {
        [
            PageText(number: 1, text: "Book I\n\nHerath is the name of the night of Shiva in this made-up book."),
            PageText(number: 2, text: "   "),
            PageText(number: 3, text: "Walnuts are soaked in water for the festival days that follow the night."),
        ]
    }

    func testImportsAndMarksReady() throws {
        let summary = try ImportPipeline().run(rawPages: pages(), sourceID: source.id, store: store)
        XCTAssertEqual(summary.pageCount, 3)
        XCTAssertEqual(summary.pagesWithoutText, [2])
        XCTAssertGreaterThan(summary.passageCount, 0)

        let stored = try XCTUnwrap(store.source(id: source.id))
        XCTAssertEqual(stored.status, .ready)
        XCTAssertEqual(stored.pageCount, 3)
        XCTAssertEqual(stored.note, "1 of 3 pages had no text (scanned pages or images): 2. They are not searchable yet.")

        let hits = try store.search(terms: ["Herath"], in: stored.libraryID)
        XCTAssertEqual(hits.first?.passage.chapter, "Book I")
        XCTAssertEqual(hits.first?.passage.pageStart, 1)
    }

    func testRerunReplacesPassages() throws {
        try ImportPipeline().run(rawPages: pages(), sourceID: source.id, store: store)
        let first = try store.passageCount(of: source.id)
        try ImportPipeline().run(rawPages: pages(), sourceID: source.id, store: store)
        XCTAssertEqual(try store.passageCount(of: source.id), first)
    }

    func testScannedPDFThrows() {
        let scanned = (1...4).map { PageText(number: $0, text: " \n ") }
        XCTAssertThrowsError(try ImportPipeline().run(rawPages: scanned, sourceID: source.id, store: store)) { error in
            XCTAssertEqual(error as? ImportError, .noTextLayer(pageCount: 4))
        }
        XCTAssertEqual(try store.source(id: source.id)?.status, .importing)
    }

    func testInterruptedSourcesAndDetails() throws {
        XCTAssertEqual(try store.interruptedSources().map(\.id), [source.id])
        try store.updateDetails(ofSource: source.id, title: "  Better title ", author: "  ", edition: "1st")
        let updated = try XCTUnwrap(store.source(id: source.id))
        XCTAssertEqual(updated.title, "Better title")
        XCTAssertNil(updated.author)
        XCTAssertEqual(updated.edition, "1st")
        try store.setStatus(.failed, forSource: source.id, note: "why")
        XCTAssertEqual(try store.interruptedSources(), [])
        XCTAssertEqual(try store.source(id: source.id)?.note, "why")
    }
}
