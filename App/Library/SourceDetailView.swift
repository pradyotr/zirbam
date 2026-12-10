import SwiftUI
import ZirbamCore

/// Details of one source and the passages extracted from it, so the user can check the import.
struct SourceDetailView: View {
    let sourceID: Int64
    @EnvironmentObject private var model: LibraryModel
    @State private var passages: [Passage] = []
    @State private var editing = false
    @State private var loaded = false

    private var source: Source? {
        model.sources.first { $0.id == sourceID }
    }

    var body: some View {
        List {
            if let source {
                Section {
                    LabeledContent("Title", value: source.title)
                    if let author = source.author { LabeledContent("Author", value: author) }
                    if let edition = source.edition { LabeledContent("Edition", value: edition) }
                    LabeledContent("Pages", value: "\(source.pageCount)")
                    LabeledContent("Passages", value: loaded ? "\(passages.count)" : "…")
                    LabeledContent("Status", value: statusText(source))
                } footer: {
                    if let note = source.note { Text(note) }
                }
                if source.status == .failed {
                    Section {
                        Button("Try importing again") {
                            Task { await model.retryImport(of: source) }
                        }
                    }
                }
                if !passages.isEmpty {
                    Section("Extracted passages") {
                        ForEach(passages) { passage in
                            PassageRow(passage: passage)
                        }
                    }
                }
            } else {
                Text("This source was deleted.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(source?.title ?? "Source")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if source != nil {
                Button("Edit") { editing = true }
            }
        }
        .sheet(isPresented: $editing) {
            if let source {
                EditSourceView(source: source)
                    .environmentObject(model)
            }
        }
        .task(id: source?.status) { await loadPassages() }
    }

    private func statusText(_ source: Source) -> String {
        switch source.status {
        case .importing:
            let percent = Int(((model.progress[source.id] ?? 0) * 100).rounded())
            return "Importing… \(percent)%"
        case .ready: return "Ready"
        case .failed: return "Failed"
        }
    }

    private func loadPassages() async {
        guard let service = model.service else { return }
        passages = (try? await service.passages(of: sourceID)) ?? []
        loaded = true
    }
}

struct PassageRow: View {
    let passage: Passage
    var lineLimit: Int? = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(passage.pageLabel)
                if let chapter = passage.chapter {
                    Text("·")
                    Text(chapter).lineLimit(1)
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            Text(passage.text)
                .font(.callout)
                .lineLimit(lineLimit)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }
}

/// Lets the user fix the title, author and edition taken from the PDF's metadata.
struct EditSourceView: View {
    let source: Source
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var author = ""
    @State private var edition = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("Title", text: $title)
                TextField("Author", text: $author)
                TextField("Edition / translator / year", text: $edition)
            }
            .navigationTitle("Edit source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            await model.updateDetails(of: source, title: title, author: author, edition: edition)
                            dismiss()
                        }
                    }
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                title = source.title
                author = source.author ?? ""
                edition = source.edition ?? ""
            }
        }
    }
}
