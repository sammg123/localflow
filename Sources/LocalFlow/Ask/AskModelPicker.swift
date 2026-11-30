import Combine
import SwiftUI

/// The Claude models Ask can be switched between from its box.
enum AskClaudeModel: String, CaseIterable, Identifiable, Sendable {
    case opus = "claude-opus-5-5"
    case sonnet = "claude-sonnet-5-5"
    case haiku = "claude-haiku-5-5"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .opus: return "Opus"
        case .sonnet: return "Sonnet"
        case .haiku: return "Haiku"
        }
    }

    var help: String {
        switch self {
        case .opus: return "Opus 5.5: the most capable, and the slowest"
        case .sonnet: return "Sonnet 5.5: capable and quick"
        case .haiku: return "Haiku 5.5: the quickest"
        }
    }
}

/// What the box shows for the model: nothing unless Claude answers Ask, then which of the
/// three is picked (none of them when Settings names some other model).
struct AskModelPick: Equatable, Sendable {
    var shows = false
    var model: AskClaudeModel?
}

/// Where the picked model is kept: Settings in the app, a variable in tests.
struct AskModelStore {
    var load: @MainActor () -> AskModelPick
    var save: @MainActor (AskClaudeModel) -> Void

    @MainActor static let settings = AskModelStore(
        load: {
            AskModelPick(shows: Settings.shared.askEngine == .claude,
                         model: AskClaudeModel(rawValue: Settings.shared.effectiveAskModel))
        },
        save: { Settings.shared.askClaudeModel = $0.rawValue }
    )
}

/// Shows the box the model that's picked, and saves a new pick. `refresh` rereads it
/// each time the box opens, since Settings can change in between.
@MainActor
final class AskModelKeeper {
    private let model: ComposerModel
    private let store: AskModelStore
    private var watch: AnyCancellable?

    init(model: ComposerModel, store: AskModelStore) {
        self.model = model
        self.store = store
        refresh()
        watch = model.$claudeModel.dropFirst().compactMap { $0 }.removeDuplicates().sink { picked in
            MainActor.assumeIsolated {
                guard store.load().model != picked else { return }
                store.save(picked)
            }
        }
    }

    func refresh() {
        let pick = store.load()
        model.picksModel = pick.shows
        model.claudeModel = pick.model
        model.isPickingModel = false
    }
}

/// The model, in the box's header: a chip naming the one in use, which opens in place
/// into the three to pick from. (A menu would open under these windows, which float
/// above everything.)
struct ModelPicker: View {
    @ObservedObject var model: ComposerModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if model.picksModel, !model.agentMode {
            HStack(spacing: 2) {
                if model.isPickingModel {
                    ForEach(AskClaudeModel.allCases) { choice in option(choice) }
                } else {
                    current
                }
            }
            .padding(.horizontal, model.isPickingModel ? 2 : 0)
            .frame(height: 20)
            .background(Capsule().fill(Color.white.opacity(0.08)))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: model.isPickingModel)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Model")
        }
    }

    private var current: some View {
        Button { model.isPickingModel = true } label: {
            HStack(spacing: 3) {
                Text(model.claudeModel?.label ?? "Model")
                    .font(.system(size: 11, weight: .semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .bold))
            }
            .foregroundStyle(AnswerView.secondary)
            .padding(.horizontal, 8)
            .frame(height: 20)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Model: \(model.claudeModel?.label ?? "set in Settings")")
        .accessibilityHint("Shows Opus, Sonnet and Haiku to pick from")
        .help(model.claudeModel.map { $0.help + ". Click to switch." } ?? "Pick the model that answers")
    }

    private func option(_ choice: AskClaudeModel) -> some View {
        let isPicked = model.claudeModel == choice
        return Button { model.pick(choice) } label: {
            Text(choice.label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isPicked ? AnswerView.askBlue : AnswerView.secondary)
                .padding(.horizontal, 7)
                .frame(height: 16)
                .background(Capsule().fill(isPicked ? AnswerView.askBlue.opacity(0.18) : Color.clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(choice.label)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .help(choice.help)
    }
}
