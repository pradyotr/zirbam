import SwiftUI
import ZirbamCore

/// Sends a plain prompt (no sources) to check a connection and see streaming work.
struct ProviderTestView: View {
    @EnvironmentObject private var settings: ProviderSettings
    @State private var kind: ProviderKind?
    @State private var prompt = "In one sentence, what is Herath?"
    @State private var output = ""
    @State private var status = ""
    @State private var task: Task<Void, Never>?

    var body: some View {
        Form {
            Section {
                Picker("Provider", selection: $kind) {
                    ForEach(settings.connectedKinds) { kind in
                        Text(kind.displayName).tag(Optional(kind))
                    }
                }
                if let kind, let model = settings.answerModel(for: kind) {
                    LabeledContent("Model", value: model)
                }
                TextField("Prompt", text: $prompt, axis: .vertical)
                    .lineLimit(2...6)
                if task == nil {
                    Button("Send") { send() }
                        .disabled(kind == nil || prompt.trimmingCharacters(in: .whitespaces).isEmpty)
                } else {
                    Button("Stop", role: .destructive) {
                        task?.cancel()
                        task = nil
                        status = "Stopped."
                    }
                }
            } footer: {
                Text("This is a plain test of the connection: the answer does not use your library.")
            }
            if !output.isEmpty || !status.isEmpty {
                Section("Answer") {
                    if !output.isEmpty {
                        Text(output).textSelection(.enabled)
                    }
                    if !status.isEmpty {
                        Text(status)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Test connection")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if kind == nil { kind = settings.answerProvider ?? settings.connectedKinds.first } }
        .onDisappear { task?.cancel() }
    }

    private func send() {
        guard let kind, let provider = settings.provider(kind), let model = settings.answerModel(for: kind) else { return }
        output = ""
        status = "Waiting for \(kind.companyName)…"
        let request = LLMRequest(model: model, messages: [ChatMessage(role: .user, text: prompt)], maxTokens: 2000,
                                 effort: kind == .anthropic ? "low" : nil)
        let started = Date()
        task = Task {
            do {
                for try await event in provider.stream(request) {
                    switch event {
                    case .text(let piece):
                        output += piece
                        status = "Receiving…"
                    case .blockStart, .citation:
                        break
                    case .finished(let stop, let usage):
                        let seconds = String(format: "%.1f", Date().timeIntervalSince(started))
                        status = "\(describe(stop)) · \(usage.inputTokens) in / \(usage.outputTokens) out tokens · \(seconds)s"
                    }
                }
            } catch is CancellationError {
                status = "Stopped."
            } catch {
                status = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            task = nil
        }
    }

    private func describe(_ stop: StopReason) -> String {
        switch stop {
        case .finished: return "Done"
        case .maxTokens: return "Cut off at the length limit"
        case .refusal: return "The provider declined to answer"
        case .other(let reason): return "Stopped (\(reason))"
        }
    }
}
