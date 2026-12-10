import Foundation

/// The on-device library: libraries, sources and passages in one SQLite file, with full-text search.
///
/// Not thread-safe. The app keeps one store per thread/actor; tests use `inMemory()`.
public final class LibraryStore {
    private let db: SQLiteConnection

    /// Opens or creates the database at `path` and migrates it to the current schema.
    public init(path: String) throws {
        db = try SQLiteConnection(path: path)
        try Schema.migrate(db)
    }

    public static func inMemory() throws -> LibraryStore {
        try LibraryStore(path: ":memory:")
    }

    // MARK: Libraries

    @discardableResult
    public func createLibrary(name: String, now: Date = Date()) throws -> Library {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try db.run("INSERT INTO libraries(name, created_at) VALUES (?, ?)",
                   [.text(trimmed), .double(now.timeIntervalSince1970)])
        return Library(id: db.lastInsertRowID, name: trimmed, createdAt: now)
    }

    public func libraries() throws -> [Library] {
        try db.query("SELECT id, name, created_at FROM libraries ORDER BY created_at, id") {
            Library(id: $0.int(0), name: $0.text(1), createdAt: Date(timeIntervalSince1970: $0.double(2)))
        }
    }

    public func renameLibrary(id: Int64, to name: String) throws {
        try db.run("UPDATE libraries SET name = ? WHERE id = ?",
                   [.text(name.trimmingCharacters(in: .whitespacesAndNewlines)), .int(id)])
    }

    /// Deletes the library and all its sources and passages.
    public func deleteLibrary(id: Int64) throws {
        try db.run("DELETE FROM libraries WHERE id = ?", [.int(id)])
    }

    // MARK: Sources

    /// Adds a source in the `importing` state. Call `addPassages` then `setStatus(.ready)`.
    @discardableResult
    public func addSource(_ draft: SourceDraft, to libraryID: Int64, now: Date = Date()) throws -> Source {
        try db.run("""
            INSERT INTO sources(library_id, title, author, edition, file_name, page_count, status, added_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """, [
                .int(libraryID), .text(draft.title), optional(draft.author), optional(draft.edition),
                optional(draft.fileName), .int(Int64(draft.pageCount)), .text(SourceStatus.importing.rawValue),
                .double(now.timeIntervalSince1970),
            ])
        return Source(id: db.lastInsertRowID, libraryID: libraryID, title: draft.title, author: draft.author,
                      edition: draft.edition, fileName: draft.fileName, pageCount: draft.pageCount,
                      status: .importing, note: nil, addedAt: now)
    }

    public func sources(in libraryID: Int64) throws -> [Source] {
        try db.query("""
            SELECT id, library_id, title, author, edition, file_name, page_count, status, note, added_at
            FROM sources WHERE library_id = ? ORDER BY added_at, id
            """, [.int(libraryID)], map: Self.source)
    }

    public func source(id: Int64) throws -> Source? {
        try db.query("""
            SELECT id, library_id, title, author, edition, file_name, page_count, status, note, added_at
            FROM sources WHERE id = ?
            """, [.int(id)], map: Self.source).first
    }

    /// Sources whose import never finished (e.g. the app was closed mid-import), across all libraries.
    public func interruptedSources() throws -> [Source] {
        try db.query("""
            SELECT id, library_id, title, author, edition, file_name, page_count, status, note, added_at
            FROM sources WHERE status = 'importing' ORDER BY added_at, id
            """, map: Self.source)
    }

    public func setStatus(_ status: SourceStatus, forSource id: Int64, note: String? = nil) throws {
        try db.run("UPDATE sources SET status = ?, note = ? WHERE id = ?",
                   [.text(status.rawValue), optional(note), .int(id)])
    }

    /// Marks an import as finished: the source becomes searchable.
    public func finishImport(sourceID: Int64, pageCount: Int, note: String?) throws {
        try db.run("UPDATE sources SET status = 'ready', page_count = ?, note = ? WHERE id = ?",
                   [.int(Int64(pageCount)), optional(note), .int(sourceID)])
    }

    public func updateDetails(ofSource id: Int64, title: String, author: String?, edition: String?) throws {
        func clean(_ value: String?) -> SQLValue {
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return .null }
            return .text(trimmed)
        }
        try db.run("UPDATE sources SET title = ?, author = ?, edition = ? WHERE id = ?",
                   [.text(title.trimmingCharacters(in: .whitespacesAndNewlines)), clean(author), clean(edition), .int(id)])
    }

    /// Deletes the source and its passages (and their search index entries).
    public func deleteSource(id: Int64) throws {
        try db.run("DELETE FROM sources WHERE id = ?", [.int(id)])
    }

    // MARK: Passages

    /// Removes all passages of a source (used before re-importing it).
    public func deletePassages(of sourceID: Int64) throws {
        try db.run("DELETE FROM passages WHERE source_id = ?", [.int(sourceID)])
    }

    /// Appends passages to a source, numbering them after any it already has. One transaction.
    public func addPassages(_ drafts: [PassageDraft], to sourceID: Int64) throws {
        try db.transaction {
            let start = try db.query("SELECT COALESCE(MAX(ordinal) + 1, 0) FROM passages WHERE source_id = ?",
                                     [.int(sourceID)]) { Int($0.int(0)) }.first ?? 0
            let stmt = try db.prepare("""
                INSERT INTO passages(source_id, ordinal, page_start, page_end, chapter, verse, text)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """)
            for (offset, draft) in drafts.enumerated() {
                try stmt.bind([
                    .int(sourceID), .int(Int64(start + offset)), .int(Int64(draft.pageStart)),
                    .int(Int64(draft.pageEnd)), optional(draft.chapter), optional(draft.verse), .text(draft.text),
                ])
                while try stmt.step() {}
            }
        }
    }

    public func passages(of sourceID: Int64) throws -> [Passage] {
        try db.query("""
            SELECT id, source_id, ordinal, page_start, page_end, chapter, verse, text
            FROM passages WHERE source_id = ? ORDER BY ordinal
            """, [.int(sourceID)], map: Self.passage)
    }

    public func passage(id: Int64) throws -> Passage? {
        try db.query("""
            SELECT id, source_id, ordinal, page_start, page_end, chapter, verse, text
            FROM passages WHERE id = ?
            """, [.int(id)], map: Self.passage).first
    }

    public func passageCount(of sourceID: Int64) throws -> Int {
        try db.query("SELECT COUNT(*) FROM passages WHERE source_id = ?", [.int(sourceID)]) { Int($0.int(0)) }.first ?? 0
    }

    // MARK: Search

    /// Keyword search over the ready sources of one library.
    ///
    /// `terms` are alternatives (e.g. "Herath", "Shivaratri", "Hara ratri"): a passage matching any of them
    /// is returned, ranked by BM25. Multi-word terms match as phrases. Accents are ignored
    /// ("Śivarātri" matches "sivaratri").
    public func search(terms: [String], in libraryID: Int64, limit: Int = 20) throws -> [SearchHit] {
        guard let match = FTSQuery.build(terms: terms) else { return [] }
        return try db.query("""
            SELECT p.id, p.source_id, p.ordinal, p.page_start, p.page_end, p.chapter, p.verse, p.text,
                   s.title, bm25(passages_fts) AS rank
            FROM passages_fts
            JOIN passages p ON p.id = passages_fts.rowid
            JOIN sources s ON s.id = p.source_id
            WHERE passages_fts MATCH ? AND s.library_id = ? AND s.status = 'ready'
            ORDER BY rank
            LIMIT ?
            """, [.text(match), .int(libraryID), .int(Int64(limit))]) {
            SearchHit(passage: Self.passage($0), sourceTitle: $0.text(8), score: -$0.double(9))
        }
    }

    // MARK: Row mapping

    private static func source(_ row: SQLiteStatement) -> Source {
        Source(id: row.int(0), libraryID: row.int(1), title: row.text(2), author: row.optionalText(3),
               edition: row.optionalText(4), fileName: row.optionalText(5), pageCount: Int(row.int(6)),
               status: SourceStatus(rawValue: row.text(7)) ?? .failed, note: row.optionalText(8),
               addedAt: Date(timeIntervalSince1970: row.double(9)))
    }

    private static func passage(_ row: SQLiteStatement) -> Passage {
        Passage(id: row.int(0), sourceID: row.int(1), ordinal: Int(row.int(2)), pageStart: Int(row.int(3)),
                pageEnd: Int(row.int(4)), chapter: row.optionalText(5), verse: row.optionalText(6), text: row.text(7))
    }

    private func optional(_ value: String?) -> SQLValue {
        value.map { .text($0) } ?? .null
    }
}

/// Builds FTS5 MATCH expressions from user/LLM-supplied terms without letting them inject FTS syntax.
enum FTSQuery {
    /// Returns nil when there is nothing to search for.
    static func build(terms: [String]) -> String? {
        var seen = Set<String>()
        var parts: [String] = []
        for term in terms {
            let words = term
                .components(separatedBy: CharacterSet.alphanumerics.union(.nonBaseCharacters).inverted)
                .filter { !$0.isEmpty }
            guard !words.isEmpty else { continue }
            let phrase = words.joined(separator: " ")
            let key = phrase.lowercased()
            guard seen.insert(key).inserted else { continue }
            // Each part is a quoted phrase; quotes can't appear inside because only letters/digits are kept.
            // A trailing * on single words of 4+ letters also matches plurals and suffixes ("Herath" → "Heraths").
            if words.count == 1, phrase.count >= 4 {
                parts.append("\"\(phrase)\"*")
            } else {
                parts.append("\"\(phrase)\"")
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " OR ")
    }
}
