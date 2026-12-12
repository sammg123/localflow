import Foundation

/// The requests Ask sends on an API key, built from the same question body every engine
/// gets: its system prompt, the chat so far, and the newest question with its screenshot.
enum APIRequests {
    /// Answers are told to stay under 120 words; this leaves room for code blocks.
    static let maxTokens = 2048
    static let timeout: TimeInterval = 120

    static func answer(_ body: OllamaChatBody, provider: APIProvider, model: String, key: String) throws -> URLRequest {
        let path = provider.speaksAnthropic ? "/messages" : "/chat/completions"
        var request = URLRequest(url: URL(string: provider.baseURL + path)!, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        provider.authorize(&request, key: key)
        let payload = provider.speaksAnthropic ? anthropic(body, model: model) : openAI(body, model: model)
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return request
    }

    /// The picture's type, from its first bytes (screenshots are PNG; JPEG just in case).
    static func mediaType(ofBase64 base64: String) -> String {
        base64.hasPrefix("/9j/") ? "image/jpeg" : "image/png"
    }

    private static func anthropic(_ body: OllamaChatBody, model: String) -> [String: Any] {
        let system = body.messages.filter { $0.role == "system" }.map(\.content).joined(separator: "\n\n")
        let messages: [[String: Any]] = body.messages.filter { $0.role != "system" }.map { message in
            let images: [[String: Any]] = (message.images ?? []).map { image in
                ["type": "image", "source": ["type": "base64", "media_type": mediaType(ofBase64: image), "data": image]]
            }
            return ["role": message.role, "content": images + [["type": "text", "text": message.content]]]
        }
        return ["model": model, "max_tokens": maxTokens, "stream": true, "system": system, "messages": messages]
    }

    private static func openAI(_ body: OllamaChatBody, model: String) -> [String: Any] {
        let messages: [[String: Any]] = body.messages.map { message in
            guard let images = message.images, !images.isEmpty else {
                return ["role": message.role, "content": message.content]
            }
            let pictures: [[String: Any]] = images.map { image in
                ["type": "image_url", "image_url": ["url": "data:\(mediaType(ofBase64: image));base64,\(image)"]]
            }
            return ["role": message.role, "content": [["type": "text", "text": message.content]] + pictures]
        }
        return ["model": model, "stream": true, "messages": messages]
    }
}

/// One line of a provider's server-sent event stream.
enum APIStreamEvent: Equatable {
    case token(String)
    case done
    case failed(String)

    /// Nil for lines that carry nothing to show (event names, pings, blank lines).
    static func parse(line: String, provider: APIProvider) -> APIStreamEvent? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return .done }
        guard let data = payload.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let error = object["error"] as? [String: Any] {
            return .failed((error["message"] as? String) ?? "the stream stopped with an error")
        }
        if provider.speaksAnthropic {
            switch object["type"] as? String {
            case "content_block_delta":
                let delta = object["delta"] as? [String: Any]
                return (delta?["text"] as? String).map(APIStreamEvent.token)
            case "message_stop":
                return .done
            default:
                return nil
            }
        }
        let choice = (object["choices"] as? [[String: Any]])?.first
        let delta = choice?["delta"] as? [String: Any]
        return (delta?["content"] as? String).map(APIStreamEvent.token)
    }
}

/// A provider's own words, made safe to show: some echo part of a key back.
enum APIRedaction {
    static let maxLength = 200
    /// A run this long of key-like characters is never shown.
    private static let keyLike = try! NSRegularExpression(pattern: #"[A-Za-z0-9_\-*]{20,}"#)

    static func clean(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        let masked = keyLike.stringByReplacingMatches(in: text, range: range, withTemplate: "…")
        return String(masked.prefix(maxLength))
    }
}

extension AskError {
    /// From a provider's failed answer: a turned-down key, or the provider's own words.
    static func fromAPI(status: Int, body: Data, provider: APIProvider) -> AskError {
        if status == 401 || status == 403 { return .apiKeyRejected(provider.name) }
        let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        let message = (object?["error"] as? [String: Any])?["message"] as? String
        return .api(message.map(APIRedaction.clean) ?? "the server answered \(status)")
    }
}

/// Refuses redirects, so the key in a header never follows one to another address.
final class APINoRedirects: NSObject, URLSessionTaskDelegate {
    static let session = URLSession(configuration: .ephemeral, delegate: APINoRedirects(), delegateQueue: nil)

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

/// Answers Ask with the user's own API key, sent only to that key's provider. Billed to
/// that account per question. The key is read from the Keychain for each answer.
struct APIClient: AskModelClient {
    private let provider: APIProvider?
    private let model: String
    private let store: APIKeyStore
    private let session: URLSession

    /// Past this an answer is cut off: no real one is anywhere near it.
    static let maxAnswerLength = 200_000

    init(provider: APIProvider?, model: String, store: APIKeyStore = KeychainAPIKeyStore(),
         session: URLSession = APINoRedirects.session) {
        self.provider = provider
        self.model = model
        self.store = store
        self.session = session
    }

    /// Nothing to warm: the model runs at the provider.
    func preload(model: String) async {}

    func stream(_ body: OllamaChatBody) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached {
                do {
                    try await run(body) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ body: OllamaChatBody, yield: (String) -> Void) async throws {
        guard let key = store.key(), let provider, APIProvider.detect(key: key) == provider else {
            throw AskError.apiKeyMissing
        }
        let request = try APIRequests.answer(body, provider: provider, model: model, key: key)
        let (bytes, response) = try await session.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var data = Data()
            for try await byte in bytes { data.append(byte); if data.count > 16_384 { break } }
            throw AskError.fromAPI(status: status, body: data, provider: provider)
        }
        var length = 0
        for try await line in bytes.lines {
            try Task.checkCancellation()
            switch APIStreamEvent.parse(line: line, provider: provider) {
            case .token(let text)?:
                length += text.count
                guard length <= Self.maxAnswerLength else { return }
                yield(text)
            case .done?: return
            case .failed(let message)?: throw AskError.api(APIRedaction.clean(message))
            case nil: continue
            }
        }
    }

    /// Checks a key by fetching its provider's model list. Throws the provider's reason
    /// when it's turned down.
    static func models(provider: APIProvider, key: String,
                       session: URLSession = APINoRedirects.session) async throws -> [String] {
        let (data, response) = try await session.data(for: provider.modelsRequest(key: key))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw AskError.fromAPI(status: status, body: data, provider: provider) }
        return try provider.models(from: data)
    }
}
