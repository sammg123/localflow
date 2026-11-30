import Foundation
import Testing
@testable import LocalFlow

@Suite("Ask: what a question comes with (the screen, a dragged part, or no picture)")
struct AskSightPromptTests {
    private static let sights: [AskSight] = [.screen, .selection, .nothing]
    private let history = [AskTurn(question: "which is biggest?", answer: "The first bar, at 42.")]

    private func body(_ sight: AskSight, image: String? = "IMG", memory: String = "") -> OllamaChatBody {
        OllamaChatBody.ask(model: "m", question: "what about the second one?", imageBase64: image,
                           sight: sight, history: history, memory: memory)
    }

    // MARK: The system prompt

    @Test("the whole-screen prompt is word for word what it was")
    func screenPromptUnchanged() {
        let was = "You are LocalFlow Ask. The image is a screenshot of the user's screen right now, exactly "
            + "what they are looking at. They asked a question out loud (it was transcribed, so it may "
            + "have small errors). Answer it from what is on the screen. Lead with the answer in one or "
            + "two sentences, then add detail only if it helps. Stay under 120 words. No headings and no "
            + "tables. Put code in fenced code blocks. Earlier questions and answers in this conversation "
            + "were about earlier screenshots you can no longer see; use them only as context for "
            + "follow-ups. The attached image is the screen right now."
        #expect(OllamaChatBody.systemPrompt == was)
        #expect(OllamaChatBody.systemPrompt(for: .screen) == was)
    }

    @Test("a dragged part is described as only a part: the rest of the screen is out of sight")
    func selectionPrompt() {
        let prompt = OllamaChatBody.systemPrompt(for: .selection)
        #expect(prompt.contains("only the part of the user's screen they dragged a box around"))
        #expect(prompt.contains("They can see the rest of their screen; you can't."))
        #expect(prompt.contains("say so plainly"))
        #expect(!prompt.contains("exactly what they are looking at"))
        #expect(!prompt.contains("The attached image is the screen right now."))
    }

    @Test("with no picture the model is told it can't see the screen, and to say so when asked about it")
    func nothingPrompt() {
        let prompt = OllamaChatBody.systemPrompt(for: .nothing)
        #expect(prompt.contains("There is no image"))
        #expect(prompt.contains("you can't see the user's screen"))
        #expect(prompt.contains("say you can't see it in this mode"))
        #expect(!prompt.contains("attached image"))
        #expect(!prompt.contains("The image is"))
        #expect(!prompt.contains("Answer it from what is on the screen"))
    }

    @Test("every prompt keeps the same style rules and stays honest about earlier screenshots", arguments: sights)
    func sharedRules(sight: AskSight) {
        let prompt = OllamaChatBody.systemPrompt(for: sight)
        #expect(prompt.hasPrefix("You are LocalFlow Ask. "))
        #expect(prompt.contains("They asked a question out loud (it was transcribed, so it may have small errors)."))
        #expect(prompt.contains(OllamaChatBody.styleRules))
        #expect(prompt.contains("screenshots you can no longer see; use them only as context for follow-ups."))
        #expect(!prompt.contains("  "))
    }

    @Test("only the whole-screen prompt claims every earlier question came with a screenshot")
    func historyClause() {
        #expect(OllamaChatBody.systemPrompt(for: .screen).contains("were about earlier screenshots"))
        for sight in [AskSight.selection, .nothing] {
            #expect(OllamaChatBody.systemPrompt(for: sight).contains("may have come with screenshots"))
        }
    }

    // MARK: The Ollama request

    @Test("the request's system message is the prompt for what it comes with, then the memory", arguments: sights)
    func systemMessage(sight: AskSight) {
        #expect(body(sight).messages.first?.content == OllamaChatBody.systemPrompt(for: sight))
        #expect(body(sight).sight == sight)
        let withMemory = body(sight, memory: "MEMORY")
        #expect(withMemory.messages.first?.content == OllamaChatBody.systemPrompt(for: sight) + "\n\nMEMORY")
    }

    @Test("a question with no picture is sent with no images at all")
    func noImageEncodesNoImagesKey() throws {
        let json = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(body(.nothing, image: nil))) as? [String: Any])
        let messages = try #require(json["messages"] as? [[String: Any]])
        #expect(messages.last?["content"] as? String == "what about the second one?")
        #expect(messages.allSatisfy { $0["images"] == nil })
        #expect(json["sight"] == nil) // what it comes with is never a field of the request
    }

    @Test("no picture means no picture, even if one was handed over")
    func nothingNeverCarriesAnImage() {
        #expect(body(.nothing, image: "IMG").messages.allSatisfy { $0.images == nil })
    }

    @Test("a dragged part goes as the newest question's one image")
    func selectionCarriesItsImage() {
        let sent = body(.selection, image: "PART")
        #expect(sent.messages.last?.images == ["PART"])
        #expect(sent.messages.dropLast().allSatisfy { $0.images == nil })
    }

    // MARK: The tools' prompt (Claude Code, Codex)

    @Test("the tools are told to answer only from what they were actually given")
    func toolInstructions() {
        #expect(AskToolPrompt.instructions == AskToolPrompt.instructions(for: .screen))
        for sight in [AskSight.screen, .selection] {
            let text = AskToolPrompt.instructions(for: sight)
            #expect(text.hasPrefix(OllamaChatBody.systemPrompt(for: sight)))
            #expect(text.hasSuffix("Do not run commands, read files or browse the web: "
                + "answer only from the attached image and this message."))
        }
        let blind = AskToolPrompt.instructions(for: .nothing)
        #expect(blind.hasPrefix(OllamaChatBody.systemPrompt(for: .nothing)))
        #expect(blind.hasSuffix("Do not run commands, read files or browse the web: answer only from this message."))
        #expect(!blind.contains("attached image"))
    }

    @Test("the message says what the attached image is, or mentions none")
    func toolMessage() {
        #expect(AskToolPrompt.message(from: body(.screen))
            .hasSuffix("The attached image is the screen right now. The question:\nwhat about the second one?"))
        #expect(AskToolPrompt.message(from: body(.selection))
            .hasSuffix("The attached image is only the part of the screen the user selected. The question:\n"
                + "what about the second one?"))
        let blind = AskToolPrompt.message(from: body(.nothing, image: nil))
        #expect(blind.hasSuffix("\n\nNo picture comes with this one. The question:\nwhat about the second one?"))
        #expect(!blind.lowercased().contains("image"))
        #expect(blind.contains("which is biggest?"))
    }

    @Test("the chat so far is labelled the old way only when every question came with the screen")
    func toolHistoryLabel() {
        #expect(AskToolPrompt.message(from: body(.screen))
            .hasPrefix("Earlier in this chat, about earlier screenshots you can no longer see:\n"))
        for sight in [AskSight.selection, .nothing] {
            #expect(AskToolPrompt.message(from: body(sight))
                .hasPrefix("Earlier in this chat (any screenshots from then are gone):\n"))
        }
    }

    @Test("a tool with no system prompt gets the matching instructions, the memory, then the message", arguments: sights)
    func toolWholePrompt(sight: AskSight) {
        let sent = body(sight, memory: "MEMORY")
        #expect(AskToolPrompt.make(from: sent)
            == AskToolPrompt.instructions(for: sight) + "\n\nMEMORY\n\n" + AskToolPrompt.message(from: sent))
    }

    // MARK: The picture a tool is handed

    @Test("a tool is handed the picture, or nothing when the question comes with none")
    func picture() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let sent = try #require(try AskToolPrompt.picture(in: body(.selection, image: png.base64EncodedString())))
        #expect(sent.png == png)
        #expect(sent.base64 == png.base64EncodedString())
        #expect(try AskToolPrompt.picture(in: body(.nothing, image: nil)) == nil)
    }

    @Test("a picture that should be there and isn't still stops the ask", arguments: [AskSight.screen, .selection])
    func missingPicture(sight: AskSight) {
        for image in [nil, "", "not base64 !!"] as [String?] {
            #expect(throws: AskError.screenCaptureFailed("no screenshot to send")) {
                _ = try AskToolPrompt.picture(in: body(sight, image: image))
            }
        }
    }
}

@Suite("Ask through Claude and ChatGPT: a dragged part or no picture")
struct AskSightToolTests {
    private let png = Data([0x89, 0x50, 0x4E, 0x47])

    private func body(_ sight: AskSight, image: String?) -> OllamaChatBody {
        OllamaChatBody.ask(model: "m", question: "what is 3 + 4?", imageBase64: image, sight: sight)
    }

    /// A folder for one stand-in tool, deleted by the test.
    private func makeFolder(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fake-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func install(_ script: String, as name: String, in dir: URL) throws -> String {
        let path = dir.appendingPathComponent(name).path
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }

    private func lines(_ file: URL) throws -> [String] {
        try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
    }

    // MARK: Claude

    /// A stand-in `claude` that answers "7" without any network, recording its arguments
    /// and stdin.
    private func fakeClaude() throws -> (path: String, dir: URL) {
        let dir = try makeFolder("claude")
        let delta = #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"7"}}}"#
        let result = #"{"type":"result","subtype":"success","is_error":false,"result":"7"}"#
        let script = """
        #!/bin/sh
        printf '%s\\n' "$@" > "\(dir.path)/args"
        cat > "\(dir.path)/stdin"
        cat <<'LINES'
        \(delta)
        \(result)
        LINES
        exit 0
        """
        return (try install(script, as: "claude", in: dir), dir)
    }

    private func ask(_ client: ClaudeClient, _ body: OllamaChatBody) async throws -> String {
        var answer = ""
        for try await chunk in client.stream(body) { answer += chunk }
        return answer
    }

    private func claude(_ path: String) -> ClaudeClient {
        ClaudeClient(executable: path, model: "claude-sonnet-5-5", configDirectory: "/tmp/localflow-claude-test")
    }

    @Test("Claude's system prompt is the same whatever a question comes with: each message says what it comes with")
    func claudeArguments() {
        let args = ClaudeInvocation.arguments(model: "claude-sonnet-5-5")
        #expect(args.adjacentPair("--system-prompt", AskToolPrompt.chatInstructions))
        #expect(args.adjacentPair("--tools", ""))
        let prompt = AskToolPrompt.chatInstructions
        for said in ["whole screen", "dragged a box around", "no picture", "can't see it this time"] {
            #expect(prompt.contains(said))
        }
        #expect(!prompt.contains("120 words"))
    }

    @Test("with no picture, Claude's message is the words alone")
    func claudeInputWithoutImage() throws {
        let data = ClaudeInvocation.input(text: "the question", imageBase64: nil)
        #expect(data.last == UInt8(ascii: "\n"))
        let line = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let message = try #require(line["message"] as? [String: Any])
        let content = try #require(message["content"] as? [[String: Any]])
        #expect(content.count == 1)
        #expect(content[0]["type"] as? String == "text")
        #expect(content[0]["text"] as? String == "the question")
    }

    @Test("Claude answers a question that comes with no picture, and is sent none")
    func claudeAnswersWithoutPicture() async throws {
        let fake = try fakeClaude()
        defer { try? FileManager.default.removeItem(at: fake.dir) }

        let answer = try await ask(claude(fake.path), body(.nothing, image: nil))

        #expect(answer == "7")
        let args = try lines(fake.dir.appendingPathComponent("args"))
        // The prompt has line breaks of its own, and the stand-in writes one argument a line.
        #expect(args.joined(separator: "\n").contains("--system-prompt\n" + AskToolPrompt.chatInstructions))
        let stdin = try Data(contentsOf: fake.dir.appendingPathComponent("stdin"))
        let line = try #require(JSONSerialization.jsonObject(with: stdin) as? [String: Any])
        let message = try #require(line["message"] as? [String: Any])
        let content = try #require(message["content"] as? [[String: Any]])
        #expect(content.count == 1)
        #expect(content[0]["text"] as? String == "No picture comes with this one. The question:\nwhat is 3 + 4?")
    }

    @Test("Claude is sent a dragged part as the image, and told it's only a part")
    func claudeAnswersAboutSelection() async throws {
        let fake = try fakeClaude()
        defer { try? FileManager.default.removeItem(at: fake.dir) }

        let answer = try await ask(claude(fake.path), body(.selection, image: png.base64EncodedString()))

        #expect(answer == "7")
        let args = try lines(fake.dir.appendingPathComponent("args"))
        // The prompt has line breaks of its own, and the stand-in writes one argument a line.
        #expect(args.joined(separator: "\n").contains("--system-prompt\n" + AskToolPrompt.chatInstructions))
        let stdin = try Data(contentsOf: fake.dir.appendingPathComponent("stdin"))
        let line = try #require(JSONSerialization.jsonObject(with: stdin) as? [String: Any])
        let message = try #require(line["message"] as? [String: Any])
        let content = try #require(message["content"] as? [[String: Any]])
        #expect(content.count == 2)
        let source = try #require(content[0]["source"] as? [String: Any])
        #expect(source["data"] as? String == png.base64EncodedString())
        #expect((content[1]["text"] as? String)?.hasPrefix("The attached image is only the part of the screen") == true)
    }

    @Test("Claude still refuses when the screenshot it should have is missing")
    func claudeNeedsItsPicture() async throws {
        let fake = try fakeClaude()
        defer { try? FileManager.default.removeItem(at: fake.dir) }
        await #expect(throws: AskError.screenCaptureFailed("no screenshot to send")) {
            _ = try await ask(claude(fake.path), body(.screen, image: nil))
        }
        #expect(!FileManager.default.fileExists(atPath: fake.dir.appendingPathComponent("args").path)) // never ran
    }

    // MARK: ChatGPT (Codex)

    /// A stand-in `codex` that answers "7" without any network, recording its arguments,
    /// its stdin and what was in the folder it ran in.
    private func fakeCodex() throws -> (path: String, dir: URL) {
        let dir = try makeFolder("codex")
        let script = """
        #!/bin/sh
        printf '%s\\n' "$@" > "\(dir.path)/args"
        cat > "\(dir.path)/stdin"
        ls > "\(dir.path)/files"
        out=""
        prev=""
        for a in "$@"; do
          [ "$prev" = "--output-last-message" ] && out="$a"
          prev="$a"
        done
        printf '%s' '7' > "$out"
        exit 0
        """
        return (try install(script, as: "codex", in: dir), dir)
    }

    private func ask(_ client: CodexClient, _ body: OllamaChatBody) async throws -> String {
        var answer = ""
        for try await chunk in client.stream(body) { answer += chunk }
        return answer
    }

    @Test("with no picture, the Codex tool gets no --image at all")
    func codexArgumentsWithoutImage() {
        let args = CodexInvocation.arguments(model: "gpt-6-sol", imagePath: nil,
                                             outputPath: "/t/answer.txt", workingDirectory: "/t")
        #expect(!args.contains("--image"))
        #expect(args.adjacentPair("--output-last-message", "/t/answer.txt"))
        #expect(args.adjacentPair("--cd", "/t"))
        #expect(args.adjacentPair("--sandbox", "read-only"))
        #expect(args.adjacentPair("--disable", "shell_tool"))
        #expect(args.last == "-")
    }

    @Test("ChatGPT answers a question that comes with no picture: no image file, no --image")
    func codexAnswersWithoutPicture() async throws {
        let fake = try fakeCodex()
        defer { try? FileManager.default.removeItem(at: fake.dir) }

        let answer = try await ask(CodexClient(executable: fake.path, model: "gpt-6-sol"), body(.nothing, image: nil))

        #expect(answer == "7")
        #expect(!(try lines(fake.dir.appendingPathComponent("args"))).contains("--image"))
        #expect(!(try lines(fake.dir.appendingPathComponent("files"))).contains("screen.png"))
        let stdin = try String(contentsOf: fake.dir.appendingPathComponent("stdin"), encoding: .utf8)
        #expect(stdin.hasPrefix(AskToolPrompt.instructions(for: .nothing)))
        #expect(stdin.hasSuffix("The question:\nwhat is 3 + 4?"))
        #expect(!stdin.contains("attached image"))
    }

    @Test("ChatGPT is sent a dragged part as the image, and told it's only a part")
    func codexAnswersAboutSelection() async throws {
        let fake = try fakeCodex()
        defer { try? FileManager.default.removeItem(at: fake.dir) }

        let answer = try await ask(CodexClient(executable: fake.path, model: "gpt-6-sol"),
                                   body(.selection, image: png.base64EncodedString()))

        #expect(answer == "7")
        #expect((try lines(fake.dir.appendingPathComponent("args"))).contains("--image"))
        #expect((try lines(fake.dir.appendingPathComponent("files"))).contains("screen.png"))
        let stdin = try String(contentsOf: fake.dir.appendingPathComponent("stdin"), encoding: .utf8)
        #expect(stdin.hasPrefix(AskToolPrompt.instructions(for: .selection)))
        #expect(stdin.contains("The attached image is only the part of the screen the user selected."))
    }

    @Test("ChatGPT still refuses when the screenshot it should have is missing")
    func codexNeedsItsPicture() async throws {
        let fake = try fakeCodex()
        defer { try? FileManager.default.removeItem(at: fake.dir) }
        await #expect(throws: AskError.screenCaptureFailed("no screenshot to send")) {
            _ = try await ask(CodexClient(executable: fake.path, model: "gpt-6-sol"), body(.selection, image: ""))
        }
        #expect(!FileManager.default.fileExists(atPath: fake.dir.appendingPathComponent("args").path)) // never ran
    }
}

private extension Array where Element == String {
    /// `flag` appears somewhere immediately followed by `value`.
    func adjacentPair(_ flag: String, _ value: String) -> Bool {
        zip(self, dropFirst()).contains { $0 == flag && $1 == value }
    }
}
