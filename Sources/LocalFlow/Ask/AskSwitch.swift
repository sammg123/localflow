import AppKit
import Carbon.HIToolbox
import Combine

/// The two switches in the Ask box, each on a number key. They stay as they're left,
/// from one box to the next and across restarts, and work alongside agent mode (⌘).
enum AskSwitch: CaseIterable, Equatable, Sendable {
    /// 4: Ask sees only the part of the screen that's dragged out, or nothing at all.
    case screenshot
    /// 5: every question stands alone. Nothing earlier goes with it and nothing is kept.
    case zeroMemory

    /// No hint in the box's footer is longer than this, so none is cut off.
    static let longestHint = 52

    var digit: String { self == .screenshot ? "4" : "5" }

    var symbol: String { self == .screenshot ? "viewfinder" : "eraser" }

    var label: String { self == .screenshot ? "Screenshot mode" : "Zero memory" }

    var help: String {
        switch self {
        case .screenshot:
            return "Screenshot mode (4): Ask sees only what you drag a box around, or nothing if you don't"
        case .zeroMemory:
            return "Zero memory (5): every question stands alone, with nothing remembered before or after"
        }
    }

    private static let counted: NSEvent.ModifierFlags = [.command, .option, .control]

    /// The switch a key press flips, if any. `typed` is what the key types with ⌘, ⌥ and
    /// ⌃ left out (`charactersIgnoringModifiers`), so it's the digit on any layout: plain
    /// on a US keyboard, with Shift on a French one, where Shift+4 here is $ and never
    /// counts. 4 and 5 on their own count only when they wouldn't be typed into a
    /// question: the box is in Ask mode and empty, or it's listening. ⌘4 and ⌘5 always
    /// count. Anything else (Option+4, Control+4) is left to the box.
    static func pressed(typed: String?, flags: NSEvent.ModifierFlags, isTyping: Bool,
                        textIsEmpty: Bool, agentMode: Bool = false) -> AskSwitch? {
        guard let which = allCases.first(where: { $0.digit == typed }) else { return nil }
        let held = flags.intersection(counted)
        if held == .command { return which }
        // A task for the agent may well start with a number, and the switches don't change it.
        guard held.isEmpty, !agentMode, !isTyping || textIsEmpty else { return nil }
        return which
    }
}

/// How both switches are set.
struct AskSwitches: Equatable, Sendable {
    var screenshot = false
    var zeroMemory = false
}

/// Where the switches are kept between boxes: Settings in the app, a variable in tests.
struct AskSwitchStore {
    var load: @MainActor () -> AskSwitches
    var save: @MainActor (AskSwitches) -> Void

    @MainActor static let settings = AskSwitchStore(
        load: { AskSwitches(screenshot: Settings.shared.askScreenshotMode, zeroMemory: Settings.shared.askZeroMemory) },
        save: { switches in
            Settings.shared.askScreenshotMode = switches.screenshot
            Settings.shared.askZeroMemory = switches.zeroMemory
        }
    )
}

/// Sets a box's switches as they were left, then saves and reports every change.
@MainActor
final class AskSwitchKeeper {
    private var watch: AnyCancellable?

    init(model: ComposerModel, store: AskSwitchStore, onChange: @escaping @MainActor (AskSwitches) -> Void = { _ in }) {
        let saved = store.load()
        model.screenshotMode = saved.screenshot
        model.zeroMemory = saved.zeroMemory
        onChange(saved)
        watch = model.$screenshotMode.combineLatest(model.$zeroMemory)
            .map { AskSwitches(screenshot: $0, zeroMemory: $1) }
            .removeDuplicates()
            .dropFirst()
            .sink { switches in
                MainActor.assumeIsolated {
                    store.save(switches)
                    onChange(switches)
                }
            }
    }
}
