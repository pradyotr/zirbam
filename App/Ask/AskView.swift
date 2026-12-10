import SwiftUI
import ZirbamCore

/// The chat screen: ask questions of the current library.
struct AskView: View {
    @EnvironmentObject private var library: LibraryModel
    @EnvironmentObject private var settings: ProviderSettings
    @EnvironmentObject private var conversation: ConversationModel
    @State private var draft = ""
    @State private var showingSettings = false
    @State private var openCitation: AnswerCitation?
    @FocusState private var inputFocused: Bool

    private var readySources: Int { library.sources.filter { $0.status == .ready }.count }
    private var currentKind: ProviderKind? { conversation.provider(settings: settings) }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        if conversation.turns.isEmpty {
                            emptyState
                        }
                        ForEach(conversation.turns) { turn in
                            TurnView(turn: turn, onCitation: { openCitation = $0 }, onRetry: { retry(turn) })
                                .id(turn.id)
                        }
                    }
                    .padding()
                }
                .defaultScrollAnchor(.bottom)
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: conversation.turns.last?.answer.text) {
                    if let id = conversation.turns.last?.id {
                        proxy.scrollTo(id, anchor: .bottom)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { inputBar }
            .navigationTitle(library.currentLibrary?.name ?? "Ask")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        conversation.clear()
                    } label: {
                        Label("New chat", systemImage: "square.and.pencil")
                    }
                    .disabled(conversation.turns.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) { providerMenu }
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView().environmentObject(settings)
            }
            .sheet(item: $openCitation) { citation in
                CitationSheet(citation: citation)
                    .environmentObject(library)
            }
        }
    }

    // MARK: Pieces

    @ViewBuilder
    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ask your library")
                .font(.title2.bold())
            if readySources == 0 {
                Text("“\(library.currentLibrary?.name ?? "This library")” has no imported sources yet. Add PDFs in the Library tab.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Answers come only from the \(readySources) source\(readySources == 1 ? "" : "s") in “\(library.currentLibrary?.name ?? "")”, with the exact passages quoted. Tap a number to see the quote and open the page.")
                    .foregroundStyle(.secondary)
            }
            if conversation.usesChatApp(settings: settings) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Answering through the Claude app", systemImage: "arrow.left.arrow.right")
                        .font(.subheadline.weight(.semibold))
                    Text("Zirbam searches your library and copies a prompt. Paste it in Claude, send, then copy Claude's whole reply and paste it back here. Zirbam checks every quote. Your Claude plan covers it; no API key needed.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("Tip: search uses the words in your question, so add other spellings, e.g. “Herath / Shivaratri”.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if settings.connected.isEmpty {
                        Button("Or connect an API key for one-tap answers") { showingSettings = true }
                            .font(.footnote)
                    }
                }
                .padding(12)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(.top, 40)
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Ask a question", text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .focused($inputFocused)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
            if conversation.isRunning {
                Button {
                    conversation.stop()
                } label: {
                    Image(systemName: "stop.circle.fill").font(.system(size: 30))
                }
                .accessibilityLabel("Stop")
            } else {
                Button {
                    send()
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 30))
                }
                .disabled(!canSend)
                .accessibilityLabel("Send")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var providerMenu: some View {
        Menu {
            Button {
                conversation.useChatApp = true
            } label: {
                if conversation.usesChatApp(settings: settings) {
                    Label("Claude app (copy & paste, your plan)", systemImage: "checkmark")
                } else {
                    Text("Claude app (copy & paste, your plan)")
                }
            }
            ForEach(settings.connectedKinds) { kind in
                Button {
                    conversation.chosenProvider = kind
                } label: {
                    let model = settings.answerModel(for: kind) ?? "no model"
                    if kind == currentKind && !conversation.usesChatApp(settings: settings) {
                        Label("\(kind.displayName) · \(model)", systemImage: "checkmark")
                    } else {
                        Text("\(kind.displayName) · \(model)")
                    }
                }
            }
            Button {
                showingSettings = true
            } label: {
                Label("LLM connections…", systemImage: "gearshape")
            }
        } label: {
            Label(conversation.usesChatApp(settings: settings) ? "Claude app" : (currentKind?.displayName ?? "Connect"),
                  systemImage: "cpu")
                .labelStyle(.titleAndIcon)
                .font(.subheadline)
        }
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (currentKind != nil || conversation.usesChatApp(settings: settings))
            && library.currentLibrary != nil && library.service != nil
    }

    private func send() {
        guard let current = library.currentLibrary, let service = library.service else { return }
        if conversation.usesChatApp(settings: settings) {
            conversation.askInChatApp(draft, library: current, service: service)
        } else {
            conversation.ask(draft, library: current, service: service, settings: settings)
        }
        draft = ""
        inputFocused = false
    }

    private func retry(_ turn: Turn) {
        guard let current = library.currentLibrary, let service = library.service else { return }
        conversation.retry(turn, library: current, service: service, settings: settings)
    }
}
