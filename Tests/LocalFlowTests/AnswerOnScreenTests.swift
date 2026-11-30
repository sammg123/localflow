import AppKit
import Foundation
import Testing
@testable import LocalFlow

/// The answer bubble on the real screen, moved by mouse events queued for it in this
/// process (see `ScreenMouse`). Run with LOCALFLOW_E2E=1.
@MainActor
@Suite("Answer bubble: on screen", .serialized, .enabled(if: ProcessInfo.processInfo.environment["LOCALFLOW_E2E"] == "1"))
struct AnswerOnScreenTests {
    private let events = ScreenMouse()

    @Test("dragged by its background it goes anywhere; dead center keeps it centered as it grows and for the next answer")
    func dragsAndSnapsToCenter() throws {
        let (panel, window, screen) = try shown()
        defer { panel.hide() }
        let visible = screen.visibleFrame
        let home = panel.frame
        #expect(home.minY == visible.minY + 28)

        // Anywhere: it stays where it was let go.
        events.drag(window, from: headerPoint(in: panel.frame), by: CGVector(dx: -300, dy: 250))
        #expect(abs(panel.frame.minX - (home.minX - 300)) <= 1)
        #expect(abs(panel.frame.maxY - (home.maxY + 250)) <= 1)

        // Near the middle: dead center.
        let start = panel.frame
        events.drag(window, from: headerPoint(in: start),
                    by: CGVector(dx: visible.midX - start.midX + 40, dy: visible.midY - start.midY - 30))
        #expect(abs(panel.frame.midX - visible.midX) <= 1)
        #expect(abs(panel.frame.midY - visible.midY) <= 1)

        // More words: it grows both ways and stays centered.
        let before = panel.frame.height
        panel.model.answer += "\n\nIt also says a dominant strategy beats every other strategy whatever the other player picks, so each player picks it without guessing."
        events.pump(0.5)
        #expect(panel.frame.height > before)
        #expect(abs(panel.frame.midY - visible.midY) <= 1)

        // The next answer opens there too.
        panel.hide()
        panel.show(question: "And the second table?", on: screen)
        events.pump(0.5)
        #expect(abs(panel.frame.midX - visible.midX) <= 1)
        #expect(abs(panel.frame.midY - visible.midY) <= 1)

        // Near the bottom middle: home again.
        let centered = panel.frame
        events.drag(window, from: headerPoint(in: centered),
                    by: CGVector(dx: 30, dy: visible.minY + 28 - centered.minY + 20))
        #expect(panel.frame.minY == visible.minY + 28)
        #expect(abs(panel.frame.midX - visible.midX) <= 1)
    }

    @Test("a press on a button isn't a drag: ✕ closes it after it was moved")
    func buttonsStillPress() throws {
        let (panel, window, _) = try shown()
        defer { panel.hide() }
        var closes = 0
        panel.onClose = { closes += 1 }
        events.drag(window, from: headerPoint(in: panel.frame), by: CGVector(dx: -250, dy: 200))
        let moved = panel.frame

        // ✕ ends the header: 18 pt padding, a 22 pt button.
        events.click(NSPoint(x: moved.maxX - 18 - 11, y: moved.maxY - 18 - 11), in: window)

        #expect(closes == 1)
        #expect(panel.frame == moved)
    }

    @Test("the box opens inside a conversation, over everything, and closing it gives the window back as it was")
    func boxOpensInTheConversation() throws {
        let (panel, _, screen) = try shown()
        defer { panel.hide() }
        let resting = panel.frame
        let input = ComposerModel()
        input.mode = .typing
        var cancels = 0
        panel.onInputCancel = { cancels += 1 }

        events.perform { panel.showInput(input, on: screen, inPlace: true) }
        events.pump(0.4)
        #expect(panel.isTakingInput)
        #expect(panel.level == .screenSaver) // over the screenshot-mode canvas too
        #expect(panel.frame.height > resting.height)
        #expect(panel.frame.minY == resting.minY) // at home it grows upward

        events.perform { panel.hideInput(after: .cancelled) }
        events.pump(0.4)
        #expect(!panel.isTakingInput)
        #expect(panel.isVisible && !panel.isKey)
        #expect(panel.level == .floating)
        #expect(abs(panel.frame.height - resting.height) <= 1)
        #expect(cancels == 0) // Ask closed the box itself

        // ✕ with the box open closes the box with the window, and Ask hears a cancel.
        events.perform { panel.showInput(input, on: screen, inPlace: true) }
        events.pump(0.3)
        events.perform { panel.hide() }
        events.pump(0.2)
        #expect(cancels == 1)
        #expect(!panel.isVisible && !panel.isTakingInput)
    }

    @Test("the grabber makes the conversation taller from its top edge, with its bottom edge where the pill sits")
    func grabberGrowsUpward() throws {
        let (panel, window, screen) = try shown()
        // On the pump: laying the window out again scrolls its conversation, which wakes
        // the main loop by stopping it (see `ScreenMouse.perform`).
        defer {
            events.perform {
                panel.resizeReset()
                panel.hide()
            }
            events.pump(0.2)
        }
        let before = panel.frame
        // The grabber: the middle of the top edge, 8 pt down.
        events.drag(window, from: NSPoint(x: before.midX, y: before.maxY - 8), by: CGVector(dx: 0, dy: 160))

        #expect(panel.frame.height > before.height + 100)
        #expect(panel.frame.minY == screen.visibleFrame.minY + 28)
        #expect(abs(panel.frame.midX - before.midX) <= 1)
    }

    @Test("a long answer is followed to its end as it's written; scrolled up, it's left where the reader put it")
    func followsTheAnswer() throws {
        let (panel, window, _) = try shown()
        defer {
            events.perform { panel.hide() }
            events.pump(0.2)
        }
        let line = "Each player picks the strategy that pays most whatever the other one does. "
        func write(_ lines: Int) {
            events.perform {
                panel.model.phase = .answering
                panel.model.answer += String(repeating: line, count: lines) + "\n\n"
            }
            events.pump(0.5)
        }
        func scroll() throws -> NSScrollView { try #require(scrollView(in: window.contentView)) }
        /// How much of the conversation is still below what shows.
        func toEnd() throws -> CGFloat {
            let view = try scroll()
            let whole = view.documentView?.frame.height ?? 0
            let showing = view.documentVisibleRect
            return view.documentView?.isFlipped == true ? whole - showing.maxY : showing.minY
        }

        // Far more than the window shows.
        for _ in 0..<6 {
            write(12)
        }
        #expect(try scroll().documentView.map { $0.frame.height > 600 } == true)
        #expect(try toEnd() <= OutputFollow.endSlack)

        // The reader scrolls back to the top (as the system reports a swipe); more words
        // don't pull them down again.
        // On the pump, like everything that moves the window's contents (see `ScreenMouse.perform`).
        let view = try scroll()
        events.perform {
            let center = NotificationCenter.default
            center.post(name: NSScrollView.willStartLiveScrollNotification, object: view)
            view.contentView.scroll(to: .zero)
            view.reflectScrolledClipView(view.contentView)
            center.post(name: NSScrollView.didLiveScrollNotification, object: view)
            center.post(name: NSScrollView.didEndLiveScrollNotification, object: view)
        }
        events.pump(0.3)
        let leftAt = try toEnd()
        #expect(leftAt > 200)
        write(12)
        #expect(try toEnd() > leftAt)

        // The next question in the chat is followed from the start again, though the
        // reader was left scrolled up in the last one.
        let said = AnswerTurn(id: UUID(), question: panel.model.question, answer: panel.model.answer)
        events.perform {
            panel.model.phase = .done
            panel.show(question: "And the second table?", earlier: [said], style: .conversation, on: NSScreen.main)
        }
        events.pump(0.5)
        #expect(try toEnd() <= OutputFollow.endSlack) // the new question is in view
        write(12)
        #expect(try toEnd() <= OutputFollow.endSlack)
    }

    private func scrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scroll = view as? NSScrollView, scroll.documentView != nil, scroll.hasVerticalScroller || scroll.frame.height > 100 {
            return scroll
        }
        for child in view.subviews {
            if let found = scrollView(in: child) { return found }
        }
        return nil
    }

    @Test("a click anywhere on the minimized answer opens it: its edges, its ends, between the words and the ✕; only the ✕ closes it")
    func chipOpensFromAnywhere() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let model = AnswerModel()
        model.begin(question: "What does the payoff table say?", earlier: [], style: .conversation)
        model.phase = .done
        var expands = 0
        var closes = 0
        let chip = AnswerChipPanel(model: model, onExpand: { expands += 1 }, onClose: { closes += 1 })
        chip.show(on: NSScreen.main)
        defer { chip.hide() }
        events.pump(0.4)
        let frame = chip.frame
        let window = try #require(NSApp.windows.first { $0.frame == frame && $0.isVisible })

        let spots: [(String, NSPoint)] = [
            ("the middle of the words", NSPoint(x: frame.minX + 120, y: frame.midY)),
            ("just under the top edge", NSPoint(x: frame.minX + 120, y: frame.maxY - 3)),
            ("just over the bottom edge", NSPoint(x: frame.minX + 120, y: frame.minY + 3)),
            ("the left end, before the dot", NSPoint(x: frame.minX + 6, y: frame.midY)),
            ("between the arrow and the ✕", NSPoint(x: frame.maxX - 10 - 20 - 4, y: frame.midY)),
            ("above the ✕", NSPoint(x: frame.maxX - 20, y: frame.maxY - 4)),
            ("the right end, past the ✕", NSPoint(x: frame.maxX - 4, y: frame.midY)),
        ]
        for (index, spot) in spots.enumerated() {
            events.click(spot.1, in: window)
            #expect(expands == index + 1, "a click on \(spot.0) didn't open it")
        }
        #expect(closes == 0)

        events.click(NSPoint(x: frame.maxX - 10 - 10, y: frame.midY), in: window)
        #expect(closes == 1)
        #expect(expands == spots.count)
    }

    @Test("closed with ✕ and the Ask key pressed, the real window comes back with the chat in it, ready for the box")
    func closedChatComesBackOnScreen() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let events = self.events
        let panel = AnswerPanel(closeHint: "Esc", pointerLocation: { events.location })
        let store = AskChatStore(fileURL: nil)
        store.record(question: "What does the payoff table say?", answer: "There is one: **(D,R)**.")
        store.record(question: "And the second table?", answer: "None: no cell is a best response for both.")
        let controller = AskController(client: FakeModelClient(), surface: panel, indicator: FakeIndicator(),
                                       capture: { _ in Data([1, 2, 3]) }, chats: store, closeHint: "Esc")
        defer {
            events.perform { controller.dismiss() }
            events.pump(0.2)
        }
        #expect(!panel.isVisible)

        events.perform { controller.prepare(on: NSScreen.main) } // the Ask key, with the chat closed
        events.pump(0.6)

        #expect(panel.isVisible && !panel.isMinimized)
        #expect(panel.hasConversation) // so the box opens inside it
        #expect(panel.model.earlier.map(\.question) == ["What does the payoff table say?"])
        #expect(panel.model.question == "And the second table?")
        #expect(panel.model.answer == "None: no cell is a best response for both.")
        #expect(panel.model.phase == .done)
        #expect(panel.frame.height > 120)
    }

    @Test("in Ask Chats, the bar under a chat carries it on: a click anywhere on it says to continue that chat")
    func chatsContinueBar() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let chat = AskChat(id: UUID(), turns: [
            AskChatTurn(question: "What does the payoff table say?", answer: "There is one: **(D,R)**.", askedAt: Date()),
        ])
        var continues = 0
        let size = NSSize(width: 640, height: 360)
        let screen = try #require(NSScreen.main).visibleFrame
        let panel = NSPanel(contentRect: NSRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2,
                                                width: size.width, height: size.height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.contentView = FirstClickHostingView(rootView: AskChatDetail(chat: chat, onContinue: { continues += 1 })
            .frame(width: size.width, height: size.height))
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        events.pump(0.5)
        let frame = panel.frame

        // The bar: 12 pt from the bottom, 40 pt tall, 28 pt in from the left.
        events.click(NSPoint(x: frame.minX + 28 + 60, y: frame.minY + 12 + 20), in: panel)
        #expect(continues == 1)
        events.click(NSPoint(x: frame.minX + 28 + 400, y: frame.minY + 12 + 6), in: panel)
        #expect(continues == 2)

        // Up in the chat itself, a click reads and selects; it doesn't continue.
        events.click(NSPoint(x: frame.minX + 200, y: frame.maxY - 60), in: panel)
        #expect(continues == 2)
    }

    // MARK: - Helpers

    private func shown() throws -> (AnswerPanel, NSWindow, NSScreen) {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let screen = try #require(NSScreen.main)
        let events = self.events
        let panel = AnswerPanel(closeHint: "Esc to minimize   ·   ⇧Esc to close   ·   Right ⌥ to ask again",
                                pointerLocation: { events.location })
        panel.show(question: "What does the payoff table say?", on: screen)
        panel.model.answer = "There is one: **(D,R)**. Each player's best response lands in a different cell, but they overlap at D,R."
        panel.model.phase = .done
        events.pump(0.6)
        let frame = panel.frame
        let window = try #require(NSApp.windows.first { $0.frame == frame && $0.isVisible })
        #expect(CaptureShield.shared.covers(window)) // left out of screen shares and recordings
        return (panel, window, screen)
    }

    /// On the question, in the header: 18 pt padding, the 22 pt row.
    private func headerPoint(in frame: NSRect) -> NSPoint {
        NSPoint(x: frame.minX + 120, y: frame.maxY - 18 - 11)
    }
}
