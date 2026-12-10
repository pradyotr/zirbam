import Foundation

/// Database schema and migrations, tracked with `PRAGMA user_version`.
enum Schema {
    static let currentVersion = 1

    static func migrate(_ db: SQLiteConnection) throws {
        let version = db.userVersion
        guard version < currentVersion else { return }
        try db.transaction {
            if version < 1 { try v1(db) }
            try db.setUserVersion(currentVersion)
        }
    }

    private static func v1(_ db: SQLiteConnection) throws {
        try db.execute("""
            CREATE TABLE libraries(
                id INTEGER PRIMARY KEY,
                name TEXT NOT NULL,
                created_at REAL NOT NULL
            );

            CREATE TABLE sources(
                id INTEGER PRIMARY KEY,
                library_id INTEGER NOT NULL REFERENCES libraries(id) ON DELETE CASCADE,
                title TEXT NOT NULL,
                author TEXT,
                edition TEXT,
                file_name TEXT,
                page_count INTEGER NOT NULL DEFAULT 0,
                status TEXT NOT NULL,
                note TEXT,
                added_at REAL NOT NULL
            );
            CREATE INDEX sources_library ON sources(library_id);

            CREATE TABLE passages(
                id INTEGER PRIMARY KEY,
                source_id INTEGER NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
                ordinal INTEGER NOT NULL,
                page_start INTEGER NOT NULL,
                page_end INTEGER NOT NULL,
                chapter TEXT,
                verse TEXT,
                text TEXT NOT NULL
            );
            CREATE INDEX passages_source ON passages(source_id, ordinal);

            -- Full-text index over passage text. External content: the text lives once, in `passages`.
            -- remove_diacritics 2: "Śivarātri" and "sivaratri" match each other.
            -- categories adds M* (combining marks): without it, Devanagari vowel signs and virama split words,
            -- so "शिवरात्रिः" was indexed as fragments श / वर / त / र and the word "वर" matched it.
            CREATE VIRTUAL TABLE passages_fts USING fts5(
                text,
                content = 'passages',
                content_rowid = 'id',
                tokenize = "unicode61 remove_diacritics 2 categories 'L* N* Co M*'"
            );

            CREATE TRIGGER passages_ai AFTER INSERT ON passages BEGIN
                INSERT INTO passages_fts(rowid, text) VALUES (new.id, new.text);
            END;
            CREATE TRIGGER passages_ad AFTER DELETE ON passages BEGIN
                INSERT INTO passages_fts(passages_fts, rowid, text) VALUES ('delete', old.id, old.text);
            END;
            CREATE TRIGGER passages_au AFTER UPDATE OF text ON passages BEGIN
                INSERT INTO passages_fts(passages_fts, rowid, text) VALUES ('delete', old.id, old.text);
                INSERT INTO passages_fts(rowid, text) VALUES (new.id, new.text);
            END;
            """)
    }
}
