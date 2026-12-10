import SwiftUI
import UniformTypeIdentifiers
import ZirbamCore

/// Home screen: the sources in the current library, importing, and switching libraries.
struct LibraryView: View {
    @EnvironmentObject private var model: LibraryModel
    @EnvironmentObject private var providers: ProviderSettings
    @State private var showingImporter = false
    @State private var showingSettings = false
    @State private var newLibraryName = ""
    @State private var showingNewLibrary = false
    @State private var renameText = ""
    @State private var showingRename = false
    @State private var showingDeleteLibrary = false
    @State private var sourcePendingDelete: Source?

    var body: some View {
        NavigationStack {
            List {
                if providers.connected.isEmpty {
                    Section {
                        Button {
                            showingSettings = true
                        } label: {
                            Label("Optional: connect an API key for one-tap answers", systemImage: "key.fill")
                        }
                    }
                }
                if model.sources.isEmpty {
                    emptyState
                } else {
                    Section("Sources") {
                        ForEach(model.sources) { source in
                            NavigationLink(value: source) {
                                SourceRow(source: source, progress: model.progress[source.id])
                            }
                            .swipeActions {
                                Button(role: .destructive) {
                                    sourcePendingDelete = source
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                    }
                    Section {
                        NavigationLink {
                            SearchTestView()
                        } label: {
                            Label("Test keyword search", systemImage: "magnifyingglass")
                        }
                    } footer: {
                        Text(Zirbam.tagline + "\nVersion " + Zirbam.versionString(info: Bundle.main.infoDictionary))
                    }
                }
            }
            .navigationTitle(model.currentLibrary?.name ?? "Zirbam")
            .navigationDestination(for: Source.self) { source in
                SourceDetailView(sourceID: source.id)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { libraryMenu }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingSettings = true
                    } label: {
                        Label("LLM connections", systemImage: "gearshape")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingImporter = true
                    } label: {
                        Label("Add PDF", systemImage: "plus")
                    }
                    .disabled(model.currentLibrary == nil)
                }
            }
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.pdf], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls):
                    Task { await model.importFiles(urls) }
                case .failure(let error):
                    model.errorMessage = error.localizedDescription
                }
            }
            .refreshable { try? await model.reloadSources() }
            .sheet(isPresented: $showingSettings) {
                SettingsView()
                    .environmentObject(providers)
            }
            .alert("New library", isPresented: $showingNewLibrary) {
                TextField("Name", text: $newLibraryName)
                Button("Create") { Task { await model.createLibrary(named: newLibraryName) } }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Rename library", isPresented: $showingRename) {
                TextField("Name", text: $renameText)
                Button("Save") { Task { await model.renameCurrentLibrary(to: renameText) } }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Delete “\(model.currentLibrary?.name ?? "")” and all its sources?",
                                isPresented: $showingDeleteLibrary, titleVisibility: .visible) {
                Button("Delete library", role: .destructive) { Task { await model.deleteCurrentLibrary() } }
            }
            .confirmationDialog("Delete “\(sourcePendingDelete?.title ?? "")”?",
                                isPresented: Binding(get: { sourcePendingDelete != nil },
                                                     set: { if !$0 { sourcePendingDelete = nil } }),
                                titleVisibility: .visible) {
                Button("Delete source", role: .destructive) {
                    if let source = sourcePendingDelete { Task { await model.delete(source) } }
                    sourcePendingDelete = nil
                }
            } message: {
                Text("The PDF and its passages are removed from this library.")
            }
            .alert("Something went wrong", isPresented: Binding(get: { model.errorMessage != nil },
                                                                set: { if !$0 { model.errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "books.vertical")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
            Text("No sources yet")
                .font(.headline)
            Text("Tap + to add PDFs from Files, or share a PDF to Zirbam from another app. Zirbam will answer only from the sources in this library.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Add PDF") { showingImporter = true }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .listRowBackground(Color.clear)
    }

    private var libraryMenu: some View {
        Menu {
            Section("Libraries") {
                ForEach(model.libraries) { library in
                    Button {
                        Task { await model.selectLibrary(library) }
                    } label: {
                        if library.id == model.currentLibraryID {
                            Label(library.name, systemImage: "checkmark")
                        } else {
                            Text(library.name)
                        }
                    }
                }
            }
            Button {
                newLibraryName = ""
                showingNewLibrary = true
            } label: {
                Label("New library", systemImage: "plus")
            }
            Button {
                renameText = model.currentLibrary?.name ?? ""
                showingRename = true
            } label: {
                Label("Rename library", systemImage: "pencil")
            }
            Button(role: .destructive) {
                showingDeleteLibrary = true
            } label: {
                Label("Delete library", systemImage: "trash")
            }
        } label: {
            Label("Libraries", systemImage: "books.vertical")
        }
    }
}

/// One source in the list: title, author and import status.
struct SourceRow: View {
    let source: Source
    let progress: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(source.title)
                .font(.body)
                .lineLimit(2)
            if let author = source.author {
                Text(author)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            switch source.status {
            case .importing:
                ProgressView(value: progress ?? 0) {
                    Text("Importing… \(Int(((progress ?? 0) * 100).rounded()))%")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .ready:
                HStack(spacing: 6) {
                    Text("\(source.pageCount) pages")
                    if source.note != nil {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("Some pages unreadable")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            case .failed:
                Label("Import failed", systemImage: "xmark.octagon.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 2)
    }
}
