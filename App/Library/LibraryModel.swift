import Foundation
import UIKit
import ZirbamCore

/// UI state for the library screens. Talks to `LibraryService` and runs imports in the background.
@MainActor
final class LibraryModel: ObservableObject {
    @Published private(set) var libraries: [Library] = []
    @Published private(set) var sources: [Source] = []
    /// Import progress (0...1) for sources being imported right now.
    @Published private(set) var progress: [Int64: Double] = [:]
    @Published var errorMessage: String?
    @Published private(set) var currentLibraryID: Int64? = nil {
        didSet { UserDefaults.standard.set(currentLibraryID, forKey: "currentLibraryID") }
    }

    let service: LibraryService?
    private var running: Set<Int64> = []
    private var backgroundTasks: [Int64: UIBackgroundTaskIdentifier] = [:]

    init() {
        do {
            service = try LibraryService()
        } catch {
            service = nil
            errorMessage = "The library could not be opened: \(error.localizedDescription)"
        }
        currentLibraryID = UserDefaults.standard.object(forKey: "currentLibraryID") as? Int64
    }

    var currentLibrary: Library? {
        libraries.first { $0.id == currentLibraryID }
    }

    // MARK: Loading

    func load() async {
        guard let service else { return }
        do {
            libraries = try await service.libraries()
            if currentLibrary == nil { currentLibraryID = libraries.first?.id }
            try await reloadSources()
            resumeInterruptedImports()
        } catch {
            report(error)
        }
    }

    func reloadSources() async throws {
        guard let service, let id = currentLibraryID else { sources = []; return }
        sources = try await service.sources(in: id)
    }

    // MARK: Libraries

    func selectLibrary(_ library: Library) async {
        currentLibraryID = library.id
        await reload()
    }

    func createLibrary(named name: String) async {
        guard let service, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        do {
            let library = try await service.createLibrary(name: name)
            libraries = try await service.libraries()
            currentLibraryID = library.id
            try await reloadSources()
        } catch { report(error) }
    }

    func renameCurrentLibrary(to name: String) async {
        guard let service, let id = currentLibraryID, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        do {
            try await service.renameLibrary(id: id, to: name)
            libraries = try await service.libraries()
        } catch { report(error) }
    }

    func deleteCurrentLibrary() async {
        guard let service, let id = currentLibraryID else { return }
        do {
            try await service.deleteLibrary(id: id)
            libraries = try await service.libraries()
            currentLibraryID = libraries.first?.id
            try await reloadSources()
        } catch { report(error) }
    }

    // MARK: Importing

    /// Imports PDFs picked in Files or shared to the app. Each becomes a source in the current library.
    func importFiles(_ urls: [URL]) async {
        // A PDF shared to the app can arrive before the first load has picked a library.
        if currentLibrary == nil { await load() }
        guard let service, let libraryID = currentLibraryID else { return }
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            let info = PDFTextExtractor.info(of: url)
            guard let info else {
                errorMessage = "“\(url.lastPathComponent)” could not be opened as a PDF."
                continue
            }
            let fallbackTitle = url.deletingPathExtension().lastPathComponent
            do {
                let source = try await service.addSource(copying: url, title: info.title ?? fallbackTitle,
                                                         author: info.author, pageCount: info.pageCount, to: libraryID)
                // Files shared from other apps arrive in Documents/Inbox; the copy is ours now.
                if url.path.contains("/Documents/Inbox/") { try? FileManager.default.removeItem(at: url) }
                try await reloadSources()
                startImport(of: source)
            } catch {
                report(error)
            }
        }
    }

    /// Re-runs the import of a failed (or interrupted) source from its stored file.
    func retryImport(of source: Source) async {
        guard let service else { return }
        do {
            try await service.markImporting(sourceID: source.id)
            try await reloadSources()
            startImport(of: source)
        } catch { report(error) }
    }

    private func resumeInterruptedImports() {
        Task {
            guard let service, let interrupted = try? await service.interruptedSources() else { return }
            for source in interrupted { startImport(of: source) }
        }
    }

    private func startImport(of source: Source) {
        guard let service, let fileName = source.fileName, !running.contains(source.id) else { return }
        running.insert(source.id)
        progress[source.id] = 0
        let sourceID = source.id
        // Ask iOS for extra time if the user leaves the app mid-import. If time runs out, the import
        // restarts the next time the app opens (the source stays "importing").
        backgroundTasks[sourceID] = UIApplication.shared.beginBackgroundTask(withName: "import-\(sourceID)") { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTask(for: sourceID) }
        }

        Task.detached(priority: .userInitiated) { [weak self] in
            let url = await service.fileURL(fileName)
            do {
                var lastReported = 0
                let pages = try PDFTextExtractor.pages(of: url) { done, total in
                    // Extraction is ~90% of the work; storing the passages is the rest.
                    guard done - lastReported >= 5 || done == total else { return }
                    lastReported = done
                    let fraction = 0.9 * Double(done) / Double(max(total, 1))
                    Task { @MainActor in self?.progress[sourceID] = fraction }
                }
                _ = try await service.runImport(rawPages: pages, sourceID: sourceID)
            } catch {
                let reason = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                try? await service.markFailed(sourceID: sourceID, reason: reason)
            }
            await self?.finishImport(sourceID: sourceID)
        }
    }

    private func finishImport(sourceID: Int64) async {
        running.remove(sourceID)
        progress[sourceID] = nil
        try? await reloadSources()
        endBackgroundTask(for: sourceID)
    }

    private func endBackgroundTask(for sourceID: Int64) {
        guard let task = backgroundTasks.removeValue(forKey: sourceID), task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
    }

    // MARK: Sources

    func delete(_ source: Source) async {
        guard let service else { return }
        do {
            try await service.deleteSource(source)
            try await reloadSources()
        } catch { report(error) }
    }

    func updateDetails(of source: Source, title: String, author: String, edition: String) async {
        guard let service, !title.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        do {
            try await service.updateDetails(ofSource: source.id, title: title, author: author, edition: edition)
            try await reloadSources()
        } catch { report(error) }
    }

    // MARK: Helpers

    private func reload() async {
        do { try await reloadSources() } catch { report(error) }
    }

    private func report(_ error: Error) {
        errorMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}
