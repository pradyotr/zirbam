import Foundation

/// App-wide constants. Real modules (storage, search, providers) arrive in later steps.
public enum Zirbam {
    public static let name = "Zirbam"
    public static let tagline = "Answers only from the sources you give it."

    /// "0.1.0 (1)" style version string from an Info.plist dictionary.
    public static func versionString(info: [String: Any]?) -> String {
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}
