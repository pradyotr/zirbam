import SwiftUI
import ZirbamCore

/// One question and its answer, with highlighted cited claims, citation numbers and the source list.
struct TurnView: View {
    let turn: Turn
    let onCitation: (AnswerCitation) -> Void
    let onRetry: () -> Void
    @EnvironmentObject private var conversation: ConversationModel
    @Environment(\.openURL) private var openURL
    @State private var showingPassages = false

    private var numbers: [Int64: Int] { turn.citationNumbers }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(turn.question)
                .font(.body.weight(.semibold))
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))

            if !turn.answer.segments.isEmpty {
                Text(answerText)
                    .textSelection(.enabled)
                    .environment(\.openURL, OpenURLAction { url in
                        openCitation(url)
                        return .handled
                    })
            }

            statusView

            if !turn.answer.citedPassages.isEmpty {
                sourcesList
            }

            if !turn.passages.isEmpty, !turn.isRunning {
                DisclosureGroup(isExpanded: $showingPassages) {
                    VStack(alignment: .leading, spacing: 10) {
                        if !turn.terms.isEmpty {
                            Text("Searched for: " + turn.terms.joined(separator: ", "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(turn.passages, id: \.passage.id) { hit in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(hit.sourceTitle).font(.caption).foregroundStyle(.tint)
                                PassageRow(passage: hit.passage, lineLimit: 4)
                            }
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    Text("\(turn.passages.count) passages were read")
                        .font(.caption)
                }
            }
        }
    }

    // MARK: Answer text

    /// Cited claims get a highlight and tappable [n] markers; long unsupported statements are dimmed.
    private var answerText: AttributedString {
        var result = AttributedString()
        for segment in turn.answer.segments {
            var part = Self.inlineMarkdown(segment.text)
            if !segment.citations.isEmpty {
                let highlight: Color = segment.hasOnlyUnverifiedQuotes ? Color.orange.opacity(0.18) : Color.yellow.opacity(0.28)
                part.backgroundColor = highlight
            } else if segment.isUnsupported {
                part.foregroundColor = Color.secondary
            }
            result += part
            var seen = Set<Int>()
            for citation in segment.citations {
                guard let number = numbers[citation.passage.id], seen.insert(number).inserted else { continue }
                var marker = AttributedString(" [\(number)\(citation.verified ? "" : "?")]")
                marker.link = URL(string: "zirbam-cite://\(citation.passage.id)?q=\(number)")
                marker.font = Font.caption.weight(.bold)
                let markerColor: Color = citation.verified ? Color.accentColor : Color.orange
                marker.foregroundColor = markerColor
                result += marker
            }
        }
        return result
    }

    private static func inlineMarkdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    private func openCitation(_ url: URL) {
        guard url.scheme == "zirbam-cite", let host = url.host, let passageID = Int64(host) else { return }
        // Prefer a verified quote from that passage.
        let candidates = turn.answer.citations.filter { $0.passage.id == passageID }
        if let citation = candidates.first(where: \.verified) ?? candidates.first {
            onCitation(citation)
        }
    }

    // MARK: Status

    @ViewBuilder
    private var statusView: some View {
        switch turn.stage {
        case .expanding:
            progress("Finding the words your sources might use…")
        case .searching(let terms):
            progress("Searching “\(turn.libraryName)” for " + terms.prefix(6).joined(separator: ", ") + (terms.count > 6 ? "…" : ""))
        case .answering(let count):
            if turn.answer.segments.isEmpty {
                progress("\(turn.provider.displayName) is reading \(count) passages…")
            }
        case .awaitingPaste:
            chatAppSteps
        case .done:
            if let outcome = turn.outcome { outcomeView(outcome) }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                Button("Try again", action: onRetry)
                    .font(.callout)
            }
        case .stopped:
            Text("Stopped.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// The three copy-and-paste steps for answering in the Claude app.
    private var chatAppSteps: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Prompt copied with \(turn.passages.count) passages from “\(turn.libraryName)”.", systemImage: "doc.on.clipboard")
                .font(.callout.weight(.semibold))
            Text("1. Open Claude, paste the prompt and send it.\n2. When Claude has answered, copy its whole reply (the copy button under the reply).\n3. Come back and tap Paste answer.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button {
                    openURL(URL(string: "https://claude.ai/new")!)
                } label: {
                    Label("Open Claude", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(.borderedProminent)
                PasteButton(payloadType: String.self) { strings in
                    let text = strings.joined(separator: "\n")
                    Task { @MainActor in conversation.submitPastedAnswer(text, to: turn.id) }
                }
                .labelStyle(.titleAndIcon)
            }
            Button("Copy prompt again") { conversation.copyPrompt(of: turn) }
                .font(.footnote)
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func outcomeView(_ outcome: AnswerOutcome) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if outcome.noPassagesFound {
                Label("Nothing in “\(turn.libraryName)” matched. Searched for: \(turn.terms.joined(separator: ", ")).",
                      systemImage: "magnifyingglass")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            switch outcome.stop {
            case .maxTokens:
                Label("The answer was cut off at the length limit.", systemImage: "scissors")
                    .font(.caption).foregroundStyle(.orange)
            case .refusal:
                Label("\(turn.provider.companyName) declined to answer this.", systemImage: "hand.raised")
                    .font(.caption).foregroundStyle(.orange)
            case .other(let reason):
                Label("Stopped early (\(reason)).", systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.orange)
            case .finished:
                EmptyView()
            }
            if turn.viaChatApp && !outcome.noPassagesFound {
                if turn.answer.citations.isEmpty {
                    Label("No [[P…]] citations were found in the pasted text. Was it Claude's whole reply to the Zirbam prompt?",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
                HStack(spacing: 12) {
                    PasteButton(payloadType: String.self) { strings in
                        let text = strings.joined(separator: "\n")
                        Task { @MainActor in conversation.submitPastedAnswer(text, to: turn.id) }
                    }
                    .labelStyle(.titleOnly)
                    .controlSize(.small)
                    Button("Copy prompt again") { conversation.copyPrompt(of: turn) }
                        .font(.caption)
                }
            }
            if !outcome.noPassagesFound {
                let unverified = turn.answer.citations.filter { !$0.verified }.count
                if unverified > 0 {
                    Label("\(unverified) quote\(unverified == 1 ? "" : "s") could not be found word for word in your sources (marked ?).",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
                if turn.answer.segments.contains(where: \.isUnsupported) {
                    Label("Grey text is not backed by a quote from your sources.", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(usageText(outcome))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func usageText(_ outcome: AnswerOutcome) -> String {
        if turn.viaChatApp { return "Answered in the Claude app · quotes checked by Zirbam" }
        let input = outcome.answerUsage.inputTokens + outcome.helperUsage.inputTokens
        let output = outcome.answerUsage.outputTokens + outcome.helperUsage.outputTokens
        return "\(turn.model) · \(input) tokens in, \(output) out"
    }

    // MARK: Sources

    private var sourcesList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sources")
                .font(.subheadline.weight(.semibold))
            ForEach(turn.answer.citedPassages) { first in
                let quotes = turn.answer.citations.filter { $0.passage.id == first.passage.id }
                Button {
                    onCitation(quotes.first(where: \.verified) ?? first)
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(numbers[first.passage.id] ?? 0)")
                            .font(.caption.weight(.bold))
                            .frame(width: 22, height: 22)
                            .background(Color.accentColor.opacity(0.15), in: Circle())
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(first.sourceTitle), \(first.passage.pageLabel)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                            ForEach(Array(Set(quotes.map(\.quote))).sorted(), id: \.self) { quote in
                                let verified = quotes.first { $0.quote == quote }?.verified ?? false
                                HStack(alignment: .top, spacing: 4) {
                                    Image(systemName: verified ? "checkmark.seal.fill" : "questionmark.circle")
                                        .foregroundStyle(verified ? .green : .orange)
                                    Text(quote.isEmpty ? "(referred to, no quote)" : "“\(quote)”")
                                        .foregroundStyle(.secondary)
                                        .lineLimit(4)
                                        .multilineTextAlignment(.leading)
                                }
                                .font(.caption)
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}
