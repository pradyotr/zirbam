import PDFKit
import SwiftUI
import ZirbamCore

/// A cited quote: where it comes from, the whole passage, and the PDF page with the quote highlighted.
struct CitationSheet: View {
    let citation: AnswerCitation
    @EnvironmentObject private var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var fileURL: URL?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if citation.quote.isEmpty {
                        Text("The answer referred to this passage without quoting it.")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("“\(citation.quote)”")
                            .font(.body)
                            .textSelection(.enabled)
                        Label(citation.verified ? "Found word for word in your source"
                                                : "Not found word for word in this passage. Check it against the page.",
                              systemImage: citation.verified ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(citation.verified ? .green : .orange)
                    }
                } header: {
                    Text("Quote")
                }

                Section("Source") {
                    LabeledContent("Title", value: citation.sourceTitle)
                    LabeledContent("Page", value: citation.passage.pageLabel)
                    if let chapter = citation.passage.chapter {
                        LabeledContent("Section", value: chapter)
                    }
                    if let fileURL {
                        NavigationLink {
                            PDFPageScreen(url: fileURL, citation: citation)
                        } label: {
                            Label("Show in PDF", systemImage: "doc.text.magnifyingglass")
                        }
                    }
                }

                Section("Whole passage") {
                    Text(highlightedPassage)
                        .font(.callout)
                        .textSelection(.enabled)
                }
            }
            .navigationTitle("Citation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await loadFile() }
        }
    }

    /// The passage with the quote highlighted (if it can be located directly).
    private var highlightedPassage: AttributedString {
        var text = AttributedString(citation.passage.text)
        let firstPart = citation.quote.replacingOccurrences(of: "…", with: "...")
            .components(separatedBy: "...").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !firstPart.isEmpty, let range = text.range(of: firstPart, options: [.caseInsensitive, .diacriticInsensitive]) {
            text[range].backgroundColor = Color.yellow.opacity(0.4)
        }
        return text
    }

    private func loadFile() async {
        guard let service = library.service,
              let source = try? await service.source(id: citation.passage.sourceID),
              let fileName = source.fileName else { return }
        let url = await service.fileURL(fileName)
        if FileManager.default.fileExists(atPath: url.path) { fileURL = url }
    }
}

/// The PDF opened at the cited page, with the quote highlighted when it can be found on the page.
struct PDFPageScreen: View {
    let url: URL
    let citation: AnswerCitation
    @State private var found = true

    var body: some View {
        PDFKitView(url: url, firstPage: citation.passage.pageStart, lastPage: citation.passage.pageEnd,
                   quote: citation.quote, found: $found)
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(citation.passage.pageLabel)
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .top) {
                if !found {
                    Text("The quote couldn't be highlighted on this page; it may be split across lines or pages.")
                        .font(.caption)
                        .padding(8)
                        .frame(maxWidth: .infinity)
                        .background(.orange.opacity(0.15))
                }
            }
    }
}

struct PDFKitView: UIViewRepresentable {
    let url: URL
    /// 1-based page numbers.
    let firstPage: Int
    let lastPage: Int
    let quote: String
    @Binding var found: Bool

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        guard let document = PDFDocument(url: url) else { return view }
        view.document = document
        let selection = Self.find(quote, in: document, pages: (firstPage - 1)...(max(lastPage, firstPage) - 1))
        // Navigate after the view has been laid out, or PDFView ignores it.
        DispatchQueue.main.async {
            if let selection {
                selection.color = UIColor.systemYellow.withAlphaComponent(0.5)
                view.highlightedSelections = [selection]
                view.go(to: selection)
            } else if let page = document.page(at: firstPage - 1) {
                view.go(to: page)
                found = quote.isEmpty
            }
        }
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {}

    /// Looks for the quote on the cited pages. PDF text has line breaks and hyphenation where the stored
    /// passage doesn't, so words may be separated by any whitespace or a hyphen; shorter prefixes are
    /// tried if the whole quote isn't found.
    static func find(_ quote: String, in document: PDFDocument, pages: ClosedRange<Int>) -> PDFSelection? {
        let firstPart = quote.replacingOccurrences(of: "…", with: "...").components(separatedBy: "...").first ?? ""
        let words = firstPart.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return nil }
        for count in [min(words.count, 14), 8, 5, 3] where count <= words.count && count > 0 {
            let pattern = words.prefix(count).map { NSRegularExpression.escapedPattern(for: $0) }
                .joined(separator: "[\\s\\-\u{00AD}]+")
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            for index in pages where index >= 0 && index < document.pageCount {
                guard let page = document.page(at: index), let text = page.string else { continue }
                if let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)),
                   let selection = page.selection(for: match.range) {
                    return selection
                }
            }
        }
        return nil
    }
}
