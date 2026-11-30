import SwiftUI

/// The box's color: Ask's blue, or the agent's green in agent mode.
enum ComposerTint {
    static func color(agentMode: Bool) -> Color {
        agentMode ? AgentStyle.green : AnswerView.askBlue
    }

    /// The box's outline: a soft blue for Ask, a solid green for the agent, so the mode
    /// shows at a glance.
    static func edge(agentMode: Bool) -> Color {
        color(agentMode: agentMode).opacity(agentMode ? 0.95 : 0.35)
    }

    static func edgeWidth(agentMode: Bool) -> CGFloat {
        agentMode ? 2 : 1
    }
}

/// Where the words go, in both windows that have a box: an editable box while typing;
/// while talking, the words as they're heard, newest line pinned to the bottom and older
/// lines fading out the top.
struct ComposerTextArea: View {
    @ObservedObject var model: ComposerModel
    @FocusState private var boxFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Room above the first line where overflowing words fade out while talking.
    private static let fadeHeight: CGFloat = 16

    var body: some View {
        Group {
            if model.mode == .typing {
                typingBox
            } else {
                spokenText
            }
        }
        .onAppear { boxFocused = model.mode == .typing }
        .onChange(of: model.mode) { _, mode in boxFocused = mode == .typing }
    }

    private var typingBox: some View {
        ZStack(alignment: .topLeading) {
            if model.text.isEmpty {
                Text(model.placeholder)
                    .font(.system(size: 17))
                    .foregroundStyle(AnswerView.secondary)
                    .allowsHitTesting(false)
            }
            TextEditor(text: limitedText)
                .font(.system(size: 17))
                .foregroundStyle(AnswerView.primary)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.never)
                .focused($boxFocused)
                .padding(.horizontal, -5) // the text view's own line padding
                .accessibilityLabel(model.agentMode ? "Task for the agent" : "Question")
        }
    }

    private var spokenText: some View {
        Color.clear
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.text.isEmpty ? "Start talking…" : model.text)
                        .font(.system(size: 17))
                        .lineSpacing(3)
                        .foregroundStyle(model.text.isEmpty ? AnswerView.secondary : AnswerView.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.top, Self.fadeHeight)
            }
            .clipped()
            .mask(
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.fadeHeight)
                    Color.black
                }
            )
            .padding(.top, -Self.fadeHeight)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: model.text)
    }

    /// Typing past the limit stops at the limit; a bigger paste is cut there.
    private var limitedText: Binding<String> {
        Binding(
            get: { model.text },
            set: { model.text = String($0.prefix(AskLimits.maxQuestionLength)) }
        )
    }
}

/// What the keys do, the Agent switch (⌘) and the send button (Return), in the box's color.
struct ComposerFooter: View {
    @ObservedObject var model: ComposerModel
    var onSend: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let notice = model.notice, model.mode == .typing {
                Text(notice).foregroundStyle(Color.orange)
            } else {
                Text(model.hint).foregroundStyle(AnswerView.secondary.opacity(0.8))
            }
            Spacer(minLength: 0)
            agentSwitch
            sendButton
        }
        .font(.system(size: 11, weight: .medium))
        .lineLimit(1)
    }

    private var agentSwitch: some View {
        Button { model.toggleAgentMode() } label: {
            Text("Agent")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(model.agentMode ? Color.white : AnswerView.secondary)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(Capsule().fill(model.agentMode ? AgentStyle.green : Color.white.opacity(0.1)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Agent mode")
        .accessibilityValue(model.agentMode ? "on" : "off")
        .accessibilityHint("When on, sending hands this to the agent, which can use your Mac")
        .help("Agent mode (⌘): sending hands it to the agent, which can use your Mac")
    }

    private var sendButton: some View {
        Button(action: onSend) {
            Image(systemName: "arrow.up")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(Circle().fill(model.canSend ? ComposerTint.color(agentMode: model.agentMode)
                                                        : Color.white.opacity(0.15)))
        }
        .buttonStyle(.plain)
        .disabled(!model.canSend)
        .accessibilityLabel(model.agentMode ? "Send to the agent" : "Send question")
        .help("Send (Return)")
    }
}

/// Shown in agent mode while Instant Edits is on; a click (or ⌘I) turns it off.
struct InstantBadge: View {
    @ObservedObject var model: ComposerModel

    var body: some View {
        if model.sendsInstant {
            Button { model.toggleInstant() } label: {
                Label("Instant", systemImage: "bolt.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AgentStyle.yellow)
                    .padding(.horizontal, 8)
                    .frame(height: 20)
                    .background(Capsule().fill(AgentStyle.yellow.opacity(0.14)))
                    .overlay(Capsule().strokeBorder(AgentStyle.yellow.opacity(0.4)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Instant Edits on")
            .accessibilityHint("Turns Instant Edits off")
            .help("Instant Edits: small UI changes, made straight away (⌘I to turn off)")
        }
    }
}

/// The two switches, each a small chip with its number key: lit while on. They change
/// Ask's answers only, so in agent mode they sit dimmed.
struct SwitchChips: View {
    @ObservedObject var model: ComposerModel

    var body: some View {
        HStack(spacing: 6) {
            chip(.screenshot, isOn: model.screenshotMode)
            chip(.zeroMemory, isOn: model.zeroMemory)
        }
        .opacity(model.agentMode ? 0.45 : 1)
    }

    private func chip(_ which: AskSwitch, isOn: Bool) -> some View {
        Button { model.flip(which) } label: {
            HStack(spacing: 4) {
                Image(systemName: which.symbol)
                    .font(.system(size: 10, weight: .semibold))
                Text(which.digit)
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
            }
            .foregroundStyle(isOn ? AnswerView.askBlue : AnswerView.secondary)
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(Capsule().fill(isOn ? AnswerView.askBlue.opacity(0.16) : Color.white.opacity(0.08)))
            .overlay(Capsule().strokeBorder(isOn ? AnswerView.askBlue.opacity(0.5) : Color.clear))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(which.label)
        .accessibilityValue(isOn ? "on" : "off")
        .accessibilityHint(model.agentMode ? "Changes Ask's answers, not the agent" : which.help)
        .help(model.agentMode ? which.help + ". Ask only: the agent isn't changed" : which.help)
    }
}

/// Ask's box as it sits inside another window (the agent's, or a conversation's answer
/// window): what it's for and its switches, the words, and the footer.
struct DockedBox: View {
    static let textHeight: CGFloat = 64

    @ObservedObject var model: ComposerModel
    var onSend: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(ComposerTint.color(agentMode: model.agentMode)).frame(width: 6, height: 6)
                if !model.isPickingModel {
                    Text(model.title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AnswerView.secondary)
                        .lineLimit(1)
                }
                InstantBadge(model: model)
                SwitchChips(model: model)
                ModelPicker(model: model)
                Spacer()
                switch model.mode {
                case .voice: WaveformView(level: model.level)
                case .finishing: ProgressView().controlSize(.small)
                case .typing: EmptyView()
                }
            }
            .frame(height: 20)
            ComposerTextArea(model: model)
                .frame(maxWidth: .infinity, minHeight: Self.textHeight, maxHeight: Self.textHeight,
                       alignment: .topLeading)
            ComposerFooter(model: model, onSend: onSend)
        }
    }
}
