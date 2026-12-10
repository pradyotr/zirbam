import Foundation
import ZirbamCore

/// One question and its answer.
struct Turn: Identifiable, Equatable {
    enum Stage: Equatable {
        case expanding
        case searching([String])
        case answering(passageCount: Int)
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
    @Published var chosenProvider: ProviderKind?
    private var task: Task<Void, Never>?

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
        ask(turn.question, library: library, service: service, settings: settings)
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
