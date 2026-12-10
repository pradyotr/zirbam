import SwiftUI
import ZirbamCore

/// Connect Claude and/or OpenAI with an API key, and choose models.
struct SettingsView: View {
    @EnvironmentObject private var settings: ProviderSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                ForEach(ProviderKind.allCases) { kind in
                    ProviderSection(kind: kind)
                }
                if settings.connectedKinds.count > 1 {
                    Section {
                        Picker("Answer with", selection: $settings.answerProvider) {
                            ForEach(settings.connectedKinds) { kind in
                                Text(kind.displayName).tag(Optional(kind))
                            }
                        }
                    } footer: {
                        Text("The default for new questions. You can switch for each question.")
                    }
                }
                if !settings.connectedKinds.isEmpty {
                    Section {
                        NavigationLink("Test the connection") { ProviderTestView() }
                    }
                }
                Section {
                } footer: {
                    Text("Keys are stored in the iOS Keychain on this iPhone only. A key is sent only to its own provider. Each question is billed to your account with that provider.")
                }
            }
            .navigationTitle("LLM connections")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct ProviderSection: View {
    let kind: ProviderKind
    @EnvironmentObject private var settings: ProviderSettings
    @Environment(\.openURL) private var openURL
    @State private var typedKey = ""
    @State private var showingTypedKey = false
    @State private var errorText: String?
    @State private var confirmRemove = false

    private var isConnected: Bool { settings.connected.contains(kind) }
    private var isBusy: Bool { settings.busy.contains(kind) }
    private var models: [LLMModel] { settings.models[kind] ?? [] }

    var body: some View {
        Section {
            if isConnected {
                Label("Connected", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                modelPicker("Answer model", selection: settings.answerModel(for: kind)) {
                    settings.setAnswerModel($0, for: kind)
                }
                modelPicker("Helper model", selection: settings.helperModel(for: kind)) {
                    settings.setHelperModel($0, for: kind)
                }
                Button {
                    Task { await run { try await settings.refreshModels(kind) } }
                } label: {
                    Label("Refresh model list", systemImage: "arrow.clockwise")
                }
                .disabled(isBusy)
                Button("Remove key", role: .destructive) { confirmRemove = true }
            } else {
                Button {
                    openURL(kind.keyPageURL)
                } label: {
                    Label("1. Create a key at \(kind.companyName)", systemImage: "safari")
                }
                HStack {
                    Text("2. Copy it, then")
                    Spacer()
                    PasteButton(payloadType: String.self) { strings in
                        let pasted = strings.first ?? ""
                        Task { @MainActor in await connect(pasted) }
                    }
                    .labelStyle(.titleAndIcon)
                    .disabled(isBusy)
                }
                if showingTypedKey {
                    SecureField("Paste or type the key", text: $typedKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Connect") { Task { await connect(typedKey) } }
                        .disabled(typedKey.isEmpty || isBusy)
                } else {
                    Button("Enter key another way") { showingTypedKey = true }
                        .font(.footnote)
                }
            }
            if isBusy {
                HStack {
                    ProgressView()
                    Text("Checking with \(kind.companyName)…").foregroundStyle(.secondary)
                }
            }
            if let errorText {
                Text(errorText)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } header: {
            Text(kind.displayName)
        } footer: {
            if isConnected {
                Text("The helper model does small, cheap steps such as finding other spellings of your search words.")
            } else {
                Text("You need an API key from \(kind.companyName) (a ChatGPT or Claude subscription doesn't include one). API use is billed per question by \(kind.companyName).")
            }
        }
        .confirmationDialog("Remove the \(kind.companyName) key from this iPhone?", isPresented: $confirmRemove,
                            titleVisibility: .visible) {
            Button("Remove key", role: .destructive) { settings.disconnect(kind) }
        }
    }

    private func modelPicker(_ title: String, selection: String?, onChange: @escaping (String) -> Void) -> some View {
        Picker(title, selection: Binding(get: { selection ?? "" }, set: { onChange($0) })) {
            if selection == nil { Text("Choose…").tag("") }
            ForEach(models) { model in
                Text(model.displayName).tag(model.id)
            }
        }
    }

    private func connect(_ raw: String) async {
        await run {
            try await settings.connect(kind, rawKey: raw)
            typedKey = ""
            showingTypedKey = false
        }
    }

    private func run(_ action: () async throws -> Void) async {
        errorText = nil
        do {
            try await action()
        } catch {
            errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
