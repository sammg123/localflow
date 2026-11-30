import SwiftUI

enum AnswerPhase: Equatable {
    /// Question sent; the screenshot is being taken.
    case looking
    /// The model has the question and screenshot; no words yet (longer when it's cold).
    case thinking
    /// Tokens are arriving.
    case answering
    case done
    case failed(String)
}

@MainActor
final class AnswerModel: ObservableObject {
    @Published var question = ""
    @Published var answer = ""
    @Published var phase: AnswerPhase = .looking
    /// Natural height of the answer body, measured inside the scroll view.
    @Published var bodyHeight: CGFloat = 0
    /// What was said before the newest question in this chat (a conversation only).
    @Published var earlier: [AnswerTurn] = []
    @Published var style: AnswerStyle = .conversation
    /// How tall the grabber left the conversation; nil while it fits what's said.
    @Published var transcriptHeight: CGFloat?
    /// When the question was sent, for the "Thinking · 5s" counter.
    private(set) var sentAt = Date()

    var isWorking: Bool { phase == .looking || phase == .thinking || phase == .answering }

    /// A conversation has a box to carry on in; a single answer is replaced by the next.
    var takesFollowUps: Bool { style == .conversation }

    /// The conversation's height on screen.
    var shownTranscriptHeight: CGFloat { transcriptHeight ?? min(bodyHeight, TranscriptHeight.fitLimit) }

    func reset() {
        question = ""
        answer = ""
        earlier = []
        phase = .looking
        bodyHeight = 0
        sentAt = Date()
    }

    /// A new question goes up. `keepingLayout` when it joins a conversation already on
    /// screen, so the window doesn't blink back to unmeasured.
    func begin(question: String, earlier: [AnswerTurn], style: AnswerStyle, keepingLayout: Bool = false) {
        let measured = bodyHeight
        reset()
        self.question = question
        self.earlier = earlier
        self.style = style
        if keepingLayout { bodyHeight = measured }
    }
}

/// What the bubble says before the first word arrives.
enum WorkingLabel {
    /// A cold model can take 10+ seconds; counting shows it hasn't stalled.
    static let countAfter: TimeInterval = 3

    static func text(for phase: AnswerPhase, elapsed: TimeInterval) -> String {
        let base = phase == .looking ? "Looking at your screen" : "Thinking"
        guard elapsed >= countAfter else { return base }
        return "\(base) · \(Int(elapsed))s"
    }
}

/// Three blue dots that ripple while Ask is working. Still under Reduce Motion.
struct ThinkingDots: View {
    var size: CGFloat = 7
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: size * 0.7) {
                ForEach(0..<3, id: \.self) { index in
                    let wave = reduceMotion ? 0.5 : (sin(time * 2 * .pi / 1.1 - Double(index) * 0.9) + 1) / 2
                    Circle()
                        .fill(AnswerView.askBlue)
                        .frame(width: size, height: size)
                        .scaleEffect(0.7 + 0.3 * wave)
                        .opacity(0.35 + 0.65 * wave)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Ask's answer window. Same black card as the live window, with a blue edge so it reads
/// as Ask rather than dictation. In a conversation it shows the chat so far with the
/// newest answer under it and a box to carry on in, and a grabber at the top makes it
/// taller or shorter. With zero memory it's one question and its answer, and Next chat.
struct AnswerView: View {
    @ObservedObject var model: AnswerModel
    var closeHint: String
    /// False in render tests: ImageRenderer can't draw a ScrollView.
    var scrolls = true
    /// Ask's box, while it's open in this window (a stand-in otherwise).
    @ObservedObject var input = ComposerModel()
    var showsInput = false
    /// On the resting box: which key opens it.
    var replyHint = ""
    /// Under a conversation: how to put the window away (the resting box covers replying).
    var conversationCloseHint = ""
    var onCopy: () -> Void = {}
    var onOpenChats: () -> Void = {}
    var onMinimize: () -> Void = {}
    var onClose: () -> Void = {}
    /// How far the pointer has come, and where in the bubble it went down.
    var onDragMoved: (CGSize, CGPoint) -> Void = { _, _ in }
    var onDragEnded: () -> Void = {}
    /// The resting box, or Next chat: open the box for another question.
    var onAskAgain: () -> Void = {}
    var onNewChat: () -> Void = {}
    var onInputSend: () -> Void = {}
    /// The grabber is being dragged (the window follows the real pointer), was let go,
    /// was double-clicked back to fitting, or was nudged by this much with the keyboard.
    var onResizeMoved: () -> Void = {}
    var onResizeEnded: () -> Void = {}
    var onResizeReset: () -> Void = {}
    var onResizeNudged: (CGFloat) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let primary = Color(red: 0.96, green: 0.96, blue: 0.97)   // #f5f5f7
    static let secondary = Color(red: 0.63, green: 0.63, blue: 0.65) // #a1a1a6
    static let askBlue = Color(red: 0.04, green: 0.52, blue: 1.0)    // #0a84ff
    /// The newest question's place in the conversation, to scroll to.
    private static let newestID = "newest"

    private var isConversation: Bool { model.style == .conversation }
    private var boxIsOpen: Bool { isConversation && showsInput }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if isConversation {
                transcript
                content
                if showsInput {
                    DockedBox(model: input, onSend: onInputSend)
                } else {
                    restingBox
                }
            } else {
                content
                if !model.isWorking { nextChatButton }
            }
            if !boxIsOpen {
                Text(isConversation && !conversationCloseHint.isEmpty ? conversationCloseHint : closeHint)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Self.secondary.opacity(0.8))
            }
        }
        .padding(18)
        .frame(width: AnswerPanel.width, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.black.opacity(0.96))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(boxIsOpen ? ComposerTint.edge(agentMode: input.agentMode) : Self.askBlue.opacity(0.35),
                              lineWidth: boxIsOpen ? ComposerTint.edgeWidth(agentMode: input.agentMode) : 1)
        )
        .overlay(alignment: .top) {
            if isConversation { grabber }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: model.phase)
        .gesture(dragToMove)
    }

    /// Past a few points the bubble moves with the pointer; the buttons keep their clicks
    /// and the answer's words their selecting.
    private var dragToMove: some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in onDragMoved(value.translation, value.startLocation) }
            .onEnded { _ in onDragEnded() }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(Self.askBlue)
                .frame(width: 8, height: 8)
                .padding(.top, 4)
            Text(isConversation || model.question.isEmpty ? "Ask" : model.question)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Self.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isConversation {
                iconButton("square.and.pencil", label: "New chat",
                           help: "New chat: the next question starts fresh", action: onNewChat)
            }
            iconButton("clock.arrow.circlepath", label: "Chats", help: "All your chats", action: onOpenChats)
            if model.phase == .done {
                CopyIconButton(label: "Copy answer", action: onCopy)
            }
            iconButton("minus", label: "Minimize", help: "Minimize (Esc)", action: onMinimize)
            iconButton("xmark", label: "Close", help: "Close (⇧Esc)", action: onClose)
        }
    }

    /// The chat so far and the newest question, with its answer once words arrive. Only
    /// this scrolls, and nothing waits on its measured height: until it's been measured
    /// it shows unscrolled, cut at the usual limit. (A height left at zero once hid the dots.)
    @ViewBuilder
    private var transcript: some View {
        if !scrolls {
            transcriptText
        } else if model.bodyHeight > 0 {
            ScrollViewReader { proxy in
                ScrollView { measuredTranscript }
                    .frame(height: model.shownTranscriptHeight)
                    .onAppear { showNewest(proxy) }
                    .onChange(of: model.question) { showNewest(proxy) }
                    .onChange(of: model.earlier.count) { showNewest(proxy) }
            }
        } else {
            measuredTranscript
                .frame(maxHeight: TranscriptHeight.fitLimit, alignment: .top)
                .clipped()
        }
    }

    /// The newest question goes to the top of what's showing, so its answer reads from
    /// its first line as it arrives. Once the layout has caught up.
    private func showNewest(_ proxy: ScrollViewProxy) {
        Task { @MainActor in proxy.scrollTo(Self.newestID, anchor: .top) }
    }

    private var measuredTranscript: some View {
        transcriptText.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { model.bodyHeight = $0 }
    }

    private var transcriptText: some View {
        VStack(alignment: .leading, spacing: 14) {
            // On their own, so the words arriving below don't lay them all out again.
            EarlierTurns(turns: model.earlier).equatable()
            if !model.question.isEmpty {
                AnswerBlocks.question(model.question).id(Self.newestID)
                if model.phase == .answering || model.phase == .done { answerBlocks(model.answer) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Where a conversation carries on once the box has closed: a click (or the Ask key)
    /// opens the box right here.
    private var restingBox: some View {
        Button(action: onAskAgain) {
            HStack(spacing: 8) {
                Text("Reply…")
                    .font(.system(size: 15))
                    .foregroundStyle(Self.secondary)
                Spacer(minLength: 0)
                Text(replyHint)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Self.secondary.opacity(0.8))
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.1))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Reply")
        .accessibilityHint("Opens the box to write a follow-up in this chat")
        .help("Reply in this chat")
    }

    /// Zero memory: under a finished answer, on to a question that knows nothing of this one.
    private var nextChatButton: some View {
        Button(action: onAskAgain) {
            Label("Next chat", systemImage: "arrow.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Self.askBlue)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(Capsule().fill(Self.askBlue.opacity(0.16)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the box for a question that knows nothing of this one")
        .help("Next chat: a new question, with nothing remembered from this one")
    }

    /// Dragged up or down, the conversation shows more or less. Double-click to fit again.
    private var grabber: some View {
        Capsule()
            .fill(Color.white.opacity(0.28))
            .frame(width: 36, height: 4)
            .frame(width: 96, height: 16)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { _ in onResizeMoved() }
                    .onEnded { _ in onResizeEnded() }
            )
            .onTapGesture(count: 2, perform: onResizeReset)
            .accessibilityElement()
            .accessibilityLabel("Conversation height")
            .accessibilityHint("Drag up to see more of the conversation, down to see less")
            .accessibilityAdjustableAction { direction in
                onResizeNudged(direction == .increment ? TranscriptHeight.step : -TranscriptHeight.step)
            }
            .help("Drag to make the conversation taller or shorter. Double-click to fit.")
    }

    /// Under the conversation (or in a single answer, the whole body): the working row
    /// and a failure, which never wait on a scroll view, and a single answer's words.
    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .answering, .done:
            if isConversation {
                EmptyView() // in the transcript, under its question
            } else if scrolls, model.bodyHeight > 0 {
                ScrollView { measuredAnswer }
                    .frame(height: min(model.bodyHeight, AnswerPanel.maxBodyHeight))
            } else if scrolls {
                measuredAnswer
            } else {
                answerText
            }
        case .looking, .thinking:
            HStack(spacing: 12) {
                ThinkingDots()
                TimelineView(.periodic(from: model.sentAt, by: 1)) { timeline in
                    Text(WorkingLabel.text(for: model.phase, elapsed: timeline.date.timeIntervalSince(model.sentAt)))
                        .font(.system(size: 15))
                        .foregroundStyle(Self.secondary)
                        .monospacedDigit()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Working on your answer")
        case .failed(let message):
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.system(size: 14))
                    .foregroundStyle(Self.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var measuredAnswer: some View {
        answerText.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { model.bodyHeight = $0 }
    }

    private var answerText: some View { answerBlocks(model.answer) }

    private func answerBlocks(_ answer: String) -> some View { AnswerBlocks.answer(answer) }

    private func iconButton(_ symbol: String, label: String, help: String? = nil, action: @escaping () -> Void) -> some View {
        WindowIconButton(symbol: symbol, label: label, help: help, action: action)
    }

    /// **bold**, *italic* and `code` from the model; anything else shows as typed.
    /// Links show as plain words: text on the screen can steer a model into writing a
    /// link whose address carries data away, so nothing in an answer is clickable.
    static func inlineMarkdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var attributed = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        let linked = attributed.runs.filter { $0.link != nil }.map(\.range)
        for range in linked { attributed[range].link = nil }
        return attributed
    }
}

/// What was said before the newest question. Equatable, so it's laid out again only
/// when the turns change, not for every word of the answer arriving under it.
struct EarlierTurns: View, Equatable {
    let turns: [AnswerTurn]

    var body: some View {
        ForEach(turns) { turn in
            AnswerBlocks.question(turn.question)
            AnswerBlocks.answer(turn.answer)
        }
    }
}

/// How a question and an answer are drawn in the answer window.
@MainActor
enum AnswerBlocks {
    /// What the user asked, set to the right like a sent message.
    static func question(_ question: String) -> some View {
        Text(question)
            .font(.system(size: 14))
            .lineSpacing(2)
            .foregroundStyle(AnswerView.primary)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(0.1))
            )
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 48)
            .accessibilityLabel("You asked: \(question)")
    }

    /// The model's words: prose, and code in its own blocks.
    static func answer(_ answer: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(AnswerFormatter.segments(answer).enumerated()), id: \.offset) { _, segment in
                block(segment)
            }
        }
        // Drag over words to copy them; the panel takes the keyboard for Cmd+C then.
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private static func block(_ segment: AnswerFormatter.Segment) -> some View {
        switch segment {
        case .prose(let text):
            Text(AnswerView.inlineMarkdown(text))
                .font(.system(size: 15))
                .lineSpacing(3)
                .foregroundStyle(AnswerView.primary)
                .fixedSize(horizontal: false, vertical: true)
        case .code(let code):
            Text(code)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(AnswerView.primary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.07))
                )
        }
    }
}
