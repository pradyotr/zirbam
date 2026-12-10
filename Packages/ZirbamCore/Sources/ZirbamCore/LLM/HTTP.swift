import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Network transport, so providers can be tested without the network.
/// The app implements it with URLSession; tests use a fake.
public protocol HTTPClient: Sendable {
    /// Sends a request and returns the whole body.
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
    /// Sends a request and returns the body line by line, for server-sent events.
    /// Implementations may drop empty lines (URLSession's `lines` does); `SSEParser` doesn't need them.
    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>)
}

/// One server-sent event.
public struct SSEEvent: Equatable, Sendable {
    public var name: String?
    public var data: String
}

/// Turns SSE lines into events.
///
/// Both providers send exactly one `data:` line per event, so an event is emitted at each `data:` line
/// (with the most recent `event:` name). This works even when blank separator lines were dropped.
public struct SSEParser {
    private var pendingName: String?

    public init() {}

    public mutating func consume(_ line: String) -> SSEEvent? {
        if line.isEmpty || line.hasPrefix(":") {
            if line.isEmpty { pendingName = nil }
            return nil
        }
        let (field, value) = Self.split(line)
        switch field {
        case "event":
            pendingName = value
            return nil
        case "data":
            defer { pendingName = nil }
            return SSEEvent(name: pendingName, data: value)
        default:
            return nil
        }
    }

    private static func split(_ line: String) -> (String, String) {
        guard let colon = line.firstIndex(of: ":") else { return (line, "") }
        var value = line[line.index(after: colon)...]
        if value.first == " " { value = value.dropFirst() }
        return (String(line[..<colon]), String(value))
    }
}

/// Small helpers for reading JSON returned by the providers.
enum JSON {
    static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func object(_ text: String) -> [String: Any]? {
        object(Data(text.utf8))
    }

    static func body(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}

extension AsyncThrowingStream where Element == String, Failure == Error {
    /// Collects all lines (used to read an error body from a streaming request).
    func joined(limit: Int = 20_000) async -> String {
        var text = ""
        do {
            for try await line in self {
                text += line + "\n"
                if text.count > limit { break }
            }
        } catch {}
        return text
    }
}
