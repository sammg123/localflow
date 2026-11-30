import AppKit
import Foundation
import Testing
@testable import LocalFlow

/// Stands in for Claude: it keeps conversations, records what it's sent, and can fail a
/// given call before saying anything.
final class KeepingFakeClient: AskModelClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _bodies: [OllamaChatBody] = []
    /// One per call, in order; calls past the end succeed.
    var failures: [Error?] = []
    let keepsConversations = true

    var bodies: [OllamaChatBody] { lock.withLock { _bodies } }

    func preload(model: String) async {}

    func stream(_ body: OllamaChatBody) -> AsyncThrowingStream<String, Error> {
        let call = lock.withLock {
            _bodies.append(body)
            return _bodies.count - 1
        }
        let failure = call < failures.count ? failures[call] : nil
        return AsyncThrowingStream { continuation in
            if let failure {
                continuation.finish(throwing: failure)
            } else {
                continuation.yield("Answer \(call + 1).")
                continuation.finish()
            }
        }
    }
}

@MainActor
@Suite("Ask's memory: a chat is one conversation that keeps everything")
struct AskConversationMemoryTests {
    private let surface = FakeSurface()
    private let indicator = FakeIndicator()

    private func controller(_ client: AskModelClient, engine: AskEngine = .claude, limit: Int = 5,
                            chats: AskChatStore? = nil) -> AskController {
        AskController(client: client, surface: surface, indicator: indicator, capture: { _ in Data([1, 2, 3]) },
                      memoryLimit: { limit }, engine: { engine }, chats: chats, closeHint: "")
    }

    private func ask(_ controller: AskController, _ question: String) async {
        controller.prepare(on: nil)
        controller.submit(question)
        for _ in 0..<400 where controller.isRunning {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: Which way a question is asked

    @Test("a chat's first question starts a kept conversation, with plain text as the way around a failure")
    func plansForAFirstQuestion() {
        let id = UUID()
        let plans = AskConversations.plans(session: nil, keepsConversations: true, isFresh: false, newID: { id })
        #expect(plans == [AskConversationUse(id: id, resumes: false), nil])
    }

    @Test("a follow-up continues the chat's conversation, then starts a new one, then asks as plain text")
    func plansForAFollowUp() {
        let kept = UUID(), fresh = UUID()
        let plans = AskConversations.plans(session: kept, keepsConversations: true, isFresh: false, newID: { fresh })
        #expect(plans == [AskConversationUse(id: kept, resumes: true), AskConversationUse(id: fresh, resumes: false), nil])
    }

    @Test("zero memory, and an engine that keeps no conversations, only ever ask the plain way")
    func plansThatKeepNothing() {
        #expect(AskConversations.plans(session: UUID(), keepsConversations: true, isFresh: true) == [nil])
        #expect(AskConversations.plans(session: UUID(), keepsConversations: false, isFresh: false) == [nil])
    }

    // MARK: The answer flow

    @Test("the first question starts a conversation; the follow-up continues that same one and the chat remembers it")
    func followUpContinuesTheConversation() async throws {
        let client = KeepingFakeClient()
        let controller = controller(client)

        await ask(controller, "Here is the plan: ship on Friday.")
        await ask(controller, "What day did I say?")

        let first = try #require(client.bodies[0].conversation)
        let second = try #require(client.bodies[1].conversation)
        #expect(!first.resumes)
        #expect(second == AskConversationUse(id: first.id, resumes: true))
        #expect(controller.chats.currentChat?.claudeSession == first.id)
        #expect(controller.chats.currentChat?.turns.count == 2)
    }

    @Test("a conversation that can't be continued is started again from the chat's text, and the chat moves to it")
    func lostConversationIsStartedAgain() async throws {
        let client = KeepingFakeClient()
        let controller = controller(client)
        await ask(controller, "Remember the word pineapple.")
        let lost = try #require(controller.chats.currentChat?.claudeSession)
        client.failures = [nil, AskError.claudeConversation("No conversation found")]

        await ask(controller, "What was the word?")

        #expect(client.bodies.count == 3)
        #expect(client.bodies[1].conversation == AskConversationUse(id: lost, resumes: true))
        let restarted = try #require(client.bodies[2].conversation)
        #expect(!restarted.resumes && restarted.id != lost)
        // Started again, it's told the chat so far.
        #expect(client.bodies[2].messages.contains { $0.content == "Remember the word pineapple." })
        #expect(surface.model.phase == .done)
        #expect(surface.model.answer == "Answer 3.")
        #expect(controller.chats.currentChat?.claudeSession == restarted.id)
        #expect(controller.chats.currentChat?.turns.count == 2)
    }

    @Test("when no conversation can be kept at all, the question still gets its answer as plain text")
    func fallsBackToPlainText() async {
        let client = KeepingFakeClient()
        client.failures = [AskError.claudeConversation("no")]
        let controller = controller(client)

        await ask(controller, "What is 2 + 2?")

        #expect(client.bodies.count == 2)
        #expect(client.bodies[1].conversation == nil)
        #expect(surface.model.phase == .done)
        #expect(controller.chats.currentChat?.claudeSession == nil)
        #expect(controller.chats.currentChat?.turns.count == 1)
    }

    @Test("a failure that would fail every way (signed out) is shown at once, not retried")
    func realFailuresAreNotRetried() async {
        let client = KeepingFakeClient()
        client.failures = [AskError.claudeSignedOut]
        let controller = controller(client)

        await ask(controller, "Hello?")

        #expect(client.bodies.count == 1)
        #expect(surface.model.phase == .failed(AskError.claudeSignedOut.message))
    }

    @Test("when every way fails, the last failure is what's shown")
    func everyWayFails() async {
        let client = KeepingFakeClient()
        client.failures = [AskError.claudeConversation("first"), AskError.claudeConversation("the network is down")]
        let controller = controller(client)

        await ask(controller, "Hello?")

        #expect(client.bodies.count == 2)
        #expect(surface.model.phase == .failed("Claude failed: the network is down"))
        #expect(controller.chats.log.chats.isEmpty)
    }

    @Test("with zero memory on, no conversation is kept or continued")
    func zeroMemoryKeepsNoConversation() async {
        let client = KeepingFakeClient()
        let controller = controller(client)
        await ask(controller, "Remember the word pineapple.")
        controller.setZeroMemory(true)

        await ask(controller, "What was the word?")

        #expect(client.bodies[1].conversation == nil)
        #expect(client.bodies[1].messages.filter { $0.role != "system" }.count == 1)
        #expect(controller.chats.log.chats.first?.turns.count == 1) // the second was never logged
    }

    @Test("a new chat starts a new conversation")
    func newChatNewConversation() async throws {
        let client = KeepingFakeClient()
        let controller = controller(client)
        await ask(controller, "One.")
        let first = try #require(client.bodies[0].conversation)

        controller.startNewChat()
        await ask(controller, "Two.")

        let second = try #require(client.bodies[1].conversation)
        #expect(!second.resumes && second.id != first.id)
        #expect(client.bodies[1].messages.filter { $0.role != "system" }.count == 1)
    }

    @Test("a turn answered by an engine that keeps no conversation leaves the chat without one, so the next starts fresh from the text")
    func anotherEngineBreaksTheConversation() async throws {
        let store = AskChatStore(fileURL: nil)
        let keeping = KeepingFakeClient()
        await ask(controller(keeping, chats: store), "One.")
        #expect(store.currentChat?.claudeSession != nil)

        await ask(controller(FakeModelClient(), engine: .local, chats: store), "Two.")
        #expect(store.currentChat?.claudeSession == nil)

        await ask(controller(keeping, chats: store), "Three.")
        let third = try #require(keeping.bodies.last?.conversation)
        #expect(!third.resumes)
        #expect(keeping.bodies.last?.messages.contains { $0.content == "Two." } == true)
    }

    // MARK: Coming back to the chat that was closed

    @Test("closed with ✕, the chat comes back as it was left when the box opens again, and the next question joins it")
    func closedChatComesBack() async throws {
        let client = KeepingFakeClient()
        let controller = controller(client)
        await ask(controller, "One.")
        await ask(controller, "Two.")
        let chat = try #require(controller.chats.currentChat?.id)

        controller.dismiss() // ✕
        #expect(!surface.isVisible)
        controller.prepare(on: nil) // the Ask key

        #expect(surface.isVisible)
        #expect(surface.model.style == .conversation && surface.model.takesFollowUps)
        #expect(surface.model.earlier.map(\.question) == ["One."])
        #expect(surface.model.question == "Two.")
        #expect(surface.model.answer == "Answer 2.")
        #expect(surface.model.phase == .done)
        #expect(!controller.isRunning)
        #expect(client.bodies.count == 2) // nothing was asked to bring it back

        controller.submit("Three.")
        for _ in 0..<400 where controller.isRunning { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(controller.chats.currentChat?.id == chat)
        #expect(controller.chats.currentChat?.turns.count == 3)
        #expect(client.bodies[2].conversation?.resumes == true)
        #expect(surface.model.earlier.map(\.question) == ["One.", "Two."])
    }

    @Test("after New chat there's nothing to come back to: the box opens on its own")
    func newChatDoesNotComeBack() async {
        let controller = controller(KeepingFakeClient())
        await ask(controller, "One.")

        controller.startNewChat()
        controller.prepare(on: nil)

        #expect(!surface.isVisible)
    }

    @Test("a closed chat stays closed with zero memory on, in agent mode, and when the box opens in the agent's window")
    func closedChatStaysClosed() async {
        let controller = controller(KeepingFakeClient())
        await ask(controller, "One.")
        controller.dismiss()

        controller.setZeroMemory(true)
        controller.prepare(on: nil)
        #expect(!surface.isVisible)
        controller.cancelPreparing()
        controller.setZeroMemory(false)

        controller.setAgentMode(true)
        controller.prepare(on: nil)
        #expect(!surface.isVisible)
        controller.cancelPreparing()
        controller.setAgentMode(false)

        controller.boxOpensElsewhere = { true }
        controller.prepare(on: nil)
        #expect(!surface.isVisible)
        controller.cancelPreparing()
        controller.boxOpensElsewhere = nil

        controller.prepare(on: nil)
        #expect(surface.isVisible)
    }

    @Test("a chat that has gone quiet for half an hour doesn't come back: the next question starts a new one")
    func quietChatDoesNotComeBack() async {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let store = AskChatStore(fileURL: nil, now: { now })
        let controller = controller(KeepingFakeClient(), chats: store)
        await ask(controller, "One.")
        controller.dismiss()

        now = now.addingTimeInterval(AskChatLog.conversationGap + 60)
        controller.prepare(on: nil)

        #expect(!surface.isVisible)
    }

    @Test("closing the box without sending leaves the chat that came back on screen")
    func boxClosedLeavesTheChat() async {
        let controller = controller(KeepingFakeClient())
        await ask(controller, "One.")
        controller.dismiss()
        controller.prepare(on: nil)

        controller.cancelPreparing() // Esc in the box

        #expect(surface.isVisible)
        #expect(surface.model.question == "One.")
    }

    // MARK: How much goes along as text

    @Test("a cloud model is sent the whole chat, not the last five turns")
    func cloudCarriesTheWholeChat() async {
        let client = FakeModelClient()
        let controller = controller(client, engine: .chatGPT, limit: 5)

        for number in 1...8 { await ask(controller, "Question \(number)") }

        let sent = client.bodies[7].messages.filter { $0.role == "user" }.map(\.content)
        #expect(sent == (1...8).map { "Question \($0)" })
        #expect(controller.rememberedTurns == 8)
    }

    @Test("the on-device model still gets only its last few turns")
    func localKeepsItsLimit() async {
        let client = FakeModelClient()
        let controller = controller(client, engine: .local, limit: 2)

        for number in 1...4 { await ask(controller, "Question \(number)") }

        let sent = client.bodies[3].messages.filter { $0.role == "user" }.map(\.content)
        #expect(sent == ["Question 2", "Question 3", "Question 4"])
    }

    @Test("a long pasted prompt goes whole to a cloud model, and is still there for the questions after it")
    func longPromptIsKept() async {
        let client = FakeModelClient()
        let controller = controller(client, engine: .claude)
        let prompt = String(repeating: "Use British spelling. ", count: 1_000) // 22,000 characters

        await ask(controller, prompt)
        await ask(controller, "Spell the word for a shade of grey.")
        await ask(controller, "And the word for the middle of a town.")

        let trimmed = prompt.trimmingCharacters(in: .whitespaces)
        #expect(client.bodies[0].messages.last?.content == trimmed)
        #expect(client.bodies[2].messages.contains { $0.content == trimmed })
    }

    @Test("limits by engine: a cloud model takes long questions and long chats; the on-device one reads 8K tokens")
    func limitsByEngine() {
        for engine in [AskEngine.claude, .chatGPT] {
            #expect(engine.carriesWholeChat)
            #expect(engine.maxQuestionLength == 200_000)
            #expect(engine.historyBudget == 400_000)
        }
        #expect(!AskEngine.local.carriesWholeChat)
        #expect(AskEngine.local.maxQuestionLength == 4_000)
        #expect(AskEngine.local.historyBudget == 12_000)
    }

    // MARK: The chat log

    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("the log keeps which conversation holds a chat, and drops it when a turn goes in another way")
    func logKeepsTheSession() throws {
        let session = UUID()
        var log = AskChatLog().recording(question: "One?", answer: "1", at: start, in: nil, session: session)
        let chat = try #require(log.chats.first)
        #expect(chat.claudeSession == session)
        #expect(log.claudeSessions == [session])

        log = log.recording(question: "Two?", answer: "2", at: start.addingTimeInterval(60), in: chat.id, session: session)
        #expect(log.chats.first?.claudeSession == session)

        log = log.recording(question: "Three?", answer: "3", at: start.addingTimeInterval(120), in: chat.id)
        #expect(log.chats.first?.claudeSession == nil)
        #expect(log.claudeSessions.isEmpty)
    }

    @Test("an answer logged apart from the chat it was asked in doesn't carry that chat's conversation")
    func separateChatHasNoSession() {
        let log = AskChatLog().recording(question: "One?", answer: "1", at: start, in: nil,
                                         joinsConversation: false, session: UUID())
        #expect(log.chats.first?.claudeSession == nil)
    }

    @Test("an answer that lands after its chat was deleted starts a chat with no conversation: that went with the chat")
    func answerForADeletedChat() throws {
        let session = UUID()
        var log = AskChatLog().recording(question: "One?", answer: "1", at: start, in: nil, session: session)
        let chat = try #require(log.chats.first?.id)
        log = log.deleting(chat)

        log = log.recording(question: "Two?", answer: "2", at: start.addingTimeInterval(5), in: chat, session: session)

        #expect(log.chats.count == 1)
        #expect(log.chats.first?.claudeSession == nil)
    }

    @Test("an unreadable chat file marks the log incomplete, so nothing is cleared on its say-so")
    func unreadableFileIsIncomplete() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ask-memory-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: folder.appendingPathComponent("chats.json").path)
            try? FileManager.default.removeItem(at: folder)
        }
        let file = folder.appendingPathComponent("chats.json")
        try Data("{}".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)

        #expect(AskChatStore(fileURL: file).isIncomplete)
        #expect(!AskChatStore(fileURL: nil).isIncomplete)
        #expect(!AskChatStore(fileURL: folder.appendingPathComponent("none-yet.json")).isIncomplete)
    }

    @Test("a conversation started from text is told the chat the question was asked in, even if another was picked up meanwhile")
    func historyComesFromTheChatAskedIn() async throws {
        let client = FakeModelClient()
        let store = AskChatStore(fileURL: nil)
        store.record(question: "About cats?", answer: "Cats.")
        let cats = try #require(store.log.chats.first?.id)
        store.startNewChat()
        store.record(question: "About dogs?", answer: "Dogs.")
        let controller = AskController(client: client, surface: surface, indicator: indicator, capture: { _ in
            // While the screen is being captured, the other chat is picked back up.
            store.continueChat(cats)
            return Data([1, 2, 3])
        }, engine: { .chatGPT }, chats: store, closeHint: "")

        await ask(controller, "And their tails?")

        let sent = try #require(client.bodies.last).messages.map(\.content)
        #expect(sent.contains("About dogs?"))
        #expect(!sent.contains("About cats?"))
        #expect(store.log.chats.first { $0.turns.first?.question == "About dogs?" }?.turns.count == 2)
    }

    @Test("with no limit, memory is the whole chat")
    func memoryWithoutALimit() {
        var log = AskChatLog()
        for number in 1...7 {
            log = log.recording(question: "Q\(number)", answer: "A\(number)", at: start.addingTimeInterval(Double(number)))
        }
        #expect(log.memory(at: start.addingTimeInterval(10), limit: nil).count == 7)
        #expect(log.memory(at: start.addingTimeInterval(10), limit: 3).map(\.question) == ["Q5", "Q6", "Q7"])
        #expect(log.memory(at: start.addingTimeInterval(10), limit: 0).isEmpty)
    }

    @Test("a chat file saved before conversations were kept still opens")
    func oldFilesDecode() throws {
        let old = """
        {"chats":[{"id":"\(UUID().uuidString)","turns":[{"id":"\(UUID().uuidString)","question":"Q","answer":"A",\
        "askedAt":"2026-11-01T10:00:00Z"}]}]}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let log = try decoder.decode(AskChatLog.self, from: Data(old.utf8))
        #expect(log.chats.first?.turns.first?.question == "Q")
        #expect(log.chats.first?.claudeSession == nil)
    }

    @Test("deleting a chat, or moving it to a new conversation, says which kept conversations can go")
    func storeReportsDroppedSessions() throws {
        let store = AskChatStore(fileURL: nil)
        var dropped: [Set<UUID>] = []
        store.onSessionsDropped = { dropped.append($0) }
        let first = UUID(), second = UUID()

        store.record(question: "One?", answer: "1", in: nil, session: first)
        let chat = try #require(store.log.chats.first?.id)
        #expect(dropped.isEmpty)

        store.record(question: "Two?", answer: "2", in: chat, session: second)
        #expect(dropped == [[first]])

        store.delete(chat)
        #expect(dropped == [[first], [second]])
    }

    // MARK: Kept conversations on disk

    /// Claude Code's folder layout: `projects/<the path it was run from>/<id>.jsonl`.
    private func configWithConversations(_ ids: [UUID], modified: Date) throws -> (config: URL, store: URL, other: URL) {
        let config = FileManager.default.temporaryDirectory.appendingPathComponent("ask-memory-\(UUID().uuidString)")
        let store = config.appendingPathComponent("projects/-private-var-folders-ab-T-\(AskConversations.folderName)")
        let other = config.appendingPathComponent("projects/-Users-me-some-project")
        for folder in [store, other] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for id in ids {
            let file = store.appendingPathComponent(ClaudeInvocation.sessionName(id) + ".jsonl")
            try Data("{}".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
        }
        return (config, store, other)
    }

    private func exists(_ id: UUID, in folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(ClaudeInvocation.sessionName(id) + ".jsonl").path)
    }

    @Test("forgetting a conversation deletes its file and folder, and nothing else")
    func forgetDeletesOnlyThatConversation() throws {
        let gone = UUID(), kept = UUID()
        let made = try configWithConversations([gone, kept], modified: Date())
        defer { try? FileManager.default.removeItem(at: made.config) }
        let extras = made.store.appendingPathComponent(ClaudeInvocation.sessionName(gone))
        try FileManager.default.createDirectory(at: extras, withIntermediateDirectories: true)
        // The same name under another project (the agent's) is not Ask's to delete.
        let agents = made.other.appendingPathComponent(ClaudeInvocation.sessionName(gone) + ".jsonl")
        try Data("{}".utf8).write(to: agents)

        AskConversations.forget([gone], configDirectory: made.config.path)

        #expect(!exists(gone, in: made.store))
        #expect(!FileManager.default.fileExists(atPath: extras.path))
        #expect(exists(kept, in: made.store))
        #expect(FileManager.default.fileExists(atPath: agents.path))
    }

    @Test("strays are cleared once they're old: a conversation no chat refers to; ones in use and recent ones stay")
    func straysAreCleared() throws {
        let now = Date()
        let inUse = UUID(), oldStray = UUID()
        let made = try configWithConversations([inUse, oldStray], modified: now.addingTimeInterval(-2 * AskConversations.strayAge))
        defer { try? FileManager.default.removeItem(at: made.config) }
        let recentStray = UUID()
        try Data("{}".utf8).write(to: made.store.appendingPathComponent(ClaudeInvocation.sessionName(recentStray) + ".jsonl"))
        let notAConversation = made.store.appendingPathComponent("notes.txt")
        try Data("x".utf8).write(to: notAConversation)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-10 * AskConversations.strayAge)],
                                              ofItemAtPath: notAConversation.path)

        AskConversations.forgetStrays(keeping: [inUse], configDirectory: made.config.path, now: now)

        #expect(exists(inUse, in: made.store))
        #expect(!exists(oldStray, in: made.store))
        #expect(exists(recentStray, in: made.store))
        #expect(FileManager.default.fileExists(atPath: notAConversation.path))
    }

    @Test("with no conversations folder yet, clearing does nothing and doesn't fail")
    func nothingToClear() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("ask-memory-missing-\(UUID().uuidString)")
        #expect(AskConversations.stores(configDirectory: missing.path).isEmpty)
        AskConversations.forget([UUID()], configDirectory: missing.path)
        AskConversations.forgetStrays(keeping: [], configDirectory: missing.path)
    }

    @Test("only Ask's own folder counts: one whose name merely ends the same way is left alone, and so is a file that isn't a conversation's")
    func onlyAsksOwnFolder() throws {
        let stray = UUID()
        let made = try configWithConversations([stray], modified: Date().addingTimeInterval(-2 * AskConversations.strayAge))
        defer { try? FileManager.default.removeItem(at: made.config) }
        let lookalike = made.config.appendingPathComponent("projects/-Users-me-MyLocalFlowAskChats")
        try FileManager.default.createDirectory(at: lookalike, withIntermediateDirectories: true)
        let theirs = lookalike.appendingPathComponent(ClaudeInvocation.sessionName(stray) + ".jsonl")
        try Data("{}".utf8).write(to: theirs)
        let old = Date().addingTimeInterval(-2 * AskConversations.strayAge)
        let other = made.store.appendingPathComponent(ClaudeInvocation.sessionName(UUID()) + ".txt")
        try Data("x".utf8).write(to: other)
        for url in [theirs, other] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }

        #expect(AskConversations.stores(configDirectory: made.config.path).map(\.lastPathComponent)
            == [made.store.lastPathComponent])
        AskConversations.forgetStrays(keeping: [], configDirectory: made.config.path)

        #expect(!exists(stray, in: made.store))
        #expect(FileManager.default.fileExists(atPath: theirs.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test("forgetting a conversation also clears what Claude keeps about it beside the transcripts")
    func forgetClearsSideFolders() throws {
        let gone = UUID(), kept = UUID()
        let made = try configWithConversations([gone, kept], modified: Date())
        defer { try? FileManager.default.removeItem(at: made.config) }
        var mine: [URL] = [], others: [URL] = []
        for folder in AskConversations.sideFolders {
            let url = made.config.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            mine.append(url.appendingPathComponent(ClaudeInvocation.sessionName(gone) + "-agent.json"))
            others.append(url.appendingPathComponent(ClaudeInvocation.sessionName(kept) + ".json"))
        }
        for url in mine + others { try Data("{}".utf8).write(to: url) }

        AskConversations.forget([gone], configDirectory: made.config.path)

        #expect(mine.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        #expect(others.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test("the folder conversations run from is made this account's alone, and a file in its place is refused")
    func conversationsFolder() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("ask-memory-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let folder = AskConversations.folder(in: parent)
        #expect(folder.lastPathComponent == AskConversations.folderName)

        // There already, and open to others: tightened.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        _ = try AskConversations.makeFolder(folder)
        #expect(try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int == 0o700)

        // A link put where the folder should be isn't followed.
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: parent)
        #expect(throws: AskError.self) { _ = try AskConversations.makeFolder(folder) }
    }

    @Test("a conversation started for a question that fails is deleted, not left on disk with its picture")
    func abandonedConversationsAreDropped() async throws {
        let client = KeepingFakeClient()
        client.failures = [AskError.claudeConversation("no")] // starting one fails; plain text answers
        let store = AskChatStore(fileURL: nil)
        var dropped: Set<UUID> = []
        store.onSessionsDropped = { dropped.formUnion($0) }

        await ask(controller(client, chats: store), "What is 2 + 2?")

        let started = try #require(client.bodies[0].conversation)
        #expect(dropped == [started.id])
    }

    @Test("a conversation a chat holds is never dropped by that")
    func heldConversationsStay() async throws {
        let client = KeepingFakeClient()
        let store = AskChatStore(fileURL: nil)
        var dropped: Set<UUID> = []
        store.onSessionsDropped = { dropped.formUnion($0) }
        let controller = controller(client, chats: store)

        await ask(controller, "One.")
        await ask(controller, "Two.")

        #expect(dropped.isEmpty)
        let held = try #require(store.currentChat?.claudeSession)
        store.dropSession(held)
        #expect(dropped.isEmpty)
    }

    // MARK: The answer follows as it's written

    @Test("the newest words are followed until the reader scrolls away from the end, and again once they're back")
    func outputFollow() {
        var follow = OutputFollow()
        #expect(follow.follows)

        follow.readerScrolled(toEnd: 120) // up, to read something earlier
        #expect(!follow.follows)
        follow.readerScrolled(toEnd: 400) // further up
        #expect(!follow.follows)

        follow.readerScrolled(toEnd: 10) // back at the end, near enough
        #expect(follow.follows)
        follow.readerScrolled(toEnd: 0)
        #expect(follow.follows)
    }

    @Test("a new question is followed from its first word, wherever the reader had scrolled to")
    func outputFollowRestarts() {
        var follow = OutputFollow()
        follow.readerScrolled(toEnd: 200)
        #expect(!follow.follows)

        follow.restart()

        #expect(follow.follows)
    }

    /// A real scroll view, off screen: 200 points showing of a document that grows.
    private func scrollView(documentHeight: CGFloat) -> NSScrollView {
        final class Flipped: NSView { override var isFlipped: Bool { true } }
        _ = NSApplication.shared
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        scroll.documentView = Flipped(frame: NSRect(x: 0, y: 0, width: 300, height: documentHeight))
        return scroll
    }

    private func grow(_ scroll: NSScrollView, to height: CGFloat) {
        scroll.documentView?.setFrameSize(NSSize(width: 300, height: height))
    }

    /// What a swipe does, as the system reports it.
    private func readerScrolls(_ scroll: NSScrollView, to y: CGFloat) {
        let center = NotificationCenter.default
        center.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        center.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        center.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
    }

    @Test("as the answer grows the view is moved to its end each time")
    func followerKeepsTheEndInView() {
        let scroll = scrollView(documentHeight: 150)
        let follower = ScrollFollower()
        follower.attach(to: scroll)
        #expect(follower.toEnd <= 0) // it all fits

        for height: CGFloat in [400, 900, 2_400] {
            grow(scroll, to: height)
            #expect(abs(follower.toEnd) < 0.5)
            #expect(abs(scroll.contentView.bounds.minY - (height - scroll.contentView.bounds.height)) < 0.5)
        }
    }

    @Test("once the reader scrolls up they're left there while more arrives; back at the end it follows again")
    func followerLeavesTheReaderAlone() {
        let scroll = scrollView(documentHeight: 1_000)
        let follower = ScrollFollower()
        follower.attach(to: scroll)
        #expect(scroll.contentView.bounds.minY == 800)

        readerScrolls(scroll, to: 300)
        grow(scroll, to: 1_600)
        #expect(scroll.contentView.bounds.minY == 300)
        #expect(!follower.follow.follows)

        readerScrolls(scroll, to: 1_390) // 10 points short of the end
        grow(scroll, to: 2_000)
        #expect(scroll.contentView.bounds.minY == 1_800)
    }

    @Test("words arriving mid-swipe don't move the view under the reader's finger")
    func followerWaitsForTheSwipe() {
        let scroll = scrollView(documentHeight: 1_000)
        let follower = ScrollFollower()
        follower.attach(to: scroll)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)

        grow(scroll, to: 1_500)

        #expect(scroll.contentView.bounds.minY == 800)
    }

    @Test("a new question goes back to the end; a window made taller or shorter stays at the end")
    func followerRestartsAndResizes() {
        let scroll = scrollView(documentHeight: 1_000)
        let follower = ScrollFollower()
        follower.attach(to: scroll)
        readerScrolls(scroll, to: 100)

        follower.restart()
        #expect(scroll.contentView.bounds.minY == 800)

        scroll.setFrameSize(NSSize(width: 300, height: 120))
        scroll.tile()
        follower.contentChanged()
        #expect(follower.toEnd == 0)
    }

    /// What a clicking mouse wheel or Page Up does: the view moves, with no swipe announced.
    private func viewMoves(_ scroll: NSScrollView, to y: CGFloat) {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    @Test("scrolling up with a mouse wheel or the keyboard counts as the reader too, and so does coming back")
    func followerSeesUnannouncedScrolls() {
        let scroll = scrollView(documentHeight: 1_000)
        let follower = ScrollFollower()
        follower.attach(to: scroll)

        viewMoves(scroll, to: 400)
        grow(scroll, to: 1_600)
        #expect(scroll.contentView.bounds.minY == 400)
        #expect(!follower.follow.follows)

        viewMoves(scroll, to: 1_395)
        #expect(follower.follow.follows)
        grow(scroll, to: 2_000)
        #expect(scroll.contentView.bounds.minY == 1_800)
    }

    @Test("something new put in the same scroll view is watched in place of the old")
    func followerFollowsANewDocument() {
        final class Flipped: NSView { override var isFlipped: Bool { true } }
        let scroll = scrollView(documentHeight: 1_000)
        let follower = ScrollFollower()
        follower.attach(to: scroll)
        scroll.documentView = Flipped(frame: NSRect(x: 0, y: 0, width: 300, height: 500))

        follower.attach(to: scroll)
        grow(scroll, to: 900)

        #expect(scroll.contentView.bounds.minY == 700)
    }

    @Test("let go of, it stops moving the view")
    func followerDetaches() {
        let scroll = scrollView(documentHeight: 1_000)
        let follower = ScrollFollower()
        follower.attach(to: scroll)
        follower.detach()

        grow(scroll, to: 1_500)

        #expect(scroll.contentView.bounds.minY == 800)
        #expect(follower.toEnd == 0) // nothing to measure
    }
}
