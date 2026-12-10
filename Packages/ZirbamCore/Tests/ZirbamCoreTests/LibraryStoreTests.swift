import XCTest
@testable import ZirbamCore

/// Fixture text is made up for tests (the repo is public: never use copyrighted book text here).
final class LibraryStoreTests: XCTestCase {
    private var store: LibraryStore!
    private var library: Library!

    override func setUpWithError() throws {
        store = try LibraryStore.inMemory()
        library = try store.createLibrary(name: "  Kashmiri texts ")
    }

    @discardableResult
    private func addReadySource(_ title: String, _ passages: [PassageDraft], library: Library? = nil) throws -> Source {
        let source = try store.addSource(SourceDraft(title: title, pageCount: 10), to: (library ?? self.library).id)
        try store.addPassages(passages, to: source.id)
        try store.setStatus(.ready, forSource: source.id)
        return source
    }

    func testLibrariesCreateRenameList() throws {
        XCTAssertEqual(library.name, "Kashmiri texts")
        let second = try store.createLibrary(name: "Papers")
        try store.renameLibrary(id: second.id, to: "Research papers")
        XCTAssertEqual(try store.libraries().map(\.name), ["Kashmiri texts", "Research papers"])
    }

    func testSourceLifecycleAndPassageOrdering() throws {
        let source = try store.addSource(SourceDraft(title: "Book", author: "A. Author", fileName: "book.pdf", pageCount: 3),
                                         to: library.id)
        XCTAssertEqual(source.status, .importing)
        try store.addPassages([PassageDraft(pageStart: 1, pageEnd: 1, text: "one")], to: source.id)
        try store.addPassages([PassageDraft(pageStart: 2, pageEnd: 3, chapter: "II", verse: "2.14", text: "two")],
                              to: source.id)
        try store.setStatus(.ready, forSource: source.id)

        let stored = try store.passages(of: source.id)
        XCTAssertEqual(stored.map(\.ordinal), [0, 1])
        XCTAssertEqual(stored.map(\.text), ["one", "two"])
        XCTAssertEqual(stored[1].pageLabel, "pp. 2–3")
        XCTAssertEqual(stored[1].verse, "2.14")
        XCTAssertEqual(try store.source(id: source.id)?.status, .ready)
        XCTAssertEqual(try store.source(id: source.id)?.author, "A. Author")
    }

    func testSearchFindsAnyTermAndRanks() throws {
        try addReadySource("Festival notes", [
            PassageDraft(pageStart: 4, pageEnd: 4, text: "Herath is the name used for the night of Shiva in the valley."),
            PassageDraft(pageStart: 5, pageEnd: 5, text: "The harvest festival falls in autumn."),
            PassageDraft(pageStart: 6, pageEnd: 6, text: "Shivaratri is kept on the fourteenth night. Shivaratri fasting is common."),
        ])
        let hits = try store.search(terms: ["Herath", "Shivaratri"], in: library.id)
        XCTAssertEqual(Set(hits.map(\.passage.pageStart)), [4, 6])
        XCTAssertEqual(hits.first?.sourceTitle, "Festival notes")
        XCTAssertTrue(hits.allSatisfy { $0.score > 0 })
    }

    func testDiacriticsAndCaseIgnored() throws {
        try addReadySource("Glossary", [PassageDraft(pageStart: 1, pageEnd: 1, text: "Śivarātri, the great night.")])
        XCTAssertEqual(try store.search(terms: ["sivaratri"], in: library.id).count, 1)
        XCTAssertEqual(try store.search(terms: ["SHIVARATRI"], in: library.id).count, 0) // different spelling: needs query expansion
        XCTAssertEqual(try store.search(terms: ["ŚIVARĀTRI"], in: library.id).count, 1)
    }

    func testPrefixMatchesSuffixedWords() throws {
        try addReadySource("Notes", [PassageDraft(pageStart: 2, pageEnd: 2, text: "During the Heraths the family prays.")])
        XCTAssertEqual(try store.search(terms: ["Herath"], in: library.id).count, 1)
    }

    func testPhraseTerms() throws {
        try addReadySource("Notes", [
            PassageDraft(pageStart: 1, pageEnd: 1, text: "It is called Hara ratri, the night of Hara."),
            PassageDraft(pageStart: 2, pageEnd: 2, text: "Hara is a name; ratri means night."),
        ])
        let hits = try store.search(terms: ["Hara-ratri"], in: library.id)
        XCTAssertEqual(hits.map(\.passage.pageStart), [1])
    }

    func testDevanagariSearch() throws {
        try addReadySource("Verses", [
            PassageDraft(pageStart: 7, pageEnd: 7, text: "फाल्गुने कृष्णपक्षे शिवरात्रिः प्रकीर्तिता ।"),
            PassageDraft(pageStart: 8, pageEnd: 8, text: "अन्यत् किमपि ।"),
        ])
        let hits = try store.search(terms: ["शिवरात्रिः"], in: library.id)
        XCTAssertEqual(hits.map(\.passage.pageStart), [7])
    }

    func testDevanagariWordsAreWholeTokens() throws {
        // Vowel signs and virama must not split words. With the default tokenizer "शिवरात्रिः" was indexed as
        // श / वर / त / र, so the unrelated word "वर" (vara) matched it.
        try addReadySource("Verses", [PassageDraft(pageStart: 7, pageEnd: 7, text: "शिवरात्रिः प्रकीर्तिता ।")])
        XCTAssertEqual(try store.search(terms: ["वर"], in: library.id).count, 0)
        XCTAssertEqual(try store.search(terms: ["श"], in: library.id).count, 0)
        XCTAssertEqual(try store.search(terms: ["शिवरात्रि"], in: library.id).count, 1) // prefix match
    }

    func testDecomposedAccentsMatchPrecomposed() throws {
        // PDFs sometimes give "a" + combining macron instead of "ā".
        try addReadySource("Glossary", [PassageDraft(pageStart: 1, pageEnd: 1, text: "Siva\u{0301}ra\u{0304}tri night")])
        XCTAssertEqual(try store.search(terms: ["sivaratri"], in: library.id).count, 1)
        XCTAssertEqual(try store.search(terms: ["Śivarātri"], in: library.id).count, 1)
    }

    func testSearchIgnoresOtherLibrariesAndUnreadySources() throws {
        let other = try store.createLibrary(name: "Other")
        try addReadySource("Other book", [PassageDraft(pageStart: 1, pageEnd: 1, text: "Herath elsewhere.")], library: other)
        let importing = try store.addSource(SourceDraft(title: "Half imported"), to: library.id)
        try store.addPassages([PassageDraft(pageStart: 1, pageEnd: 1, text: "Herath not ready.")], to: importing.id)
        XCTAssertEqual(try store.search(terms: ["Herath"], in: library.id).count, 0)
        XCTAssertEqual(try store.search(terms: ["Herath"], in: other.id).count, 1)
    }

    func testDeletingSourceRemovesPassagesFromIndex() throws {
        let source = try addReadySource("Book", [PassageDraft(pageStart: 1, pageEnd: 1, text: "Herath here.")])
        try store.deleteSource(id: source.id)
        XCTAssertEqual(try store.passageCount(of: source.id), 0)
        XCTAssertEqual(try store.search(terms: ["Herath"], in: library.id).count, 0)
    }

    func testDeletingLibraryCascades() throws {
        let source = try addReadySource("Book", [PassageDraft(pageStart: 1, pageEnd: 1, text: "Herath here.")])
        try store.deleteLibrary(id: library.id)
        XCTAssertNil(try store.source(id: source.id))
        XCTAssertEqual(try store.passageCount(of: source.id), 0)
    }

    func testSearchTermsCannotInjectFTSSyntax() throws {
        try addReadySource("Book", [PassageDraft(pageStart: 1, pageEnd: 1, text: "Herath NEAR night.")])
        // Raw FTS syntax would throw or misbehave; it must be treated as plain words.
        XCTAssertNoThrow(try store.search(terms: ["\"Herath\" AND (", "NEAR(", "*", ")"], in: library.id))
        XCTAssertEqual(try store.search(terms: ["", "  ", "--"], in: library.id).count, 0)
    }

    func testFileDatabasePersistsAndMigratesOnce() throws {
        let path = NSTemporaryDirectory() + "zirbam-test-\(UUID().uuidString).sqlite"
        defer {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
        }
        do {
            let first = try LibraryStore(path: path)
            let lib = try first.createLibrary(name: "Persisted")
            try addReadySource("Book", [PassageDraft(pageStart: 1, pageEnd: 1, text: "kept")], library: lib)
        }
        let reopened = try LibraryStore(path: path)
        XCTAssertEqual(try reopened.libraries().map(\.name), ["Persisted"])
    }
}

final class FTSQueryTests: XCTestCase {
    func testBuild() {
        XCTAssertEqual(FTSQuery.build(terms: ["Herath", "Hara ratri", "herath", "Om"]),
                       "\"Herath\"* OR \"Hara ratri\" OR \"Om\"")
        XCTAssertNil(FTSQuery.build(terms: ["", "!!"]))
        XCTAssertEqual(FTSQuery.build(terms: ["Hara-rātri's"]), "\"Hara rātri s\"")
    }
}
