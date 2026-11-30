import AppKit
import SwiftUI
import Testing
@testable import LocalFlow

@MainActor
@Suite("Ask: how the answer window looks as a conversation and as one answer")
struct AnswerWindowRenderTests {
    private static let earlier = [
        AnswerTurn(id: UUID(), question: "What's 20 plus 7?", answer: "27."),
        AnswerTurn(id: UUID(), question: "And doubled?", answer: "**54.** That's 27 times 2."),
    ]

    private func model(style: AnswerStyle, phase: AnswerPhase, earlier: [AnswerTurn] = []) -> AnswerModel {
        let model = AnswerModel()
        model.begin(question: "What's my 95% confidence interval and what do I write next?", earlier: earlier, style: style)
        model.phase = phase
        if phase == .answering || phase == .done {
            model.answer = "Your 95% percentile CI is **3.62 to 3.75**.\n```r\nmean_bar + c(-1, 1) * 1.96 * se\n```"
        }
        return model
    }

    private func render(_ view: AnswerView) throws -> NSImage {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return try #require(renderer.nsImage)
    }

    private func save(_ image: NSImage, _ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["LOCALFLOW_SNAPSHOT_DIR"],
              let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    @Test("a conversation renders with what was said before, the newest answer and the resting box",
          arguments: [AnswerPhase.thinking, .done, .failed("Ollama isn't running. Start it, then ask again.")])
    func conversation(phase: AnswerPhase) throws {
        let one = try render(AnswerView(model: model(style: .conversation, phase: phase), closeHint: "Esc to minimize",
                                        scrolls: false, replyHint: "Right ⌥ to reply"))
        let three = try render(AnswerView(model: model(style: .conversation, phase: phase, earlier: Self.earlier),
                                          closeHint: "Esc to minimize", scrolls: false, replyHint: "Right ⌥ to reply"))

        #expect(one.size.width == AnswerPanel.width)
        #expect(three.size.height > one.size.height) // the earlier turns are in it
        try save(three, "conversation-\(phase.name)")
    }

    @Test("with the box open in it, the conversation is taller by the box and loses the close hint")
    func conversationWithTheBox() throws {
        let input = ComposerModel()
        input.mode = .typing
        input.text = "and as a percentage?"
        input.flip(.screenshot)
        let resting = try render(AnswerView(model: model(style: .conversation, phase: .done, earlier: Self.earlier),
                                            closeHint: "Esc to minimize", scrolls: false, replyHint: "Right ⌥ to reply"))
        let open = try render(AnswerView(model: model(style: .conversation, phase: .done, earlier: Self.earlier),
                                         closeHint: "Esc to minimize", scrolls: false, input: input, showsInput: true))

        #expect(open.size.height > resting.size.height)
        try save(open, "conversation-box")
    }

    @Test("a zero-memory answer is one question and its answer, with Next chat once it's done")
    func singleAnswer() throws {
        let working = try render(AnswerView(model: model(style: .single, phase: .thinking), closeHint: "Esc to minimize",
                                            scrolls: false))
        let done = try render(AnswerView(model: model(style: .single, phase: .done), closeHint: "Esc to minimize",
                                         scrolls: false))
        // Whatever was said before never shows above a single answer.
        let withEarlier = try render(AnswerView(model: model(style: .single, phase: .done, earlier: Self.earlier),
                                                closeHint: "Esc to minimize", scrolls: false))

        #expect(done.size.height > working.size.height)
        #expect(withEarlier.size == done.size)
        try save(done, "single-done")
        try save(working, "single-thinking")
    }

    @Test("the Ask box renders with its switches off and on")
    func boxWithSwitches() throws {
        let model = ComposerModel()
        model.mode = .typing
        let off = try #require(ImageRenderer(content: AskComposerView(model: model)).nsImage)
        model.flip(.screenshot)
        model.flip(.zeroMemory)
        let renderer = ImageRenderer(content: AskComposerView(model: model))
        renderer.scale = 2
        let on = try #require(renderer.nsImage)

        #expect(off.size == AskComposerView.size)
        #expect(on.size == AskComposerView.size)
        try save(on, "composer-switches-on")
    }
}

private extension AnswerPhase {
    var name: String {
        switch self {
        case .looking: return "looking"
        case .thinking: return "thinking"
        case .answering: return "answering"
        case .done: return "done"
        case .failed: return "failed"
        }
    }
}

/// A pointer the tests move.
@MainActor
private final class FakePointer {
    var location = CGPoint(x: 400, y: 400)
}

@MainActor
@Suite("Ask: the box inside the answer window, and its grabber")
struct AnswerWindowBoxTests {
    private let pointer = FakePointer()

    private func makePanel(saved: Double = 0, save: @escaping @MainActor (Double) -> Void = { _ in }) -> AnswerPanel {
        _ = NSApplication.shared
        let pointer = self.pointer
        return AnswerPanel(closeHint: "Esc", pointerLocation: { pointer.location },
                           savedHeight: { saved }, saveHeight: save)
    }

    @Test("only a window showing a chat takes the box")
    func onlyConversationsHost() {
        let panel = makePanel()
        #expect(!panel.hasConversation) // nothing is up
        panel.model.style = .single
        #expect(!panel.hasConversation)
    }

    @Test("closing the box with nothing on screen changes nothing")
    func hideInputWithoutABox() {
        let panel = makePanel()
        panel.hideInput(after: .cancelled)
        #expect(!panel.isTakingInput && !panel.isVisible)
    }

    @Test("the grabber makes the conversation taller as the pointer goes up, and saves where it's let go")
    func grabberResizes() {
        var saved: [Double] = []
        let panel = makePanel(save: { saved.append($0) })
        panel.model.bodyHeight = 200
        #expect(panel.model.shownTranscriptHeight == 200)

        panel.resizeMoved() // grabbed
        pointer.location.y += 150
        panel.resizeMoved()
        #expect(panel.model.transcriptHeight == 350)
        pointer.location.y -= 100
        panel.resizeMoved()
        #expect(panel.model.transcriptHeight == 250)
        #expect(saved.isEmpty) // not until it's let go

        panel.resizeEnded()
        #expect(saved == [250])
    }

    @Test("a second drag starts from where the first one left it")
    func grabberDragsAgain() {
        let panel = makePanel()
        panel.model.bodyHeight = 200
        panel.resizeMoved()
        pointer.location.y += 100
        panel.resizeMoved()
        panel.resizeEnded()

        pointer.location.y = 50 // grabbed somewhere else entirely
        panel.resizeMoved()
        #expect(panel.model.transcriptHeight == 300)
        pointer.location.y += 20
        panel.resizeMoved()
        #expect(panel.model.transcriptHeight == 320)
    }

    @Test("the conversation never gets shorter than its minimum, and a double-click fits it again")
    func grabberLimitsAndReset() {
        var saved: [Double] = []
        let panel = makePanel(save: { saved.append($0) })
        panel.model.bodyHeight = 200
        panel.resizeMoved()
        pointer.location.y -= 5_000
        panel.resizeMoved()
        #expect(panel.model.transcriptHeight == TranscriptHeight.minimum)

        panel.resizeReset()
        #expect(panel.model.transcriptHeight == nil)
        #expect(panel.model.shownTranscriptHeight == 200)
        #expect(saved.last == 0)
    }

    @Test("VoiceOver's up and down move the height a step at a time and save it")
    func grabberNudges() {
        var saved: [Double] = []
        let panel = makePanel(save: { saved.append($0) })
        panel.model.bodyHeight = 200

        panel.resizeNudged(by: TranscriptHeight.step)
        #expect(panel.model.transcriptHeight == 200 + TranscriptHeight.step)
        panel.resizeNudged(by: -TranscriptHeight.step)
        #expect(panel.model.transcriptHeight == 200)
        #expect(saved == [Double(200 + TranscriptHeight.step), 200])
    }

    @Test("a fitted conversation stops growing at the usual limit, and a dragged one keeps its height")
    func shownHeight() {
        let model = AnswerModel()
        model.bodyHeight = 2_000
        #expect(model.shownTranscriptHeight == TranscriptHeight.fitLimit)
        model.transcriptHeight = 600
        #expect(model.shownTranscriptHeight == 600)
        model.bodyHeight = 40
        #expect(model.shownTranscriptHeight == 600)
    }

    @Test("a question joining a conversation on screen keeps the window's measured size; a new window starts over")
    func joiningKeepsTheLayout() {
        let model = AnswerModel()
        model.begin(question: "First?", earlier: [], style: .conversation)
        model.bodyHeight = 240
        model.answer = "One."
        model.phase = .done

        model.begin(question: "Second?", earlier: [AnswerTurn(id: UUID(), question: "First?", answer: "One.")],
                    style: .conversation, keepingLayout: true)
        #expect(model.bodyHeight == 240)
        #expect(model.answer.isEmpty && model.phase == .looking)
        #expect(model.earlier.count == 1)

        model.begin(question: "Alone?", earlier: [], style: .single)
        #expect(model.bodyHeight == 0)
        #expect(model.earlier.isEmpty)
    }
}
