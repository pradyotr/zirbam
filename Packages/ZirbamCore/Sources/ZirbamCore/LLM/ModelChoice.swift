import Foundation

/// Picks default models from a provider's list. The user can always choose another one.
public enum ModelChoice {
    private static let datedSuffix = try! NSRegularExpression(pattern: "-(19|20)\\d{2}-?\\d{2}-?\\d{2}$")
    private static let smallMarkers = ["mini", "nano", "lite", "haiku"]

    static func isDated(_ id: String) -> Bool {
        datedSuffix.firstMatch(in: id, range: NSRange(id.startIndex..., in: id)) != nil
    }

    static func isSmall(_ id: String) -> Bool {
        let lower = id.lowercased()
        return smallMarkers.contains { lower.contains($0) }
    }

    /// Model for answers: the provider's preferred one if offered; else the newest full-size, undated model.
    /// `models` must be newest first.
    public static func defaultAnswerModel(for kind: ProviderKind, in models: [LLMModel]) -> String? {
        if let preferred = kind.preferredAnswerModel, models.contains(where: { $0.id == preferred }) { return preferred }
        return models.first { !isSmall($0.id) && !isDated($0.id) }?.id
            ?? models.first { !isSmall($0.id) }?.id
            ?? models.first?.id
    }

    /// Cheap model for helper calls: the preferred one if offered; else the newest small, undated model;
    /// else the answer model.
    public static func defaultHelperModel(for kind: ProviderKind, in models: [LLMModel]) -> String? {
        if let preferred = kind.preferredHelperModel, models.contains(where: { $0.id == preferred }) { return preferred }
        let small = models.filter { isSmall($0.id) && !$0.id.lowercased().contains("nano") }
        return small.first { !isDated($0.id) }?.id ?? small.first?.id ?? defaultAnswerModel(for: kind, in: models)
    }

    /// Keeps `current` if it is still offered, otherwise falls back to `fallback`.
    public static func keep(_ current: String?, in models: [LLMModel], else fallback: String?) -> String? {
        if let current, models.contains(where: { $0.id == current }) { return current }
        return fallback
    }
}
