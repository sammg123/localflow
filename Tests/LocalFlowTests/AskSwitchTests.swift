import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import LocalFlow

@MainActor
@Suite("Ask's switches: 4 for screenshot mode, 5 for zero memory")
struct AskSwitchTests {
    private let four = UInt16(kVK_ANSI_4)
    private let five = UInt16(kVK_ANSI_5)

    private func pressed(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags = [],
                         typing: Bool = true, empty: Bool = true) -> AskSwitch? {
        AskSwitch.pressed(keyCode: keyCode, flags: flags, isTyping: typing, textIsEmpty: empty)
    }

    // MARK: The keys

    @Test("4 and 5 on their own flip the switches while the box is empty")
    func digitsInAnEmptyBox() {
        #expect(pressed(four) == .screenshot)
        #expect(pressed(five) == .zeroMemory)
    }

    @Test("with words in the box, 4 and 5 are just typed")
    func digitsTypeIntoWords() {
        #expect(pressed(four, empty: false) == nil)
        #expect(pressed(five, empty: false) == nil)
    }

    @Test("while talking the box isn't typed in, so 4 and 5 flip the switches even with words")
    func digitsWhileTalking() {
        #expect(pressed(four, typing: false, empty: false) == .screenshot)
        #expect(pressed(five, typing: false, empty: false) == .zeroMemory)
    }

    @Test("⌘4 and ⌘5 flip the switches whatever is in the box")
    func commandDigits() {
        #expect(pressed(four, .command, empty: false) == .screenshot)
        #expect(pressed(five, .command, empty: false) == .zeroMemory)
        #expect(pressed(four, .command) == .screenshot)
    }

    @Test("Caps Lock doesn't get in the way")
    func capsLock() {
        #expect(pressed(four, .capsLock) == .screenshot)
        #expect(pressed(five, [.command, .capsLock], empty: false) == .zeroMemory)
    }

    @Test("$, ¢, the system screenshot shortcut and other keys are left alone",
          arguments: [NSEvent.ModifierFlags.shift, .option, .control, [.command, .shift], [.command, .option]])
    func otherChords(flags: NSEvent.ModifierFlags) {
        #expect(pressed(four, flags) == nil)
        #expect(pressed(five, flags) == nil)
    }

    @Test("only the 4 and 5 keys count")
    func otherKeys() {
        #expect(pressed(UInt16(kVK_ANSI_3)) == nil)
        #expect(pressed(UInt16(kVK_ANSI_6), .command) == nil)
        #expect(pressed(UInt16(kVK_ANSI_Keypad4)) == nil)
        #expect(pressed(UInt16(kVK_F4)) == nil)
    }

    // MARK: The box

    @Test("each switch flips on its own, and both can be on with agent mode")
    func switchesAreIndependent() {
        let model = ComposerModel()
        model.flip(.screenshot)
        #expect(model.screenshotMode && !model.zeroMemory)
        model.flip(.zeroMemory)
        model.toggleAgentMode()
        #expect(model.screenshotMode && model.zeroMemory && model.agentMode)
        model.flip(.screenshot)
        #expect(!model.screenshotMode && model.zeroMemory && model.agentMode)
    }

    @Test("a fresh box keeps both switches as they were left")
    func switchesSurviveAReset() {
        let model = ComposerModel()
        model.flip(.screenshot)
        model.flip(.zeroMemory)
        model.reset(mode: .typing)
        #expect(model.screenshotMode && model.zeroMemory)
    }

    @Test("the box says what each switch does while it's on")
    func hintsFollowTheSwitches() {
        let model = ComposerModel()
        model.mode = .typing
        let plain = model.hint
        #expect(plain.contains("Return to send"))

        model.flip(.screenshot)
        #expect(model.hint.contains("Drag"))
        #expect(model.title == "Ask about part of your screen")
        #expect(model.placeholder.contains("drag"))

        model.flip(.zeroMemory)
        #expect(model.hint.contains("Drag") && model.hint.contains("nothing remembered"))

        model.flip(.screenshot)
        #expect(model.hint.contains("starts fresh"))
        #expect(model.title == "Ask about your screen")

        model.flip(.zeroMemory)
        #expect(model.hint == plain)
    }

    @Test("in agent mode the box talks about the agent, whatever the switches say")
    func agentModeKeepsItsWords() {
        let model = ComposerModel()
        model.mode = .typing
        model.toggleAgentMode()
        let agentHint = model.hint
        model.flip(.screenshot)
        model.flip(.zeroMemory)
        #expect(model.hint == agentHint)
        #expect(model.title == "Tell the agent what to do")
    }

    @Test("every hint fits the footer", arguments: [(false, false), (true, false), (false, true), (true, true)])
    func hintsStayShort(screenshot: Bool, zeroMemory: Bool) {
        let model = ComposerModel()
        model.mode = .typing
        if screenshot { model.flip(.screenshot) }
        if zeroMemory { model.flip(.zeroMemory) }
        #expect(model.hint.count <= AskSwitch.longestHint)
    }

    @Test("each switch's icon exists on this macOS", arguments: AskSwitch.allCases)
    func iconsExist(which: AskSwitch) {
        #expect(NSImage(systemSymbolName: which.symbol, accessibilityDescription: nil) != nil)
        #expect(!which.label.isEmpty && !which.help.isEmpty)
        #expect(which.help.contains(which.digit))
    }

    // MARK: Remembered between opens

    @Test("the switches are saved as they change and read back by the next box")
    func switchesPersist() {
        var saved = AskSwitches()
        let store = AskSwitchStore(load: { saved }, save: { saved = $0 })
        let model = ComposerModel()
        let keeper = AskSwitchKeeper(model: model, store: store)
        #expect(!model.screenshotMode && !model.zeroMemory)

        model.flip(.screenshot)
        #expect(saved == AskSwitches(screenshot: true, zeroMemory: false))
        model.flip(.zeroMemory)
        #expect(saved == AskSwitches(screenshot: true, zeroMemory: true))

        let next = ComposerModel()
        let nextKeeper = AskSwitchKeeper(model: next, store: store)
        #expect(next.screenshotMode && next.zeroMemory)
        _ = (keeper, nextKeeper)
    }
}
