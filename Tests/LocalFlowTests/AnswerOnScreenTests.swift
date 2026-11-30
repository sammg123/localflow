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
        defer {
            panel.resizeReset()
            panel.hide()
        }
        let before = panel.frame
        // The grabber: the middle of the top edge, 8 pt down.
        events.drag(window, from: NSPoint(x: before.midX, y: before.maxY - 8), by: CGVector(dx: 0, dy: 160))

        #expect(panel.frame.height > before.height + 100)
        #expect(panel.frame.minY == screen.visibleFrame.minY + 28)
        #expect(abs(panel.frame.midX - before.midX) <= 1)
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
