import Foundation
import UIKit
import ZirbamCore

/// One question and its answer.
struct Turn: Identifiable, Equatable {
    enum Stage: Equatable {
        case expanding
        case searching([String])
        case answering(passageCount: Int)
        /// Chat-app mode: the prompt is on the clipboard; waiting for the user to paste Claude's reply.
        case awaitingPaste
        case done
        case failed(String)
        case stopped
    }

    let id = UUID()
    let question: String
    let libraryID: Int64
    let libraryName: String
    let provider: ProviderKind
    let model: String
    var stage: Stage = .expanding
    var terms: [String] = []
    var passages: [SearchHit] = []
    var answer = GroundedAnswer()
    var outcome: AnswerOutcome?
    /// Answered in a chat app (e.g. the Claude app on the user's plan) by copy and paste.
    var viaChatApp = false
    /// The prompt copied for the chat app.
    var chatPrompt: String?

    var isRunning: Bool {
        switch stage {
        case .expanding, .searching, .answering: return true
        default: return false
        }
    }

    /// Citation number for each cited passage, in order of first citation.
    var citationNumbers: [Int64: Int] {
        var numbers: [Int64: Int] = [:]
        for citation in answer.citedPassages { numbers[citation.passage.id] = numbers.count + 1 }
        return numbers
    }
}

/// The current conversation: questions asked against a library, answered by `AnswerEngine`.
/// Not saved between launches (yet).
@MainActor
final class ConversationModel: ObservableObject {
    @Published private(set) var turns: [Turn] = []
    /// Provider for the next question; nil means the default from settings.
    @Published var chosenProvider: ProviderKind? = nil {
        didSet { if chosenProvider != nil { useChatApp = false } }
    }
    /// Answer through the Claude app by copy and paste (no API key needed).
    @Published var useChatApp: Bool = UserDefaults.standard.bool(forKey: "useChatApp") {
        didSet { UserDefaults.standard.set(useChatApp, forKey: "useChatApp") }
    }
    private var task: Task<Void, Never>?

    /// True if the next question goes through the Claude app: chosen, or no API key is connected.
    func usesChatApp(settings: ProviderSettings) -> Bool {
        useChatApp || settings.connected.isEmpty
    }

    // MARK: Chat-app mode

    /// Searches the library with the question's own words, builds a self-contained prompt and copies it.
    func askInChatApp(_ rawQuestion: String, library: Library, service: LibraryService) {
        let question = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isRunning else { return }
        var turn = Turn(question: question, libraryID: library.id, libraryName: library.name,
                        provider: .anthropic, model: "Claude app")
        turn.viaChatApp = true
        turn.stage = .searching(QueryExpander.keywords(in: question))
        turns.append(turn)
        let turnID = turn.id
        let libraryID = library.id

        task = Task {
            do {
                let engine = AnswerEngine()
                let result = try await engine.retrieveWithoutModel(question: question) { terms, limit in
                    try await service.search(terms: terms, in: libraryID, limit: limit)
                }
                guard !result.hits.isEmpty else {
                    update(turnID) { turn in
                        turn.terms = result.terms
                        turn.outcome = AnswerOutcome(stop: .finished, noPassagesFound: true)
                        turn.stage = .done
                    }
                    return
                }
                let prompt = Prompts.chatAppPrompt(question: question, documents: result.hits.map(AnswerEngine.document))
                UIPasteboard.general.string = prompt
                update(turnID) { turn in
                    turn.terms = result.terms
                    turn.passages = result.hits
                    turn.chatPrompt = prompt
                    turn.stage = .awaitingPaste
                }
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                update(turnID) { $0.stage = .failed(message) }
            }
        }
    }

    func copyPrompt(of turn: Turn) {
        if let prompt = turn.chatPrompt { UIPasteboard.general.string = prompt }
    }

    /// Reads the reply pasted back from the chat app and verifies its quotes.
    func submitPastedAnswer(_ text: String, to turnID: UUID) {
        update(turnID) { turn in
            turn.answer = AnswerEngine.parsePastedAnswer(text, hits: turn.passages)
            turn.outcome = AnswerOutcome(stop: .finished)
            turn.stage = .done
        }
    }

    // MARK: API mode

    var isRunning: Bool { turns.last?.isRunning ?? false }

    func provider(settings: ProviderSettings) -> ProviderKind? {
        if let chosenProvider, settings.connected.contains(chosenProvider) { return chosenProvider }
        return settings.answerProvider ?? settings.connectedKinds.first
    }

    func ask(_ rawQuestion: String, library: Library, service: LibraryService, settings: ProviderSettings) {
        let question = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isRunning,
              let kind = provider(settings: settings), let provider = settings.provider(kind),
              let answerModel = settings.answerModel(for: kind), let helperModel = settings.helperModel(for: kind)
        else { return }

        let history = historyMessages(for: library.id)
        let turn = Turn(question: question, libraryID: library.id, libraryName: library.name, provider: kind, model: answerModel)
        turns.append(turn)
        let turnID = turn.id
        let libraryID = library.id

        let stream = AnswerEngine().run(
            question: question, history: history,
            models: AnswerModels(provider: provider, answerModel: answerModel, helperModel: helperModel),
            search: { terms, limit in try await service.search(terms: terms, in: libraryID, limit: limit) })

        task = Task {
            do {
                for try await update in stream {
                    apply(update, to: turnID)
                }
            } catch is CancellationError {
                update(turnID) { $0.stage = .stopped }
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                update(turnID) { turn in
                    turn.stage = Task.isCancelled ? .stopped : .failed(message)
                }
            }
            update(turnID) { turn in
                if turn.isRunning { turn.stage = .stopped }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    func retry(_ turn: Turn, library: Library, service: LibraryService, settings: ProviderSettings) {
        turns.removeAll { $0.id == turn.id }
        if turn.viaChatApp {
            askInChatApp(turn.question, library: library, service: service)
        } else {
            ask(turn.question, library: library, service: service, settings: settings)
        }
    }

    func clear() {
        stop()
        turns = []
    }

    // MARK: Private

    private func apply(_ update: AnswerUpdate, to id: UUID) {
        self.update(id) { turn in
            switch update {
            case .expanding:
                turn.stage = .expanding
            case .searching(let terms):
                turn.terms = terms
                turn.stage = .searching(terms)
            case .answering(let passages):
                turn.passages = passages
                turn.stage = .answering(passageCount: passages.count)
            case .answer(let answer):
                turn.answer = answer
            case .finished(let outcome):
                turn.outcome = outcome
                turn.stage = .done
            }
        }
    }

    private func update(_ id: UUID, _ change: (inout Turn) -> Void) {
        guard let index = turns.firstIndex(where: { $0.id == id }) else { return }
        change(&turns[index])
    }

    /// The last few finished turns on the same library, as plain text, so follow-up questions have context.
    private func historyMessages(for libraryID: Int64) -> [ChatMessage] {
        let finished = turns.filter { $0.libraryID == libraryID && $0.stage == .done && !$0.answer.text.isEmpty }
        return finished.suffix(3).flatMap { turn in
            [ChatMessage(role: .user, text: Prompts.question(turn.question)),
             ChatMessage(role: .assistant, text: turn.answer.text)]
        }
    }
}
