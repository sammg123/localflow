import AppKit
import Foundation
import Testing
@testable import LocalFlow

/// Stands in for the screenshot-mode canvas: remembers whether it's live and what was dragged.
@MainActor
final class FakePicker: RegionPicking {
    var selection: ScreenRegion?
    private(set) var isArmed = false
    private(set) var arms = 0
    var onChange: (() -> Void)?

    func arm() {
        if !isArmed { arms += 1 }
        isArmed = true
    }

    func disarm() {
        isArmed = false
        selection = nil
    }

    /// What a drag does on the real canvas.
    func drag(_ region: ScreenRegion?) {
        selection = region
        onChange?()
    }
}

@MainActor
@Suite("Ask: the conversation stays, zero memory, screenshot mode")
final class AskConversationTests {
    let client = FakeModelClient()
    let surface = FakeSurface()
    let indicator = FakeIndicator()
    let picker = FakePicker()
    let folder = MemoryFolder()
    var screenCaptures = 0
    var regionCaptures: [ScreenRegion] = []

    private let region = ScreenRegion(displayID: 1, rect: CGRect(x: 100, y: 200, width: 300, height: 150))

    private func makeController(memory: FlowMemory? = nil) -> AskController {
        AskController(client: client, surface: surface, indicator: indicator, picker: picker,
                      capture: { [weak self] _ in
                          self?.screenCaptures += 1
                          return Data([1, 2, 3])
                      },
                      captureRegion: { [weak self] region in
                          self?.regionCaptures.append(region)
                          return Data([4, 5])
                      },
                      memoryLimit: { 5 }, memory: memory, closeHint: "")
    }

    private func settle(_ controller: AskController) async {
        for _ in 0..<200 where controller.isRunning {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func ask(_ controller: AskController, _ question: String, answer: String) async {
        client.tokens = [answer]
        controller.prepare(on: nil)
        controller.submit(question)
        await settle(controller)
    }

    // MARK: The conversation stays in the window

    @Test("a follow-up shows under everything said before it in this chat")
    func followUpJoinsTheTranscript() async {
        let controller = makeController()
        await ask(controller, "What's 20 plus 7?", answer: "27.")
        #expect(surface.model.style == .conversation)
        #expect(surface.model.earlier.isEmpty)

        await ask(controller, "And doubled?", answer: "54.")

        #expect(surface.model.earlier.map(\.question) == ["What's 20 plus 7?"])
        #expect(surface.model.earlier.map(\.answer) == ["27."])
        #expect(surface.model.question == "And doubled?")
        #expect(surface.model.answer == "54.")
        #expect(surface.shows == 2)
    }

    @Test("opening the box leaves a conversation on screen, and brings a tucked one back")
    func boxKeepsTheConversation() async {
        let controller = makeController()
        await ask(controller, "First?", answer: "One.")

        controller.prepare(on: nil)
        #expect(surface.isVisible)
        #expect(surface.model.answer == "One.")

        controller.cancelPreparing()
        controller.minimize()
        controller.prepare(on: nil)
        #expect(surface.isVisible && !surface.isMinimized)
    }

    @Test("an answer still arriving keeps arriving while the next question is written")
    func writingDoesNotCancelTheAnswer() async {
        let controller = makeController()
        client.tokens = ["slow ", "answer"]
        client.tokenDelay = .milliseconds(40)
        controller.prepare(on: nil)
        controller.submit("First?")
        try? await Task.sleep(for: .milliseconds(20))

        controller.prepare(on: nil)
        await settle(controller)

        #expect(surface.model.answer == "slow answer")
        #expect(surface.model.phase == .done)
    }

    @Test("a new chat starts with an empty window")
    func newChatClearsTheTranscript() async {
        let controller = makeController()
        await ask(controller, "First?", answer: "One.")

        controller.forgetConversation()
        await ask(controller, "Unrelated?", answer: "Yes.")

        #expect(surface.model.earlier.isEmpty)
        #expect(surface.model.question == "Unrelated?")
    }

    @Test("with the box about to open in the agent's window, no chat stays up here under it")
    func agentWindowTakesTheBox() async {
        let controller = makeController()
        await ask(controller, "First?", answer: "One.")
        controller.boxOpensElsewhere = { true }

        controller.prepare(on: nil)

        #expect(!surface.isVisible)
    }

    @Test("the dictation key tucks a conversation into its chip, and closes any other answer")
    func dictationTucksAConversation() async {
        let controller = makeController()
        await ask(controller, "First?", answer: "One.")

        controller.makeWayForDictation()
        #expect(surface.isVisible && surface.isMinimized)
        controller.makeWayForDictation() // already tucked: left alone
        #expect(surface.isVisible && surface.isMinimized)

        controller.setZeroMemory(true)
        await ask(controller, "Alone?", answer: "Yes.")
        controller.makeWayForDictation()
        #expect(!surface.isVisible)
    }

    @Test("a reply in a chat still on screen joins it, however long it sat quiet")
    func replyJoinsAQuietChat() async {
        var now = Date(timeIntervalSince1970: 1_000_000)
        let chats = AskChatStore(fileURL: nil, now: { now })
        let controller = AskController(client: client, surface: surface, indicator: indicator, picker: picker,
                                       capture: { _ in Data([1]) }, memoryLimit: { 5 }, chats: chats, closeHint: "")
        await ask(controller, "Remember 27.", answer: "OK.")

        now += 2 * AskChatLog.conversationGap
        #expect(chats.currentChat == nil) // gone quiet
        await ask(controller, "What number?", answer: "27.")

        #expect(client.bodies[1].messages.map(\.content).contains("Remember 27."))
        #expect(surface.model.earlier.map(\.question) == ["Remember 27."])
        #expect(chats.log.chats.count == 1)
    }

    @Test("once that window is closed, a chat gone quiet is over: the next question starts a new one")
    func closedQuietChatIsOver() async {
        var now = Date(timeIntervalSince1970: 1_000_000)
        let chats = AskChatStore(fileURL: nil, now: { now })
        let controller = AskController(client: client, surface: surface, indicator: indicator, picker: picker,
                                       capture: { _ in Data([1]) }, memoryLimit: { 5 }, chats: chats, closeHint: "")
        await ask(controller, "Remember 27.", answer: "OK.")
        controller.dismiss()

        now += 2 * AskChatLog.conversationGap
        await ask(controller, "What number?", answer: "No idea.")

        #expect(client.bodies[1].messages.map(\.role) == ["system", "user"])
        #expect(chats.log.chats.count == 2)
    }

    @Test("a conversation is mid-answer until the last word; a single answer never holds a reply up")
    func midAnswer() async {
        let controller = makeController()
        client.tokens = ["slow ", "answer"]
        client.tokenDelay = .milliseconds(30)
        controller.prepare(on: nil)
        controller.submit("First?")
        #expect(controller.isMidAnswer)
        await settle(controller)
        #expect(!controller.isMidAnswer)
    }

    // MARK: Zero memory

    @Test("with zero memory on, a question knows nothing of the one before it, in either direction")
    func zeroMemoryForgetsBothWays() async {
        let controller = makeController()
        controller.setZeroMemory(true)
        await ask(controller, "What's 20 plus 7?", answer: "27.")
        await ask(controller, "What was the answer to my last question?", answer: "I don't know.")

        // Still on: the second question went alone.
        #expect(client.bodies[1].messages.map(\.role) == ["system", "user"])

        controller.setZeroMemory(false)
        await ask(controller, "What did I ask before?", answer: "Nothing yet.")

        // Turned off: nothing from while it was on comes along.
        #expect(client.bodies[2].messages.map(\.role) == ["system", "user"])
        #expect(controller.chats.log.chats.map(\.title) == ["What did I ask before?"])
    }

    @Test("zero memory leaves the chat before it alone: turning it off picks that chat back up")
    func zeroMemoryLeavesTheChatAlone() async {
        let controller = makeController()
        await ask(controller, "Remember 27.", answer: "OK.")
        controller.setZeroMemory(true)
        await ask(controller, "A secret aside?", answer: "Sure.")
        controller.setZeroMemory(false)
        await ask(controller, "What number?", answer: "27.")

        let sent = client.bodies[2].messages.map(\.content)
        #expect(sent.contains("Remember 27."))
        #expect(!sent.contains("A secret aside?"))
        #expect(surface.model.earlier.map(\.question) == ["Remember 27."])
        #expect(controller.chats.log.chats.count == 1)
    }

    @Test("zero memory shows one answer at a time, with nothing above it")
    func zeroMemoryIsOneAnswer() async {
        let controller = makeController()
        await ask(controller, "First?", answer: "One.")
        controller.setZeroMemory(true)
        await ask(controller, "Second?", answer: "Two.")

        #expect(surface.model.style == .single)
        #expect(surface.model.earlier.isEmpty)
        #expect(surface.model.question == "Second?")
    }

    @Test("with zero memory on, opening the box closes the last answer, as a new chat does")
    func zeroMemoryBoxReplacesTheAnswer() async {
        let controller = makeController()
        controller.setZeroMemory(true)
        await ask(controller, "First?", answer: "One.")
        #expect(surface.isVisible)

        controller.prepare(on: nil)
        #expect(!surface.isVisible)
    }

    @Test("turning zero memory on closes a conversation when the box next opens")
    func zeroMemoryClosesAConversation() async {
        let controller = makeController()
        await ask(controller, "First?", answer: "One.")
        controller.setZeroMemory(true)

        controller.prepare(on: nil)
        #expect(!surface.isVisible)
    }

    @Test("zero memory reads none of LocalFlow's memory files and saves no notes")
    func zeroMemorySkipsTheMemoryFiles() async throws {
        try folder.memory.remember("Never use tables", section: .instructions)
        let controller = makeController(memory: folder.memory)
        controller.setZeroMemory(true)
        client.tokens = ["Done.", "<remember section=\"notes\">Ships on Fridays</remember>"]
        controller.prepare(on: nil)
        controller.submit("Which project is this?")
        await settle(controller)

        let body = try #require(client.bodies.first)
        #expect(body.memory.isEmpty)
        #expect(body.messages.allSatisfy { !$0.content.contains("Never use tables") })
        #expect(surface.model.answer == "Done.")
        #expect(!folder.memoryText.contains("Ships on Fridays"))
    }

    // MARK: Screenshot mode

    @Test("screenshot mode sends only the part that was dragged out")
    func sendsOnlyTheSelection() async throws {
        let controller = makeController()
        controller.setScreenshotMode(true)
        controller.prepare(on: nil)
        picker.drag(region)
        controller.submit("What's in here?")
        await settle(controller)

        #expect(regionCaptures == [region])
        #expect(screenCaptures == 0)
        let body = try #require(client.bodies.first)
        #expect(body.sight == .selection)
        #expect(body.messages.last?.images == [Data([4, 5]).base64EncodedString()])
        #expect(surface.model.phase == .done)
    }

    @Test("screenshot mode with nothing dragged sends words alone: no picture of the screen at all")
    func nothingDraggedSendsNoPicture() async throws {
        let controller = makeController()
        controller.setScreenshotMode(true)
        controller.prepare(on: nil)
        controller.submit("What's the capital of France?")
        await settle(controller)

        #expect(screenCaptures == 0 && regionCaptures.isEmpty)
        let body = try #require(client.bodies.first)
        #expect(body.sight == .nothing)
        #expect(body.messages.last?.images == nil)
        #expect(surface.model.phase == .done)
    }

    @Test("the screen is a canvas only while the question is written, and the outline never shows")
    func canvasFollowsTheBox() async {
        let controller = makeController()
        controller.setScreenshotMode(true)
        #expect(!picker.isArmed)

        controller.prepare(on: nil)
        #expect(picker.isArmed)
        #expect(!indicator.isShowing)

        picker.drag(region)
        client.tokenDelay = .milliseconds(30)
        controller.submit("What's this?")
        #expect(!picker.isArmed)
        #expect(picker.selection == nil)
        #expect(!indicator.isShowing) // not even while it works on the answer
        await settle(controller)
        #expect(!indicator.isShowing)
    }

    @Test("Esc, ✕ and closing the answer all give the screen back and drop what was dragged")
    func everyExitDisarms() async {
        let controller = makeController()
        controller.setScreenshotMode(true)

        controller.prepare(on: nil)
        picker.drag(region)
        controller.cancelPreparing()
        #expect(!picker.isArmed && picker.selection == nil)

        controller.prepare(on: nil)
        controller.dismiss()
        #expect(!picker.isArmed)

        controller.prepare(on: nil)
        controller.submit("   ")
        #expect(!picker.isArmed)
    }

    @Test("a part dragged for one question is never reused for the next")
    func selectionIsUsedOnce() async {
        let controller = makeController()
        controller.setScreenshotMode(true)
        controller.prepare(on: nil)
        picker.drag(region)
        controller.submit("First?")
        await settle(controller)

        controller.prepare(on: nil)
        controller.submit("Second?")
        await settle(controller)

        #expect(regionCaptures.count == 1)
        #expect(client.bodies.last?.sight == .nothing)
    }

    @Test("flipping the switch with the box open swaps the outline and the canvas")
    func switchFlipsLive() {
        let controller = makeController()
        controller.prepare(on: nil)
        #expect(indicator.isShowing && !picker.isArmed)

        controller.setScreenshotMode(true)
        #expect(!indicator.isShowing && picker.isArmed)

        controller.setScreenshotMode(false)
        #expect(indicator.isShowing && !picker.isArmed)
    }

    @Test("in agent mode the screen is never a canvas: the agent's outline shows instead")
    func agentModeHasNoCanvas() {
        let controller = makeController()
        controller.setScreenshotMode(true)
        controller.setAgentMode(true)

        controller.prepare(on: nil)
        #expect(!picker.isArmed)
        #expect(indicator.isShowing && indicator.tint == .agent)

        controller.setAgentMode(false)
        #expect(picker.isArmed && !indicator.isShowing)
    }

    @Test("with the switch off, the whole screen goes along and the outline shows, as before")
    func fullScreenUnchanged() async throws {
        let controller = makeController()
        controller.prepare(on: nil)
        #expect(indicator.isShowing && !picker.isArmed)
        controller.submit("What's this?")
        await settle(controller)

        #expect(screenCaptures == 1 && regionCaptures.isEmpty)
        #expect(try #require(client.bodies.first).sight == .screen)
    }

    @Test("a part that can't be captured says so instead of answering blind")
    func regionCaptureFails() async {
        let controller = AskController(client: client, surface: surface, indicator: indicator, picker: picker,
                                       capture: { _ in Data([1]) },
                                       captureRegion: { _ in throw AskError.screenCaptureFailed("that display is gone") },
                                       closeHint: "")
        controller.setScreenshotMode(true)
        controller.prepare(on: nil)
        picker.drag(region)
        controller.submit("What's this?")
        await settle(controller)

        #expect(client.bodies.isEmpty)
        if case .failed = surface.model.phase {} else { Issue.record("expected a failure, got \(surface.model.phase)") }
    }

    // MARK: Both at once

    @Test("screenshot mode and zero memory together: one cropped picture, no history, nothing kept")
    func bothSwitches() async throws {
        let controller = makeController()
        await ask(controller, "Earlier?", answer: "Yes.")
        controller.setScreenshotMode(true)
        controller.setZeroMemory(true)
        controller.prepare(on: nil)
        picker.drag(region)
        client.tokens = ["Cropped."]
        controller.submit("And this?")
        await settle(controller)

        let body = try #require(client.bodies.last)
        #expect(body.sight == .selection)
        #expect(body.messages.map(\.role) == ["system", "user"])
        #expect(controller.chats.log.chats.map(\.title) == ["Earlier?"])
        #expect(surface.model.style == .single)
    }
}

@MainActor
@Suite("Ask: the answer window's size and the box inside it")
struct AnswerWindowTests {
    @Test("dragging the grabber up makes the conversation taller, down shorter, within limits")
    func transcriptHeight() {
        #expect(TranscriptHeight.dragged(from: 300, pointerStart: 500, pointer: 620, limit: 700) == 420)
        #expect(TranscriptHeight.dragged(from: 300, pointerStart: 500, pointer: 400, limit: 700) == 200)
        #expect(TranscriptHeight.dragged(from: 300, pointerStart: 500, pointer: 100, limit: 700) == TranscriptHeight.minimum)
        #expect(TranscriptHeight.dragged(from: 300, pointerStart: 500, pointer: 2_000, limit: 700) == 700)
    }

    @Test("the tallest conversation leaves room for the rest of the window on the screen")
    func transcriptLimit() {
        let limit = TranscriptHeight.limit(visibleHeight: 900)
        #expect(limit == 900 - TranscriptHeight.chrome)
        #expect(TranscriptHeight.limit(visibleHeight: 200) == TranscriptHeight.minimum)
    }

    @Test("a saved height is used only when it's a real one")
    func savedHeight() {
        #expect(TranscriptHeight.saved(0, limit: 700) == nil)
        #expect(TranscriptHeight.saved(-5, limit: 700) == nil)
        #expect(TranscriptHeight.saved(420, limit: 700) == 420)
        #expect(TranscriptHeight.saved(5_000, limit: 700) == 700)
        #expect(TranscriptHeight.saved(10, limit: 700) == TranscriptHeight.minimum)
    }

    @Test("a chat's turns become the transcript above the newest question")
    func turnsFromAChat() {
        let chat = AskChat(id: UUID(), turns: [
            AskChatTurn(question: "One?", answer: "1.", askedAt: Date()),
            AskChatTurn(question: "Two?", answer: "2.", askedAt: Date()),
        ])
        let turns = AnswerTurn.earlier(in: chat)
        #expect(turns.map(\.question) == ["One?", "Two?"])
        #expect(turns.map(\.id) == chat.turns.map(\.id))
        #expect(AnswerTurn.earlier(in: nil).isEmpty)
    }

    @Test("the window is a conversation with a box only when it shows one")
    func whichWindowsTakeTheBox() {
        let model = AnswerModel()
        model.style = .single
        #expect(!model.takesFollowUps)
        model.style = .conversation
        #expect(model.takesFollowUps)
    }
}
