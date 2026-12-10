import SwiftUI
import ZirbamCore

/// A plain keyword search over the current library, for checking imports before the LLM is connected.
/// In step 4 the LLM supplies the alternative spellings; here the user types them.
struct SearchTestView: View {
    @EnvironmentObject private var model: LibraryModel
    @State private var query = ""
    @State private var hits: [SearchHit] = []
    @State private var searched = false

    var body: some View {
        List {
            Section {
                TextField("Herath, Shivaratri, Hara ratri", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { Task { await search() } }
            } footer: {
                Text("Separate alternative words or spellings with commas. A passage matching any of them is shown, best matches first. Accents are ignored; different spellings are not.")
            }
            if searched {
                Section(hits.isEmpty ? "No matches" : "\(hits.count) passages") {
                    ForEach(hits, id: \.passage.id) { hit in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(hit.sourceTitle)
                                .font(.caption)
                                .foregroundStyle(.tint)
                            PassageRow(passage: hit.passage, lineLimit: nil)
                        }
                    }
                }
            }
        }
        .navigationTitle("Keyword search")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func search() async {
        guard let service = model.service, let libraryID = model.currentLibraryID else { return }
        let terms = query.split(separator: ",").map { String($0) }
        hits = (try? await service.search(terms: terms, in: libraryID)) ?? []
        searched = true
    }
}
