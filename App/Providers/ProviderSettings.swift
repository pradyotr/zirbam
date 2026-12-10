import Foundation
import ZirbamCore

/// Which providers are connected (have a working key), their model lists, and the user's model choices.
/// Keys are in the Keychain; everything else in UserDefaults.
@MainActor
final class ProviderSettings: ObservableObject {
    @Published private(set) var connected: Set<ProviderKind> = []
    @Published private(set) var models: [ProviderKind: [LLMModel]] = [:]
    @Published private(set) var busy: Set<ProviderKind> = []
    @Published var answerProvider: ProviderKind? = nil {
        didSet { defaults.set(answerProvider?.rawValue, forKey: "answerProvider") }
    }
    @Published private var answerModels: [ProviderKind: String] = [:]
    @Published private var helperModels: [ProviderKind: String] = [:]

    private let defaults = UserDefaults.standard
    private let http = URLSessionHTTPClient()

    init() {
        for kind in ProviderKind.allCases where KeychainStore.load(account: kind.rawValue) != nil {
            connected.insert(kind)
            if let data = defaults.data(forKey: "models.\(kind.rawValue)"),
               let list = try? JSONDecoder().decode([LLMModel].self, from: data) {
                models[kind] = list
            }
            answerModels[kind] = defaults.string(forKey: "answerModel.\(kind.rawValue)")
            helperModels[kind] = defaults.string(forKey: "helperModel.\(kind.rawValue)")
        }
        let saved = defaults.string(forKey: "answerProvider").flatMap(ProviderKind.init(rawValue:))
        answerProvider = saved.flatMap { connected.contains($0) ? $0 : nil } ?? ProviderKind.allCases.first { connected.contains($0) }
    }

    // MARK: Access

    func provider(_ kind: ProviderKind) -> LLMProvider? {
        guard let key = KeychainStore.load(account: kind.rawValue) else { return nil }
        return Providers.make(kind, apiKey: key, http: http)
    }

    /// The model used for answers with this provider.
    func answerModel(for kind: ProviderKind) -> String? {
        answerModels[kind] ?? ModelChoice.defaultAnswerModel(for: kind, in: models[kind] ?? [])
    }

    /// The cheap model used for helper calls (query expansion) with this provider.
    func helperModel(for kind: ProviderKind) -> String? {
        helperModels[kind] ?? ModelChoice.defaultHelperModel(for: kind, in: models[kind] ?? [])
    }

    func setAnswerModel(_ id: String, for kind: ProviderKind) {
        answerModels[kind] = id
        defaults.set(id, forKey: "answerModel.\(kind.rawValue)")
    }

    func setHelperModel(_ id: String, for kind: ProviderKind) {
        helperModels[kind] = id
        defaults.set(id, forKey: "helperModel.\(kind.rawValue)")
    }

    var connectedKinds: [ProviderKind] {
        ProviderKind.allCases.filter { connected.contains($0) }
    }

    // MARK: Connecting

    enum ConnectError: LocalizedError {
        case wrongShape(ProviderKind)
        case otherProvider(expected: ProviderKind, actual: ProviderKind)
        case noModels(ProviderKind)

        var errorDescription: String? {
            switch self {
            case .wrongShape(let kind):
                let prefix = kind == .anthropic ? "sk-ant-" : "sk-"
                return "That doesn't look like a complete \(kind.companyName) API key (they start with “\(prefix)”). Copy the whole key and try again."
            case .otherProvider(let expected, let actual):
                return "That looks like an \(actual.companyName) key. Paste it under \(actual.displayName) instead of \(expected.displayName)."
            case .noModels(let kind):
                return "The key works, but \(kind.companyName) lists no usable models for it."
            }
        }
    }

    /// Checks a pasted key with a real call, then stores it and the model list.
    func connect(_ kind: ProviderKind, rawKey: String) async throws {
        guard let key = kind.normalizedKey(rawKey) else {
            if let other = ProviderKind.guess(forKey: rawKey), other != kind {
                throw ConnectError.otherProvider(expected: kind, actual: other)
            }
            throw ConnectError.wrongShape(kind)
        }
        busy.insert(kind)
        defer { busy.remove(kind) }
        let list = try await Providers.make(kind, apiKey: key, http: http).listModels()
        guard !list.isEmpty else { throw ConnectError.noModels(kind) }
        try KeychainStore.save(key, account: kind.rawValue)
        connected.insert(kind)
        store(list, for: kind)
        if answerProvider == nil { answerProvider = kind }
    }

    func refreshModels(_ kind: ProviderKind) async throws {
        guard let provider = provider(kind) else { return }
        busy.insert(kind)
        defer { busy.remove(kind) }
        store(try await provider.listModels(), for: kind)
    }

    func disconnect(_ kind: ProviderKind) {
        KeychainStore.delete(account: kind.rawValue)
        connected.remove(kind)
        models[kind] = nil
        for prefix in ["models", "answerModel", "helperModel"] {
            defaults.removeObject(forKey: "\(prefix).\(kind.rawValue)")
        }
        answerModels[kind] = nil
        helperModels[kind] = nil
        if answerProvider == kind { answerProvider = connectedKinds.first }
    }

    private func store(_ list: [LLMModel], for kind: ProviderKind) {
        models[kind] = list
        if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: "models.\(kind.rawValue)") }
        // Drop choices for models that are no longer offered.
        if let chosen = answerModels[kind], !list.contains(where: { $0.id == chosen }) {
            answerModels[kind] = nil
            defaults.removeObject(forKey: "answerModel.\(kind.rawValue)")
        }
        if let chosen = helperModels[kind], !list.contains(where: { $0.id == chosen }) {
            helperModels[kind] = nil
            defaults.removeObject(forKey: "helperModel.\(kind.rawValue)")
        }
    }
}
