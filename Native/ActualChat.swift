import Foundation
import Security

enum ChatFailure: LocalizedError {
    case setup, keychain, unauthorized, budget, busy, unavailable, interrupted

    var errorDescription: String? {
        switch self {
        case .setup: "Paste the complete pairing code from your chat server."
        case .keychain: "Couldn’t update the connection in Keychain. Unlock your device and try again."
        case .unauthorized: "The chat key was rejected. Reconnect in Settings."
        case .budget: "This chat server is linked to a different budget."
        case .busy: "Chat is busy. Wait a moment and try again."
        case .unavailable: "Couldn’t reach Hermes. Check your connection and try again."
        case .interrupted: "The reply ended early. Try asking again."
        }
    }
}

private final class ChatRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// A chat-only bearer and endpoint. Never send the Actual session or encryption password.
struct ActualChat: Sendable {
    let budget: String
    let endpoint: URL
    private let key: String

    init(code: String, budget: String) throws {
        let parts = code.split(whereSeparator: \.isWhitespace)
        guard !budget.isEmpty, parts.count == 2,
              let url = URL(string: String(parts[0])), url.scheme == "https",
              url.host != nil, url.user == nil, url.password == nil, url.query == nil,
              url.fragment == nil, url.path == "/native-chat",
              parts[1].utf8.count == 64, parts[1].allSatisfy(\.isHexDigit) else { throw ChatFailure.setup }
        self.budget = budget
        endpoint = url
        key = String(parts[1])
    }

    private static func query(_ budget: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "ActualNative.Chat",
         kSecAttrAccount as String: budget]
    }

    static func saved(for budget: String) -> Self? {
        var query = query(budget)
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let code = String(data: data, encoding: .utf8) else { return nil }
        return try? Self(code: code, budget: budget)
    }

    func save() throws {
        let match = Self.query(budget)
        let values: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: Data("\(endpoint.absoluteString) \(key)".utf8)
        ]
        var status = SecItemUpdate(match as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(match.merging(values) { _, value in value } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ChatFailure.keychain }
    }

    func forget() throws {
        let status = SecItemDelete(Self.query(budget) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ChatFailure.keychain }
    }

    private static let client: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 165
        config.timeoutIntervalForResource = 180
        return URLSession(configuration: config, delegate: ChatRedirectGuard(), delegateQueue: nil)
    }()

    private func open(_ body: [String: Any], status: Int) async throws -> URLSession.AsyncBytes {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await Self.client.bytes(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case status: return bytes
        case 401: throw ChatFailure.unauthorized
        case 403: throw ChatFailure.budget
        case 429: throw ChatFailure.busy
        default: throw ChatFailure.unavailable
        }
    }

    func check() async throws {
        _ = try await open(["budget": budget, "check": true], status: 204)
    }

    private struct Event: Decodable { let text: String?; let done: Bool? }

    func ask(_ question: String, session: UUID, receive: @MainActor @Sendable (String) -> Void) async throws {
        let bytes = try await open(["budget": budget, "session": session.uuidString, "question": question], status: 200)
        let decoder = JSONDecoder()
        var received = false
        try await withTaskCancellationHandler {
            for try await line in bytes.lines {
                try Task.checkCancellation()
                let event = try decoder.decode(Event.self, from: Data(line.utf8))
                if let text = event.text, !text.isEmpty {
                    received = true
                    await receive(text)
                }
                if let done = event.done {
                    guard done && received else { throw ChatFailure.interrupted }
                    return
                }
            }
            throw ChatFailure.interrupted
        } onCancel: { bytes.task.cancel() }
    }
}
