import Foundation
import ZirbamCore

/// Owns the on-device library database and the stored source files. All database access goes through
/// this actor, so the SQLite connection is only ever used by one task at a time.
///
/// Layout (Application Support/Zirbam):
///   library.sqlite      libraries, sources, passages, search index
///   Sources/<uuid>.pdf  the imported originals (citations open these)
actor LibraryService {
    private let store: LibraryStore
    let sourcesFolder: URL

    init() throws {
        let fm = FileManager.default
        let base = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Zirbam", isDirectory: true)
        sourcesFolder = base.appendingPathComponent("Sources", isDirectory: true)
        try fm.createDirectory(at: sourcesFolder, withIntermediateDirectories: true)
        store = try LibraryStore(path: base.appendingPathComponent("library.sqlite").path)
    }

    // MARK: Libraries

    func libraries() throws -> [Library] {
        let existing = try store.libraries()
        if existing.isEmpty {
            return [try store.createLibrary(name: "My Library")]
        }
        return existing
    }

    func createLibrary(name: String) throws -> Library {
        try store.createLibrary(name: name)
    }

    func renameLibrary(id: Int64, to name: String) throws {
        try store.renameLibrary(id: id, to: name)
    }

    func deleteLibrary(id: Int64) throws {
        let files = try store.sources(in: id).compactMap(\.fileName)
        try store.deleteLibrary(id: id)
        for file in files { removeFile(file) }
    }

    // MARK: Sources

    func sources(in libraryID: Int64) throws -> [Source] {
        try store.sources(in: libraryID)
    }

    func source(id: Int64) throws -> Source? {
        try store.source(id: id)
    }

    func passages(of sourceID: Int64) throws -> [Passage] {
        try store.passages(of: sourceID)
    }

    func passageCount(of sourceID: Int64) throws -> Int {
        try store.passageCount(of: sourceID)
    }

    /// Copies the file into the app and registers it as an importing source.
    func addSource(copying url: URL, title: String, author: String?, pageCount: Int, to libraryID: Int64) throws -> Source {
        let fileName = UUID().uuidString + "." + (url.pathExtension.isEmpty ? "pdf" : url.pathExtension.lowercased())
        try FileManager.default.copyItem(at: url, to: fileURL(fileName))
        do {
            return try store.addSource(SourceDraft(title: title, author: author, fileName: fileName, pageCount: pageCount),
                                       to: libraryID)
        } catch {
            removeFile(fileName)
            throw error
        }
    }

    func fileURL(_ fileName: String) -> URL {
        sourcesFolder.appendingPathComponent(fileName)
    }

    func runImport(rawPages: [PageText], sourceID: Int64) throws -> ImportSummary {
        try ImportPipeline().run(rawPages: rawPages, sourceID: sourceID, store: store)
    }

    func markFailed(sourceID: Int64, reason: String) throws {
        try store.deletePassages(of: sourceID)
        try store.setStatus(.failed, forSource: sourceID, note: reason)
    }

    func markImporting(sourceID: Int64) throws {
        try store.setStatus(.importing, forSource: sourceID)
    }

    func interruptedSources() throws -> [Source] {
        try store.interruptedSources()
    }

    func updateDetails(ofSource id: Int64, title: String, author: String?, edition: String?) throws {
        try store.updateDetails(ofSource: id, title: title, author: author, edition: edition)
    }

    func deleteSource(_ source: Source) throws {
        try store.deleteSource(id: source.id)
        if let file = source.fileName { removeFile(file) }
    }

    // MARK: Search

    func search(terms: [String], in libraryID: Int64, limit: Int = 20) throws -> [SearchHit] {
        try store.search(terms: terms, in: libraryID, limit: limit)
    }

    private func removeFile(_ fileName: String) {
        try? FileManager.default.removeItem(at: fileURL(fileName))
    }
}
