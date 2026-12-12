import Foundation
import Testing
@testable import LocalFlow

@Suite("Ask on your own API key")
struct APIKeyAskTests {
    private let picture = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A]).base64EncodedString()

    private var body: OllamaChatBody {
        OllamaChatBody.ask(model: "claude-sonnet-5-5", question: "what about the second one?",
                           imageBase64: picture,
                           history: [AskTurn(question: "which is biggest?", answer: "The first bar, at 42.")],
                           memory: "Projects: Northwind")
    }

    private func json(_ request: URLRequest) throws -> [String: Any] {
        let data = try #require(request.httpBody)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: Which provider

    @Test("the provider is read from how the key starts", arguments: [
        ("sk-ant-api03-abc", APIProvider.anthropic),
        ("sk-or-v1-abc", APIProvider.openRouter),
        ("sk-proj-abc", APIProvider.openAI),
        ("sk-abc", APIProvider.openAI),
        ("AIzaSyAbc", APIProvider.google),
        ("gsk_abc", APIProvider.groq),
        ("xai-abc", APIProvider.xAI),
        ("  sk-ant-api03-abc\n", APIProvider.anthropic),
    ])
    func detect(key: String, provider: APIProvider) {
        #expect(APIProvider.detect(key: key) == provider)
    }

    @Test("a key that matches no provider isn't guessed at")
    func unknownKey() {
        #expect(APIProvider.detect(key: "hello") == nil)
        #expect(APIProvider.detect(key: "") == nil)
    }

    @Test("a saved key is shown by its start and last four characters only")
    func masked() {
        #expect(APIProvider.masked("sk-ant-api03-abcdefghijklmnop1234") == "sk-ant-…1234")
        #expect(APIProvider.masked("short") == "…")
    }

    // MARK: Models

    @Test("the model list is read from the provider's answer, without Google's models/ prefix")
    func modelList() throws {
        let anthropic = Data(#"{"data":[{"id":"claude-opus-5-5"},{"id":"claude-sonnet-5-5"}],"has_more":false}"#.utf8)
        #expect(try APIProvider.anthropic.models(from: anthropic) == ["claude-opus-5-5", "claude-sonnet-5-5"])
        let google = Data(#"{"data":[{"id":"models/gemini-3-flash"}]}"#.utf8)
        #expect(try APIProvider.google.models(from: google) == ["gemini-3-flash"])
    }

    @Test("Sonnet is picked first when the provider has it")
    func preferred() {
        #expect(APIProvider.anthropic.preferredModel(in: ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"])
                == "claude-sonnet-5-5")
        #expect(APIProvider.anthropic.preferredModel(in: ["claude-opus-5-5", "claude-sonnet-4-5"]) == "claude-sonnet-4-5")
        #expect(APIProvider.openRouter.preferredModel(in: ["openai/gpt-x", "anthropic/claude-sonnet-5.5"])
                == "anthropic/claude-sonnet-5.5")
        #expect(APIProvider.openAI.preferredModel(in: ["gpt-a", "gpt-b"]) == "gpt-a")
        #expect(APIProvider.openAI.preferredModel(in: []) == nil)
    }

    @Test("the model list is asked for with the key, from the provider's own address")
    func modelsRequest() {
        let anthropic = APIProvider.anthropic.modelsRequest(key: "sk-ant-k")
        #expect(anthropic.url?.absoluteString == "https://api.anthropic.com/v1/models?limit=1000")
        #expect(anthropic.value(forHTTPHeaderField: "x-api-key") == "sk-ant-k")
        #expect(anthropic.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        let openAI = APIProvider.openAI.modelsRequest(key: "sk-k")
        #expect(openAI.url?.absoluteString == "https://api.openai.com/v1/models")
        #expect(openAI.value(forHTTPHeaderField: "Authorization") == "Bearer sk-k")
    }

    // MARK: Asking

    @Test("Anthropic: the system prompt apart, the chat so far, then the screenshot and the question")
    func anthropicRequest() throws {
        let request = try APIRequests.answer(body, provider: .anthropic, model: "claude-sonnet-5-5", key: "sk-ant-k")
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-ant-k")
        let sent = try json(request)
        #expect(sent["model"] as? String == "claude-sonnet-5-5")
        #expect(sent["stream"] as? Bool == true)
        #expect((sent["max_tokens"] as? Int ?? 0) > 0)
        #expect((sent["system"] as? String)?.contains("Projects: Northwind") == true)
        let messages = try #require(sent["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as? String } == ["user", "assistant", "user"])
        let last = try #require(messages.last?["content"] as? [[String: Any]])
        #expect(last.first?["type"] as? String == "image")
        let source = try #require(last.first?["source"] as? [String: Any])
        #expect(source["media_type"] as? String == "image/png")
        #expect(source["data"] as? String == picture)
        #expect(last.last?["text"] as? String == "what about the second one?")
    }

    @Test("OpenAI-style providers: one message list, the screenshot as a data URL")
    func openAIRequest() throws {
        let request = try APIRequests.answer(body, provider: .openRouter, model: "anthropic/claude-sonnet-5.5", key: "sk-or-k")
        #expect(request.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-or-k")
        let sent = try json(request)
        #expect(sent["stream"] as? Bool == true)
        let messages = try #require(sent["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as? String } == ["system", "user", "assistant", "user"])
        let parts = try #require(messages.last?["content"] as? [[String: Any]])
        #expect(parts.first?["text"] as? String == "what about the second one?")
        let image = try #require(parts.last?["image_url"] as? [String: Any])
        #expect(image["url"] as? String == "data:image/png;base64," + picture)
    }

    @Test("no picture means no image part")
    func noPicture() throws {
        let plain = OllamaChatBody.ask(model: "m", question: "hi", imageBase64: nil, sight: .nothing)
        let sent = try json(try APIRequests.answer(plain, provider: .anthropic, model: "m", key: "k"))
        let messages = try #require(sent["messages"] as? [[String: Any]])
        let content = try #require(messages.last?["content"] as? [[String: Any]])
        #expect(content.map { $0["type"] as? String } == ["text"])
    }

    @Test("streamed words are read from each provider's event lines")
    func streamLines() {
        let anthropic = #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hi"}}"#
        #expect(APIStreamEvent.parse(line: anthropic, provider: .anthropic) == .token("Hi"))
        #expect(APIStreamEvent.parse(line: #"data: {"type":"message_stop"}"#, provider: .anthropic) == .done)
        #expect(APIStreamEvent.parse(line: #"data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#,
                                     provider: .anthropic) == .failed("Overloaded"))
        #expect(APIStreamEvent.parse(line: "event: ping", provider: .anthropic) == nil)
        let openAI = #"data: {"choices":[{"index":0,"delta":{"content":"Hi"}}]}"#
        #expect(APIStreamEvent.parse(line: openAI, provider: .openAI) == .token("Hi"))
        #expect(APIStreamEvent.parse(line: "data: [DONE]", provider: .openAI) == .done)
        #expect(APIStreamEvent.parse(line: "", provider: .openAI) == nil)
    }

    @Test("a turned-down key, no credit and other failures say what happened")
    func failures() {
        #expect(AskError.fromAPI(status: 401, body: Data(), provider: .anthropic) == .apiKeyRejected("Anthropic"))
        #expect(AskError.fromAPI(status: 403, body: Data(), provider: .openAI) == .apiKeyRejected("OpenAI"))
        let credit = Data(#"{"type":"error","error":{"type":"invalid_request_error","message":"Your credit balance is too low."}}"#.utf8)
        #expect(AskError.fromAPI(status: 400, body: credit, provider: .anthropic) == .api("Your credit balance is too low."))
        let openAI = Data(#"{"error":{"message":"Rate limit reached","type":"requests"}}"#.utf8)
        #expect(AskError.fromAPI(status: 429, body: openAI, provider: .openAI) == .api("Rate limit reached"))
        #expect(AskError.fromAPI(status: 500, body: Data("oops".utf8), provider: .openAI) == .api("the server answered 500"))
        #expect(AskError.apiKeyMissing.message.contains("Settings"))
    }

    // MARK: Keeping the key

    @Test("the key is kept in the secret store, never in settings")
    func store() throws {
        let store = MemoryAPIKeyStore()
        #expect(store.key() == nil)
        try store.save("sk-ant-k")
        #expect(store.key() == "sk-ant-k")
        try store.remove()
        #expect(store.key() == nil)
    }

    // MARK: The agent

    @Test("with an Anthropic key the agent runs on it; with another provider's it stays on the Claude plan")
    func agentBackend() {
        #expect(AgentBackend.for(askEngine: .api, apiProvider: .anthropic) == .anthropicAPI)
        #expect(AgentBackend.for(askEngine: .api, apiProvider: .openAI) == .claudePlan)
        #expect(AgentBackend.for(askEngine: .api, apiProvider: nil) == .claudePlan)
    }

    @Test("on the API key Claude Code gets the key and its own folder, and nothing points elsewhere")
    func agentEnvironment() {
        let home = "/Users/me"
        let env = AgentInvocation.environment(home: home, user: "me", tmp: "/tmp/x",
                                              configDirectory: AgentBackend.anthropicAPI.configDirectory(home: home),
                                              toolFolder: nil, shell: "/bin/zsh", backend: .anthropicAPI,
                                              model: "claude-sonnet-5-5", apiKey: "sk-ant-k")
        #expect(env["ANTHROPIC_API_KEY"] == "sk-ant-k")
        #expect(env["ANTHROPIC_BASE_URL"] == nil)
        #expect(env["CLAUDE_CONFIG_DIR"] == "/Users/me/Library/Application Support/LocalFlow/claude-api")
        // Claude Code keeps the key for itself and strips it from every command the agent runs.
        #expect(env["CLAUDE_CODE_SUBPROCESS_ENV_SCRUB"] == "1")
    }

    @Test("a provider's error text never shows anything that looks like a key, and stays short")
    func redacted() {
        let echoed = Data(#"{"error":{"message":"Incorrect API key provided: sk-proj-abcdefghijklmnopqrstuvwxyz123456. You can find your key at platform."}}"#.utf8)
        guard case .api(let text) = AskError.fromAPI(status: 400, body: echoed, provider: .openAI) else {
            Issue.record("expected an api error")
            return
        }
        #expect(!text.contains("abcdefghijklmnopqrstuvwxyz"))
        #expect(text.contains("Incorrect API key provided"))
        #expect(APIRedaction.clean(String(repeating: "word ", count: 100)).count <= 200)
    }

    @Test("on the API key the agent uses Ask's API model")
    func agentModel() {
        #expect(Settings.agentModel(for: .anthropicAPI, claude: "claude-opus-5-5", local: "", askLocal: "",
                                    api: "claude-sonnet-5-5") == "claude-sonnet-5-5")
        #expect(Settings.agentModel(for: .anthropicAPI, claude: "claude-opus-5-5", local: "", askLocal: "", api: "")
                == APIProvider.anthropicFallbackModel)
    }
}

/// Answers every request with a canned status and body, and keeps the last request.
final class StubAPIProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var body = Data()
    nonisolated(unsafe) static var lastRequest: URLRequest?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lastRequest = request
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil,
                                       headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubAPIProtocol.self]
        return URLSession(configuration: config)
    }
}

@Suite("Ask on your own API key, over the network", .serialized)
struct APIClientStreamTests {
    private let body = OllamaChatBody.ask(model: "claude-sonnet-5-5", question: "hi", imageBase64: nil, sight: .nothing)

    private func collect(_ client: APIClient) async throws -> String {
        var answer = ""
        for try await chunk in client.stream(body) { answer += chunk }
        return answer
    }

    @Test("an Anthropic stream comes through word by word, sent with the saved key")
    func streams() async throws {
        StubAPIProtocol.status = 200
        StubAPIProtocol.body = Data("""
        event: message_start
        data: {"type":"message_start","message":{"id":"m"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hello"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":" there"}}

        event: message_stop
        data: {"type":"message_stop"}

        """.utf8)
        let store = MemoryAPIKeyStore()
        try store.save("sk-ant-k")
        let client = APIClient(provider: .anthropic, model: "claude-sonnet-5-5", store: store,
                               session: StubAPIProtocol.session())
        #expect(try await collect(client) == "Hello there")
        #expect(StubAPIProtocol.lastRequest?.value(forHTTPHeaderField: "x-api-key") == "sk-ant-k")
    }

    @Test("a turned-down key says so")
    func rejected() async throws {
        StubAPIProtocol.status = 401
        StubAPIProtocol.body = Data(#"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#.utf8)
        let store = MemoryAPIKeyStore()
        try store.save("sk-ant-k")
        let client = APIClient(provider: .anthropic, model: "m", store: store, session: StubAPIProtocol.session())
        await #expect(throws: AskError.apiKeyRejected("Anthropic")) { try await collect(client) }
    }

    @Test("no saved key, or one for another provider, asks for a key and sends nothing")
    func missingKey() async throws {
        StubAPIProtocol.lastRequest = nil
        let client = APIClient(provider: .anthropic, model: "m", store: MemoryAPIKeyStore(),
                               session: StubAPIProtocol.session())
        await #expect(throws: AskError.apiKeyMissing) { try await collect(client) }
        let other = MemoryAPIKeyStore()
        try other.save("sk-proj-k")
        let mismatched = APIClient(provider: .anthropic, model: "m", store: other, session: StubAPIProtocol.session())
        await #expect(throws: AskError.apiKeyMissing) { try await collect(mismatched) }
        #expect(StubAPIProtocol.lastRequest == nil)
    }
}
