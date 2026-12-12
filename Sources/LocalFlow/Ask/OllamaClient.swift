import Foundation

/// One finished question and answer, kept so follow-ups have context.
struct AskTurn: Equatable {
    let question: String
    let answer: String
}

/// What a follow-up carries from the current chat. Text only; old screenshots are
/// never kept or re-sent.
enum AskMemory {
    /// The newest turns whose text fits `budget` characters, oldest dropped first.
    static func fitting(_ turns: [AskTurn], budget: Int) -> [AskTurn] {
        var used = 0
        var kept: [AskTurn] = []
        for turn in turns.reversed() {
            used += turn.question.count + turn.answer.count
            guard used <= budget else { break }
            kept.insert(turn, at: 0)
        }
        return kept
    }
}

/// What a question comes with: the whole display, the part of it the user dragged out
/// (screenshot mode), or no picture at all (screenshot mode with nothing dragged).
enum AskSight: Equatable, Sendable {
    case screen
    case selection
    case nothing
}

/// The /api/chat request Ask sends to the local Ollama server.
struct OllamaChatBody: Encodable, Equatable {
    struct Message: Encodable, Equatable {
        let role: String
        let content: String
        let images: [String]?
    }

    struct Options: Encodable, Equatable {
        let temperature: Double
        let numCtx: Int
        let numPredict: Int

        enum CodingKeys: String, CodingKey {
            case temperature
            case numCtx = "num_ctx"
            case numPredict = "num_predict"
        }
    }

    /// How long the model stays in memory after an ask. Short, so ~6 GB isn't held
    /// all day; a follow-up within the window answers without reloading.
    static let keepAlive = "5m"

    /// The whole-screen prompt, as it has always been.
    static let systemPrompt = systemPrompt(for: .screen)

    /// How every answer is written, whatever the question comes with.
    static let styleRules = """
    Lead with the answer in one or two sentences, then add detail only if it helps. Stay under \
    120 words. No headings and no tables. Put code in fenced code blocks.
    """

    /// What the model is told, by what the question comes with. It is never told there
    /// is a picture when there is none, or that a dragged part is the whole screen.
    static func systemPrompt(for sight: AskSight) -> String {
        let asked = "They asked a question out loud (it was transcribed, so it may have small errors)."
        let earlierHadScreenshots = """
        Earlier questions and answers in this conversation were about earlier screenshots you can \
        no longer see; use them only as context for follow-ups.
        """
        let earlierMayHaveHadScreenshots = """
        Earlier questions and answers in this conversation may have come with screenshots you can \
        no longer see; use them only as context for follow-ups.
        """
        let parts: [String]
        switch sight {
        case .screen:
            parts = [
                "The image is a screenshot of the user's screen right now, exactly what they are looking at.",
                asked,
                "Answer it from what is on the screen.",
                styleRules,
                earlierHadScreenshots,
                "The attached image is the screen right now.",
            ]
        case .selection:
            parts = [
                """
                The image is only the part of the user's screen they dragged a box around, as it is right \
                now. They can see the rest of their screen; you can't.
                """,
                asked,
                """
                Answer it from that part. If the answer isn't in it, say so plainly instead of guessing at \
                what is outside it.
                """,
                styleRules,
                earlierMayHaveHadScreenshots,
                "The attached image is only the part of the screen the user selected.",
            ]
        case .nothing:
            parts = [
                "There is no image: you can't see the user's screen.",
                asked,
                """
                Answer it from the question and the conversation alone. If they ask about what is on their \
                screen, say you can't see it in this mode.
                """,
                styleRules,
                earlierMayHaveHadScreenshots,
            ]
        }
        return (["You are LocalFlow Ask."] + parts).joined(separator: " ")
    }

    let model: String
    let messages: [Message]
    let stream: Bool
    let think: Bool
    let keepAlive: String
    let options: Options
    /// LocalFlow's memory, already at the end of the system message; kept apart too so
    /// the tools can send it with the message. Never sent as a field of its own.
    let memory: String
    /// What the newest question's picture shows, if it has one. Never sent.
    var sight: AskSight = .screen
    /// The kept conversation this question goes into, for a client that keeps them. Never sent.
    var conversation: AskConversationUse?

    enum CodingKeys: String, CodingKey {
        case model, messages, stream, think, options
        case keepAlive = "keep_alive"
    }

    /// `memory` is FlowMemory's section for Ask, added after the system prompt for what
    /// the question comes with. With no picture (`sight` is `.nothing`) it asks in words
    /// alone: no image is sent, even if one was handed over.
    static func ask(model: String, question: String, imageBase64: String?, sight: AskSight = .screen,
                    history: [AskTurn] = [], memory: String = "") -> OllamaChatBody {
        let earlier = history.flatMap { turn in
            [Message(role: "user", content: turn.question, images: nil),
             Message(role: "assistant", content: turn.answer, images: nil)]
        }
        let prompt = systemPrompt(for: sight)
        let system = memory.isEmpty ? prompt : prompt + "\n\n" + memory
        let images = sight == .nothing ? nil : imageBase64.map { [$0] }
        return OllamaChatBody(
            model: model,
            messages: [Message(role: "system", content: system, images: nil)]
                + earlier
                + [Message(role: "user", content: question, images: images)],
            stream: true,
            // Thinking mode took over 5 minutes per answer on qwen3.5:9b in testing.
            think: false,
            keepAlive: keepAlive,
            options: Options(temperature: 0.2, numCtx: 8192, numPredict: 700),
            memory: memory,
            sight: sight
        )
    }
}

/// One line of Ollama's newline-delimited JSON stream, as events.
enum OllamaStreamEvent: Equatable {
    case token(String)
    case done
    case failed(String)

    private struct Line: Decodable {
        struct Message: Decodable { let content: String? }
        let message: Message?
        let done: Bool?
        let error: String?
    }

    static func parse(line: String) -> [OllamaStreamEvent] {
        guard let data = line.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(Line.self, from: data) else { return [] }
        if let error = decoded.error { return [.failed(error)] }
        var events: [OllamaStreamEvent] = []
        if let content = decoded.message?.content, !content.isEmpty { events.append(.token(content)) }
        if decoded.done == true { events.append(.done) }
        return events
    }
}

enum AskError: Error, Equatable {
    case ollamaNotRunning
    case modelMissing(String)
    case ollama(String)
    case timedOut
    case screenCaptureFailed(String)
    /// The Codex tool (for ChatGPT answers) isn't on this Mac.
    case chatGPTMissing
    case chatGPTSignedOut
    /// The ChatGPT workspace (a school or company plan) doesn't allow Codex from the
    /// command-line tool, which is how Ask reaches it. Only its admin can change that.
    case chatGPTWorkspaceBlocked
    case chatGPT(String)
    /// Claude Code (for Claude answers) isn't on this Mac.
    case claudeMissing
    /// LocalFlow's own Claude sign-in isn't signed in.
    case claudeSignedOut
    /// The Claude plan's usage limit is hit; `detail` is Claude Code's own words when
    /// there's no reset time to show.
    case claudeOutOfUsage(resetsAt: Date?, detail: String?)
    case claude(String)
    /// Claude failed before saying anything while being asked to continue or start a
    /// kept conversation. The question can still be asked another way.
    case claudeConversation(String)
    /// Ask is on an API key but none is saved (or it isn't the provider's anymore).
    case apiKeyMissing
    /// The provider (by name) turned the key down.
    case apiKeyRejected(String)
    /// The provider's own words about a failed answer.
    case api(String)

    /// The kind of failure, for the log. Never the text inside it, which can echo what
    /// the user asked.
    var logName: String {
        switch self {
        case .ollamaNotRunning: return "ollamaNotRunning"
        case .modelMissing: return "modelMissing"
        case .ollama: return "ollama"
        case .timedOut: return "timedOut"
        case .screenCaptureFailed: return "screenCaptureFailed"
        case .chatGPTMissing: return "chatGPTMissing"
        case .chatGPTSignedOut: return "chatGPTSignedOut"
        case .chatGPTWorkspaceBlocked: return "chatGPTWorkspaceBlocked"
        case .chatGPT: return "chatGPT"
        case .claudeMissing: return "claudeMissing"
        case .claudeSignedOut: return "claudeSignedOut"
        case .claudeOutOfUsage: return "claudeOutOfUsage"
        case .claude: return "claude"
        case .claudeConversation: return "claudeConversation"
        case .apiKeyMissing: return "apiKeyMissing"
        case .apiKeyRejected: return "apiKeyRejected"
        case .api: return "api"
        }
    }

    /// What the answer bubble says. Written for the user, with the fix in it.
    var message: String {
        switch self {
        case .ollamaNotRunning:
            return "Ollama isn't running, so there's no model to ask. Start it, then ask again."
        case .modelMissing(let model):
            return "The \(model) model isn't downloaded. Run: ollama pull \(model)"
        case .ollama(let detail):
            return "The model failed: \(detail)"
        case .timedOut:
            return "The model took too long to answer. Ask again in a moment."
        case .screenCaptureFailed(let detail):
            return "Couldn't capture the screen: \(detail)"
        case .chatGPTMissing:
            return "ChatGPT answers use the Codex tool that comes with the ChatGPT app, and it isn't on this Mac. "
                + "Install the ChatGPT app, or switch Ask to the local model in Settings."
        case .chatGPTSignedOut:
            return "Ask isn't signed in to ChatGPT yet. Open LocalFlow Settings, click Sign in to ChatGPT, then ask again."
        case .chatGPTWorkspaceBlocked:
            return "Your ChatGPT workspace only allows Codex in the Codex app, not the command-line tool Ask uses. "
                + "In LocalFlow Settings, click Sign in to ChatGPT and use a personal plan, or switch Ask to the local model."
        case .chatGPT(let detail):
            return "ChatGPT failed: \(detail)"
        case .claudeMissing:
            return "Claude answers use Claude Code, and it isn't on this Mac. "
                + "Install Claude Code, or switch Ask to the local model in Settings."
        case .claudeSignedOut:
            return "Ask isn't signed in to Claude yet. Open LocalFlow Settings, click Sign in to Claude, then ask again."
        case .claudeOutOfUsage(let resetsAt, let detail):
            let when = resetsAt.map { " It resets \(AskError.resetPhrase(for: $0))." }
                ?? detail.map { " Claude says: \($0.hasSuffix(".") ? String($0.dropLast()) : $0)." } ?? ""
            return "You're out of Claude usage on the account Ask is signed in to." + when
                + " Ask again after it resets, or switch Ask to the local model in Settings."
        case .claude(let detail), .claudeConversation(let detail):
            return "Claude failed: \(detail)"
        case .apiKeyMissing:
            return "Ask has no API key yet. Open LocalFlow Settings, paste your key under Ask, press Save, then ask again."
        case .apiKeyRejected(let provider):
            return "\(provider) turned the API key down. Check it in your \(provider) account, then paste it again in LocalFlow Settings."
        case .api(let detail):
            return "The API failed: \(detail)"
        }
    }

    static func fromHTTP(status: Int, body: Data, model: String) -> AskError {
        let detail = (try? JSONDecoder().decode([String: String].self, from: body))?["error"]
        if status == 404 || detail?.contains("not found") == true { return .modelMissing(model) }
        return .ollama(detail ?? "HTTP \(status)")
    }

    static func from(_ error: URLError) -> AskError {
        switch error.code {
        case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost:
            return .ollamaNotRunning
        case .timedOut:
            return .timedOut
        default:
            return .ollama(error.localizedDescription)
        }
    }
}

/// The model Ask talks to. A protocol so the flow can be exercised without a server.
protocol AskModelClient: Sendable {
    /// It can keep a conversation itself (see `AskConversationUse`), so a follow-up
    /// doesn't have to carry the chat so far as text.
    var keepsConversations: Bool { get }
    /// Load the model into memory ahead of the question, without generating anything.
    func preload(model: String) async
    func stream(_ body: OllamaChatBody) -> AsyncThrowingStream<String, Error>
}

extension AskModelClient {
    var keepsConversations: Bool { false }
}

/// Talks to Ollama on this Mac only (127.0.0.1). Nothing leaves the machine.
struct OllamaClient: AskModelClient {
    static let defaultBaseURL = URL(string: "http://127.0.0.1:11434")!
    /// Longest silence allowed between streamed chunks, including the cold load.
    static let idleTimeout: TimeInterval = 90

    private let baseURL: URL
    private let session: URLSession

    init(baseURL: URL = defaultBaseURL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    func preload(model: String) async {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/generate"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = Self.idleTimeout
        request.httpBody = try? JSONEncoder().encode(["model": model, "keep_alive": OllamaChatBody.keepAlive])
        do {
            _ = try await session.data(for: request)
        } catch {
            // The ask itself reports the real failure; this only warms the model.
            FlowLog.shared.write("ask preload failed: \(error.localizedDescription)")
        }
    }

    func stream(_ body: OllamaChatBody) -> AsyncThrowingStream<String, Error> {
        let session = self.session
        let url = baseURL.appendingPathComponent("api/chat")
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.timeoutInterval = Self.idleTimeout
                    request.httpBody = try JSONEncoder().encode(body)

                    let (bytes, response) = try await session.bytes(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200 else {
                        var data = Data()
                        for try await byte in bytes { data.append(byte) }
                        throw AskError.fromHTTP(status: status, body: data, model: body.model)
                    }
                    for try await line in bytes.lines {
                        for event in OllamaStreamEvent.parse(line: line) {
                            switch event {
                            case .token(let text):
                                continuation.yield(text)
                            case .done:
                                continuation.finish()
                                return
                            case .failed(let detail):
                                throw AskError.ollama(detail)
                            }
                        }
                    }
                    continuation.finish()
                } catch let error as URLError {
                    continuation.finish(throwing: AskError.from(error))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
