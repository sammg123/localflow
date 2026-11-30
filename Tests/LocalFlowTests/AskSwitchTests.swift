import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import LocalFlow

@MainActor
@Suite("Ask's switches: 4 for screenshot mode, 5 for zero memory")
struct AskSwitchTests {
    private func pressed(_ typed: String, _ flags: NSEvent.ModifierFlags = [],
                         typing: Bool = true, empty: Bool = true, agent: Bool = false) -> AskSwitch? {
        AskSwitch.pressed(typed: typed, flags: flags, isTyping: typing, textIsEmpty: empty, agentMode: agent)
    }

    // MARK: The keys

    @Test("4 and 5 on their own flip the switches while the box is empty")
    func digitsInAnEmptyBox() {
        #expect(pressed("4") == .screenshot)
        #expect(pressed("5") == .zeroMemory)
    }

    @Test("with words in the box, 4 and 5 are just typed")
    func digitsTypeIntoWords() {
        #expect(pressed("4", empty: false) == nil)
        #expect(pressed("5", empty: false) == nil)
    }

    @Test("while talking the box isn't typed in, so 4 and 5 flip the switches even with words")
    func digitsWhileTalking() {
        #expect(pressed("4", typing: false, empty: false) == .screenshot)
        #expect(pressed("5", typing: false, empty: false) == .zeroMemory)
    }

    @Test("⌘4 and ⌘5 flip the switches whatever is in the box")
    func commandDigits() {
        #expect(pressed("4", .command, empty: false) == .screenshot)
        #expect(pressed("5", .command, empty: false) == .zeroMemory)
        #expect(pressed("4", .command) == .screenshot)
    }

    @Test("in agent mode a task can start with a number: only ⌘4 and ⌘5 flip the switches")
    func agentModeTypesDigits() {
        #expect(pressed("4", agent: true) == nil)
        #expect(pressed("5", agent: true) == nil)
        #expect(pressed("4", .command, agent: true) == .screenshot)
        #expect(pressed("5", typing: false, agent: true) == nil)
    }

    @Test("Caps Lock doesn't get in the way")
    func capsLock() {
        #expect(pressed("4", .capsLock) == .screenshot)
        #expect(pressed("5", [.command, .capsLock], empty: false) == .zeroMemory)
    }

    @Test("it's the digit that counts, wherever the layout puts it: with Shift on a French keyboard, on the keypad")
    func digitOnAnyLayout() {
        #expect(pressed("4", .shift) == .screenshot)       // AZERTY: Shift + the ' key types 4
        #expect(pressed("'") == nil)                        // AZERTY: that key alone types '
        #expect(pressed("$", .shift) == nil)                // US: Shift+4
        #expect(pressed("4", .numericPad) == .screenshot)
        #expect(pressed("$", [.command, .shift]) == nil)    // US: the system screenshot shortcut
    }

    @Test("¢ and Control+4 are left alone", arguments: [NSEvent.ModifierFlags.option, .control, [.command, .option]])
    func otherChords(flags: NSEvent.ModifierFlags) {
        #expect(pressed("4", flags) == nil)
        #expect(pressed("5", flags) == nil)
    }

    @Test("only 4 and 5 count")
    func otherKeys() {
        #expect(pressed("3") == nil)
        #expect(pressed("6", .command) == nil)
        #expect(pressed("45") == nil)
        #expect(AskSwitch.pressed(typed: nil, flags: [], isTyping: true, textIsEmpty: true) == nil)
    }

    // MARK: In the box's key handling

    private func key(_ characters: String, code: Int, flags: NSEvent.ModifierFlags = [], isRepeat: Bool = false) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                      windowNumber: 0, context: nil, characters: characters,
                                      charactersIgnoringModifiers: characters, isARepeat: isRepeat,
                                      keyCode: UInt16(code)))
    }

    private func boxKeys(_ model: ComposerModel, takesModeKeys: Bool = true) -> (ComposerKeys, NSWindow) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        let keys = ComposerKeys(model: model) { window }
        keys.takesModeKeys = takesModeKeys
        return (keys, window)
    }

    @Test("4 in the empty box flips the switch and isn't typed; held down, it flips once")
    func keyFlipsOnce() throws {
        let model = ComposerModel()
        model.mode = .typing
        let (keys, window) = boxKeys(model)

        #expect(keys.handle(try key("4", code: kVK_ANSI_4), in: window))
        #expect(model.screenshotMode)
        for _ in 0..<5 {
            #expect(keys.handle(try key("4", code: kVK_ANSI_4, isRepeat: true), in: window))
        }
        #expect(model.screenshotMode) // the repeats were used up without flipping it back
    }

    @Test("with words in the box 4 goes to the box, and ⌘4 still flips the switch")
    func keyTypesIntoWords() throws {
        let model = ComposerModel()
        model.mode = .typing
        model.text = "what is 2 + "
        let (keys, window) = boxKeys(model)

        #expect(!keys.handle(try key("4", code: kVK_ANSI_4), in: window))
        #expect(!model.screenshotMode)
        #expect(keys.handle(try key("4", code: kVK_ANSI_4, flags: .command), in: window))
        #expect(model.screenshotMode)
    }

    @Test("the hands-free window has no switches: 4 and 5 are always typed there")
    func handsFreeWindowTypesDigits() throws {
        let model = ComposerModel()
        model.mode = .typing
        let (keys, window) = boxKeys(model, takesModeKeys: false)

        #expect(!keys.handle(try key("5", code: kVK_ANSI_5), in: window))
        #expect(!keys.handle(try key("5", code: kVK_ANSI_5, flags: .command), in: window))
        #expect(!model.zeroMemory)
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
        #expect(model.hint.contains("starts fresh") && model.hint.contains("5 to turn off"))
        #expect(model.title == "Ask about your screen")
        model.text = "typed"
        #expect(model.hint.contains("⌘5 to turn off")) // 5 alone would be typed now
        model.text = ""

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
