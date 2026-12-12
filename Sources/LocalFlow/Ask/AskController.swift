import AppKit
import Foundation

/// Where the answer shows. The floating bubble in the app; a fake in tests.
@MainActor
protocol AnswerSurface: AnyObject {
    var model: AnswerModel { get }
    /// Up in any form: the full bubble or the minimized chip.
    var isVisible: Bool { get }
    var isMinimized: Bool { get }
    var onClose: (() -> Void)? { get set }
    /// The user minimized or expanded it (the – button, the chip, or covering it).
    var onMinimizeChange: (() -> Void)? { get set }
    /// The Chats button.
    var onOpenChats: (() -> Void)? { get set }
    /// The resting box in a conversation, or Next chat under a single answer.
    var onAskAgain: (() -> Void)? { get set }
    /// The New chat button in a conversation.
    var onNewChat: (() -> Void)? { get set }
    /// The question goes up: under the chat so far (a conversation, which it joins in
    /// place when one is already showing), or on its own.
    func show(question: String, earlier: [AnswerTurn], style: AnswerStyle, on screen: NSScreen?)
    func hide()
    func minimize()
    func expand()
    func updateCloseHint(_ hint: String)
    /// What a conversation says: on its resting box, which key opens it ("Right ⌥ to
    /// reply"), and under it how to put the window away.
    func updateConversationHints(reply: String, close: String)
}

extension AnswerSurface {
    func updateConversationHints(reply: String, close: String) {}

    /// A conversation's first question.
    func show(question: String, on screen: NSScreen?) {
        show(question: question, earlier: [], style: .conversation, on: screen)
    }
}

/// The "I'm looking at your screen" signal. The outline in the app: blue for Ask, green
/// for the agent.
@MainActor
protocol ListeningIndicator: AnyObject {
    var tint: GlowTint { get set }
    func show(on screen: NSScreen?)
    func hide()
}

extension AnswerPanel: AnswerSurface {}
extension ScreenGlow: ListeningIndicator {}

/// Ask's answering half: takes a finished question, screenshots the display, streams
/// the model's answer into the answer window where the pill appears, and logs it in the
/// chat history, whose current chat gives follow-ups their context and stays on screen
/// as a conversation. The Ask box (AskSession) writes the question, and its two switches
/// change what goes with it: screenshot mode sends only the part of the screen dragged
/// out (or no picture), and zero memory sends and keeps nothing else at all.
@MainActor
final class AskController {
    typealias ScreenCapture = @MainActor (NSScreen?) async throws -> Data
    typealias PartCapture = @MainActor (ScreenRegion) async throws -> Data

    /// What a question is answered from.
    private enum Look {
        case screen
        case region(ScreenRegion)
        case nothing

        var sight: AskSight {
            switch self {
            case .screen: return .screen
            case .region: return .selection
            case .nothing: return .nothing
            }
        }
    }

    /// Set in tests; otherwise the engine picked in Settings answers.
    private let fixedClient: AskModelClient?
    private var client: AskModelClient {
        if let fixedClient { return fixedClient }
        switch engine() {
        case .local: return OllamaClient()
        case .chatGPT: return CodexClient(model: settings.effectiveAskModel)
        case .claude: return ClaudeClient(model: settings.effectiveAskModel)
        case .api: return APIClient(provider: settings.askAPIProvider, model: settings.effectiveAskModel)
        }
    }
    private let answerPanel: AnswerSurface
    private let glow: ListeningIndicator
    /// The screenshot-mode canvas, where the part Ask may see is dragged out.
    private let picker: RegionPicking
    private let captureScreen: ScreenCapture
    private let captureRegion: PartCapture
    /// How many of the current chat's turns a follow-up carries on the on-device model
    /// (read per ask). A cloud model gets the whole chat.
    private let memoryLimit: @MainActor () -> Int
    /// The engine picked in Settings (read per ask).
    private let engine: @MainActor () -> AskEngine
    /// LocalFlow's memory files, read fresh for every question; none in most tests.
    private let flowMemory: FlowMemory?
    private let settings = Settings.shared
    /// Every finished answer; never in the event log.
    let chats: AskChatStore
    /// Bumped by New Chat, so an answer still arriving when it's pressed stays out of
    /// the new conversation.
    private var memoryEpoch = 0

    /// An answer went up, came down, minimized or expanded.
    var onChange: (() -> Void)?
    /// The answer's Chats button.
    var onOpenChats: (() -> Void)?
    /// The resting box in a conversation, or Next chat: open the box again.
    var onAskAgain: (() -> Void)?
    /// The conversation's New chat button.
    var onNewChat: (() -> Void)?

    /// The answer window as a place for the box, while it shows a conversation.
    var boxHost: BoxHost? { answerPanel as? BoxHost }
    /// Whether the box is about to open in another window (the agent's, while it has a
    /// conversation): then no chat stays up here for it to be written under.
    var boxOpensElsewhere: (() -> Bool)?
    /// The chat on screen, so a reply joins it even after it has gone quiet.
    private var shownChat: AskChat.ID?

    private var screen: NSScreen?
    /// The Ask window is open: the user is asking about this screen.
    private var isComposing = false
    /// The box's switches and mode, as they are now.
    private var screenshotMode = false
    private var zeroMemory = false
    private var agentMode = false
    /// What the answer being worked on was sent with.
    private var runSight = AskSight.screen
    private var run: Task<Void, Never>?
    /// Bumped by every dismiss/submit so a cancelled run can never touch a newer bubble.
    private var generation = 0

    init(client: AskModelClient? = nil,
         surface: AnswerSurface? = nil,
         indicator: ListeningIndicator? = nil,
         picker: RegionPicking? = nil,
         capture: @escaping ScreenCapture = AskController.captureDisplay,
         captureRegion: @escaping PartCapture = { try await ScreenCapturer.capturePNG(region: $0) },
         memoryLimit: @escaping @MainActor () -> Int = { Settings.shared.askMemoryTurns },
         engine: @escaping @MainActor () -> AskEngine = { Settings.shared.askEngine },
         memory: FlowMemory? = nil,
         chats: AskChatStore? = nil,
         closeHint: String) {
        fixedClient = client
        self.memoryLimit = memoryLimit
        self.engine = engine
        flowMemory = memory
        self.chats = chats ?? AskChatStore(fileURL: nil)
        answerPanel = surface ?? AnswerPanel(closeHint: closeHint)
        glow = indicator ?? ScreenGlow()
        self.picker = picker ?? RegionPicker()
        captureScreen = capture
        self.captureRegion = captureRegion
        answerPanel.updateCloseHint(closeHint)
        answerPanel.onClose = { [weak self] in self?.dismiss() }
        answerPanel.onOpenChats = { [weak self] in self?.onOpenChats?() }
        answerPanel.onAskAgain = { [weak self] in self?.onAskAgain?() }
        answerPanel.onNewChat = { [weak self] in self?.onNewChat?() }
        answerPanel.onMinimizeChange = { [weak self] in
            self?.updateOutline()
            self?.onChange?()
        }
    }

    static func captureDisplay(_ screen: NSScreen?) async throws -> Data {
        guard let screen else { throw AskError.screenCaptureFailed("no display found") }
        return try await ScreenCapturer.capturePNG(of: screen)
    }

    /// A bubble or chip is up, or an answer is on its way.
    var isActive: Bool { answerPanel.isVisible || run != nil }

    /// The full bubble is up (not minimized): what Fn closes.
    var isExpanded: Bool { answerPanel.isVisible && !answerPanel.isMinimized }

    var presence: AnswerPresence {
        guard answerPanel.isVisible else { return .none }
        return answerPanel.isMinimized ? .tucked : .open
    }

    /// Esc: tuck the answer into the corner chip (it keeps coming).
    func minimize() { answerPanel.minimize() }

    /// Esc on the chip: bring the answer back.
    func expand() { answerPanel.expand() }

    /// An answer is being worked on (capturing or streaming).
    var isRunning: Bool { run != nil }

    /// Turns the next question carries along.
    var rememberedTurns: Int { chats.memory(limit: turnLimit).count }

    /// The on-device model reads only the last few turns; a cloud model the whole chat.
    private var turnLimit: Int? { engine().carriesWholeChat ? nil : memoryLimit() }

    /// The next question starts a new chat; the history keeps the old one.
    func forgetConversation() {
        chats.startNewChat()
        memoryEpoch += 1
        shownChat = nil
    }

    /// An answer is arriving in a conversation: the next reply waits for it, so it isn't
    /// cut off half-said and lost from the chat.
    var isMidAnswer: Bool { run != nil && showsConversation }

    /// The dictation key was pressed, and its pill sits where the answer does. A
    /// conversation tucks into its chip (the Ask key brings it back); any other answer closes.
    func makeWayForDictation() {
        guard isExpanded else { return }
        if showsConversation {
            answerPanel.minimize()
        } else {
            dismiss()
        }
    }

    /// New chat from the conversation or the menu: the old one leaves the screen (it
    /// stays in the history) and the next question starts fresh.
    func startNewChat() {
        if showsConversation { dismiss() }
        forgetConversation()
    }

    func updateCloseHint(_ hint: String) {
        answerPanel.updateCloseHint(hint)
    }

    func updateConversationHints(reply: String, close: String) {
        answerPanel.updateConversationHints(reply: reply, close: close)
    }

    /// A chat is on screen (as the window or its chip) for the next question to join.
    private var showsConversation: Bool { answerPanel.isVisible && answerPanel.model.takesFollowUps }

    /// The Ask box is opening. A conversation stays up for the question to join (tucked
    /// away, it comes back), and one that was closed comes back too: the chat the next
    /// question would join anyway is put back on screen, so it's written under what was
    /// said. Any other answer closes, as it does for every question with zero memory on.
    /// The model starts loading while the user talks or types, and the screen is outlined
    /// (left out of the screenshot), or in screenshot mode becomes the canvas.
    func prepare(on screen: NSScreen?) {
        let carriesOn = !zeroMemory && boxOpensElsewhere?() != true
        if showsConversation, carriesOn {
            if answerPanel.isMinimized { answerPanel.expand() }
            // Still on screen, it's still the chat being talked in, however long it sat.
            if let shownChat, chats.currentChat?.id != shownChat { chats.continueChat(shownChat) }
        } else {
            dismiss()
            if carriesOn, !agentMode { reopenCurrentChat(on: screen) }
        }
        self.screen = screen
        let client = self.client
        let model = settings.effectiveAskModel
        Task.detached(priority: .utility) { await client.preload(model: model) }
        isComposing = true
        updateOutline()
    }

    /// Puts the chat the next question joins (the one just closed, unless it's gone quiet
    /// or a new one was started) back on screen as it was left: its last answer under
    /// everything before it. Nothing is asked or sent.
    private func reopenCurrentChat(on screen: NSScreen?) {
        guard let chat = chats.currentChat else { return }
        let turns = AnswerTurn.earlier(in: chat)
        guard let last = turns.last else { return }
        answerPanel.show(question: last.question, earlier: Array(turns.dropLast()), style: .conversation, on: screen)
        answerPanel.model.answer = last.answer
        answerPanel.model.phase = .done
        shownChat = chat.id
        onChange?()
    }

    /// The Ask window closed without sending.
    func cancelPreparing() {
        isComposing = false
        updateOutline()
    }

    /// The box switched between Ask and agent mode: the outline goes blue or green with it.
    func setAgentMode(_ agentMode: Bool) {
        self.agentMode = agentMode
        glow.tint = agentMode ? .agent : .ask
        updateOutline()
    }

    /// Screenshot mode (4): Ask sees only the part of the screen dragged out, so the
    /// outline goes and the screen becomes the canvas while a question is written.
    func setScreenshotMode(_ on: Bool) {
        screenshotMode = on
        updateOutline()
    }

    /// Zero memory (5): from the next question on, each one stands alone.
    func setZeroMemory(_ on: Bool) {
        zeroMemory = on
    }

    /// The blue outline means "Ask is looking at this screen": while the question is
    /// being written, then until the first word. Never over an answer, never minimized.
    /// In screenshot mode Ask doesn't look at the screen, so there's no outline: while the
    /// question is written the screen is the canvas instead, and at every other moment
    /// (sent, cancelled, closed, in agent mode) clicks go to the apps again.
    private func updateOutline() {
        let picks = screenshotMode && !agentMode
        if isComposing, picks {
            picker.arm()
        } else {
            picker.disarm()
        }
        let phase = answerPanel.model.phase
        let looking = run != nil && isExpanded && (phase == .looking || phase == .thinking) && runSight == .screen
        if (isComposing && !picks) || looking {
            glow.show(on: screen)
        } else {
            glow.hide()
        }
    }

    /// What the next question is answered from. Read before the canvas is put away.
    private func look() -> Look {
        guard screenshotMode else { return .screen }
        return picker.selection.map(Look.region) ?? .nothing
    }

    /// Answer a question about the screen as it is right now: all of it, the dragged
    /// part, or (screenshot mode with nothing dragged) none of it. It joins the chat on
    /// screen, unless zero memory is on: then it goes alone and shows alone.
    func submit(_ question: String) {
        let question = String(question.trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(engine().maxQuestionLength))
        let look = look()
        isComposing = false
        guard !question.isEmpty else {
            updateOutline()
            return
        }
        generation += 1
        let current = generation
        run?.cancel()
        let isFresh = zeroMemory
        runSight = look.sight
        answerPanel.show(question: question, earlier: isFresh ? [] : AnswerTurn.earlier(in: chats.currentChat),
                         style: isFresh ? .single : .conversation, on: screen)
        run = Task { [weak self] in
            await self?.respond(question: question, generation: current, look: look, isFresh: isFresh)
            if self?.generation == current {
                self?.run = nil
                self?.updateOutline()
            }
        }
        updateOutline()
        onChange?()
    }

    func dismiss() {
        let wasActive = isActive
        shownChat = nil
        generation += 1
        run?.cancel()
        run = nil
        isComposing = false
        answerPanel.hide()
        updateOutline()
        if wasActive { onChange?() }
    }

    /// The picture a question goes with: the display, the dragged part of one, or none.
    private func picture(for look: Look) async throws -> Data? {
        switch look {
        case .screen: return try await captureScreen(screen)
        case .region(let region): return try await captureRegion(region)
        case .nothing: return nil
        }
    }

    /// What the model is sent. With zero memory that's the question (and its picture)
    /// alone: none of the chat, none of the memory files. `conversation` is the kept
    /// conversation it goes into, for an engine that keeps them; the chat so far goes
    /// along as text too, for when that conversation has to be started from it.
    /// `chat` is the one the question was asked in, which another may have replaced as
    /// the current one by now.
    private func request(question: String, png: Data?, sight: AskSight, isFresh: Bool, chat: AskChat?,
                         conversation: AskConversationUse?) -> OllamaChatBody {
        let history = isFresh ? []
            : AskMemory.fitting(chat?.memory(limit: turnLimit) ?? [], budget: engine().historyBudget)
        var body = OllamaChatBody.ask(model: settings.effectiveAskModel, question: question,
                                      imageBase64: png?.base64EncodedString(), sight: sight, history: history,
                                      memory: isFresh ? "" : flowMemory?.promptSection(for: .ask) ?? "")
        body.conversation = conversation
        return body
    }

    /// A finished answer goes in the chat it was asked in, and its notes in the memory
    /// files. `session` is the kept conversation that took it, if one did. Never called
    /// with zero memory on.
    private func keep(question: String, reply: (visible: String, notes: [RememberTags.Note]), askedIn: AskChat.ID?,
                      epoch: Int, session: UUID?) {
        chats.record(question: question, answer: reply.visible, in: askedIn, joinsConversation: epoch == memoryEpoch,
                     session: session)
        // The chat just added to is the first in the log.
        if epoch == memoryEpoch { shownChat = chats.log.chats.first?.id }
        flowMemory?.remember(RememberTags.allowed(reply.notes, question: question))
    }

    /// Streams one answer into the window. Returns everything the engine sent (remember
    /// tags included; the window shows it without them), or nil when a newer question
    /// took over meanwhile.
    private func stream(_ body: OllamaChatBody, from client: AskModelClient, isCurrent: () -> Bool,
                        onFirstWord: () -> Void) async throws -> String? {
        let model = answerPanel.model
        var raw = ""
        for try await token in client.stream(body) {
            guard isCurrent() else { return nil }
            if raw.isEmpty {
                onFirstWord()
                model.phase = .answering
                updateOutline()
            }
            raw += token
            model.answer = RememberTags.split(raw).visible
        }
        return isCurrent() ? raw : nil
    }

    /// - Parameter isFresh: zero memory. Nothing earlier goes along (no chat, no memory
    ///   files) and nothing is kept (no chat log, no notes, no kept conversation).
    private func respond(question: String, generation: Int, look: Look, isFresh: Bool) async {
        let model = answerPanel.model
        let isCurrent = { [weak self] in self?.generation == generation && !Task.isCancelled }
        let started = ContinuousClock.now
        let epoch = memoryEpoch
        // The answer belongs to the chat it was asked in, even if another is picked up
        // meanwhile. (A question cancelled or failed partway stays in the kept conversation
        // though it's not in the chat: Claude then knows a little more than the chat shows,
        // never less.)
        let askedIn = chats.currentChat
        func fail(_ message: String) {
            guard isCurrent() else { return }
            model.phase = .failed(message)
            updateOutline()
            SoundPlayer.playError()
        }

        let png: Data?
        do {
            png = try await picture(for: look)
        } catch {
            FlowLog.shared.write("ask screen capture failed: \(error.localizedDescription)")
            fail((error as? AskError)?.message ?? AskError.screenCaptureFailed(error.localizedDescription).message)
            return
        }
        guard isCurrent() else { return }
        model.phase = .thinking

        let client = self.client
        let plans = AskConversations.plans(session: askedIn?.claudeSession, keepsConversations: client.keepsConversations,
                                           isFresh: isFresh)
        var firstToken: Duration?
        for (attempt, plan) in plans.enumerated() {
            let body = request(question: question, png: png, sight: look.sight, isFresh: isFresh, chat: askedIn,
                               conversation: plan)
            // A conversation started for this question that no chat ends up holding (it
            // failed, was cancelled, or was logged apart) is deleted, picture included.
            defer {
                if let plan, !plan.resumes { chats.dropSession(plan.id) }
            }
            do {
                guard let raw = try await stream(body, from: client, isCurrent: isCurrent,
                                                 onFirstWord: { firstToken = started.duration(to: .now) }) else { return }
                let reply = RememberTags.split(raw)
                guard !reply.visible.isEmpty else {
                    fail("The model sent back an empty answer. Ask again.")
                    return
                }
                model.phase = .done
                if !isFresh { keep(question: question, reply: reply, askedIn: askedIn?.id, epoch: epoch, session: plan?.id) }
                FlowLog.shared.write("ask answered: question \(question.count) chars, image \((png?.count ?? 0) / 1024) KB, "
                    + "first token \(firstToken.map { "\($0)" } ?? "-"), \(model.answer.count) chars in \(started.duration(to: .now))")
                return
            } catch AskError.claudeConversation where attempt < plans.count - 1 {
                // Nothing was said yet, so the question can go another way.
                guard isCurrent() else { return }
                FlowLog.shared.write("ask kept conversation failed (\(plan?.resumes == true ? "continuing" : "starting")), asking another way")
            } catch is CancellationError {
                return // a newer question took over
            } catch {
                FlowLog.shared.write("ask failed: \((error as? AskError)?.logName ?? String(describing: type(of: error)))")
                fail((error as? AskError)?.message ?? error.localizedDescription)
                return
            }
        }
    }
}
