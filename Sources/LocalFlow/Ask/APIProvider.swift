import Foundation
import Security

/// Whose API a pasted key is for. Read from how the key starts; the key is only ever sent
/// to that provider's own address.
enum APIProvider: String, CaseIterable, Sendable {
    case anthropic
    case openAI
    case openRouter
    case google
    case groq
    case xAI

    /// Used when Anthropic's model list can't be read and nothing was picked yet.
    static let anthropicFallbackModel = "claude-sonnet-5-5"
    static let anthropicVersion = "2023-06-01"

    /// Longest prefix first, so `sk-ant-` and `sk-or-` win over OpenAI's plain `sk-`.
    private static let prefixes: [(String, APIProvider)] = [
        ("sk-ant-", .anthropic), ("sk-or-", .openRouter), ("sk-", .openAI),
        ("AIza", .google), ("gsk_", .groq), ("xai-", .xAI),
    ]

    static func detect(key: String) -> APIProvider? {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return prefixes.first { key.hasPrefix($0.0) }?.1
    }

    /// The key as it's shown once saved: its provider prefix and last four characters.
    static func masked(_ key: String) -> String {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.count > 12 else { return "…" }
        let prefix = prefixes.first { key.hasPrefix($0.0) }?.0 ?? ""
        return prefix + "…" + key.suffix(4)
    }

    var name: String {
        switch self {
        case .anthropic: return "Anthropic"
        case .openAI: return "OpenAI"
        case .openRouter: return "OpenRouter"
        case .google: return "Google"
        case .groq: return "Groq"
        case .xAI: return "xAI"
        }
    }

    /// Where every request goes. Fixed per provider; nothing from the key or the user.
    var baseURL: String {
        switch self {
        case .anthropic: return "https://api.anthropic.com/v1"
        case .openAI: return "https://api.openai.com/v1"
        case .openRouter: return "https://openrouter.ai/api/v1"
        case .google: return "https://generativelanguage.googleapis.com/v1beta/openai"
        case .groq: return "https://api.groq.com/openai/v1"
        case .xAI: return "https://api.x.ai/v1"
        }
    }

    /// Anthropic has its own message format; the rest speak OpenAI's.
    var speaksAnthropic: Bool { self == .anthropic }

    func authorize(_ request: inout URLRequest, key: String) {
        if speaksAnthropic {
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue(Self.anthropicVersion, forHTTPHeaderField: "anthropic-version")
        } else {
            request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        }
    }

    func modelsRequest(key: String) -> URLRequest {
        let address = baseURL + (speaksAnthropic ? "/models?limit=1000" : "/models")
        var request = URLRequest(url: URL(string: address)!, timeoutInterval: 20)
        authorize(&request, key: key)
        return request
    }

    private struct ModelList: Decodable {
        struct Model: Decodable { let id: String }
        let data: [Model]
    }

    /// The model ids in a models answer, as they're sent back when asking.
    func models(from data: Data) throws -> [String] {
        try JSONDecoder().decode(ModelList.self, from: data).data.map { model in
            self == .google && model.id.hasPrefix("models/") ? String(model.id.dropFirst("models/".count)) : model.id
        }
    }

    /// Sonnet when the provider has it (the newest first, as lists come newest first),
    /// else the first model listed.
    func preferredModel(in models: [String]) -> String? {
        if models.contains(Self.anthropicFallbackModel) { return Self.anthropicFallbackModel }
        return models.first { $0.lowercased().contains("sonnet") } ?? models.first
    }
}

/// Where the API key is kept: the keychain in the app, memory in tests.
protocol APIKeyStore: Sendable {
    func key() -> String?
    func save(_ key: String) throws
    /// Removing one that isn't there is fine.
    func remove() throws
}

/// One generic password in the user's keychain: service "LocalFlow API key".
struct KeychainAPIKeyStore: APIKeyStore {
    static let service = "LocalFlow API key"
    static let account = "ask"
    /// Only while the Mac is unlocked, and never moved to another Mac by a backup or migration.
    static let accessible = kSecAttrAccessibleWhenUnlockedThisDeviceOnly

    func key() -> String? {
        let search = query.merging([kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]) { _, new in new }
        var result: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func save(_ key: String) throws {
        let data = Data(key.utf8)
        let changes: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: Self.accessible]
        let updated = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        guard updated == errSecItemNotFound else {
            guard updated == errSecSuccess else { throw AskError.api("couldn't save the key in the Keychain (\(updated))") }
            return
        }
        let item = query.merging([kSecValueData as String: data, kSecAttrAccessible as String: Self.accessible,
                                  kSecAttrLabel as String: "LocalFlow Ask API key"]) { _, new in new }
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else { throw AskError.api("couldn't save the key in the Keychain (\(added))") }
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw AskError.api("couldn't remove the key from the Keychain (\(status))")
        }
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: Self.account]
    }
}

/// For tests.
final class MemoryAPIKeyStore: APIKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?

    func key() -> String? { lock.withLock { stored } }
    func save(_ key: String) throws { lock.withLock { stored = key } }
    func remove() throws { lock.withLock { stored = nil } }
}
