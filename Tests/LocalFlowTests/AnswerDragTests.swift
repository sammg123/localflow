import AppKit
import Testing
@testable import LocalFlow

/// The answer bubble following a drag, off screen: the pointer is a stand-in and the
/// bubble is never shown.
@MainActor
@Suite("Answer bubble: dragged")
struct AnswerDragTests {
    private let mouse = ScreenMouse()
    private let grab = CGPoint(x: 120, y: 26)

    @Test("it follows the pointer, and stops at the screen's edge")
    func follows() throws {
        let (panel, visible) = try inTheMiddle()
        let middle = panel.frame

        mouse.location.x += 120
        mouse.location.y -= 80
        panel.dragMoved(CGSize(width: 120, height: 80), grabbed: grab)
        #expect(panel.frame == middle.offsetBy(dx: 120, dy: -80))

        mouse.location.x = visible.minX - 300
        panel.dragMoved(CGSize(width: -900, height: 80), grabbed: grab)
        #expect(panel.frame.minX == visible.minX)
    }

    @Test("let go near the middle of the screen, it snaps to dead center and the next answer opens there")
    func snapsToCenter() throws {
        let (panel, visible) = try inTheMiddle()
        // Back down to 40 pt above the middle and 50 pt right of it.
        mouse.location.x += 50
        mouse.location.y -= 160
        panel.dragMoved(CGSize(width: 50, height: 160), grabbed: grab)
        panel.dragEnded()

        #expect(panel.spot == .center)
        #expect(ComposerSpot.center.frame(size: panel.frame.size, in: visible).midY == visible.midY)
    }

    @Test("let go near the bottom middle, it goes back home")
    func snapsHome() throws {
        let (panel, visible) = try inTheMiddle()
        let home = AgentPlacement.home(size: panel.frame.size, in: visible)
        let down = panel.frame.minY - home.minY - 20
        mouse.location.y -= down
        panel.dragMoved(CGSize(width: 0, height: down), grabbed: grab)
        panel.dragEnded()

        #expect(panel.spot == .home)
    }

    @Test("let go anywhere else, it stays there")
    func staysWhereDropped() throws {
        let (panel, _) = try inTheMiddle()
        mouse.location.x -= 400
        mouse.location.y += 200
        panel.dragMoved(CGSize(width: -400, height: -200), grabbed: grab)
        panel.dragEnded()

        guard case .share = panel.spot else {
            Issue.record("expected a free spot, got \(panel.spot)")
            return
        }
    }

    @Test("put away mid-drag, the next drag starts afresh rather than jumping")
    func putAwayMidDrag() throws {
        let (panel, _) = try inTheMiddle()
        mouse.location.x += 120
        panel.dragMoved(CGSize(width: 120, height: 0), grabbed: grab)

        // Shift+Esc closed it while the button was down: the release never came.
        panel.hide()
        let before = panel.frame

        panel.dragMoved(CGSize(width: 5, height: 0), grabbed: grab)
        #expect(panel.frame == before.offsetBy(dx: 5, dy: 0))
    }

    /// Never shown, the bubble sits at the screen's origin: the first move's pull brings
    /// its top left to just left of and above the middle of the main display.
    private func inTheMiddle() throws -> (AnswerPanel, NSRect) {
        _ = NSApplication.shared
        let visible = try #require(NSScreen.main).visibleFrame
        let mouse = self.mouse
        let panel = AnswerPanel(closeHint: "Esc", pointerLocation: { mouse.location })
        let size = panel.frame.size
        mouse.location = CGPoint(x: visible.midX, y: visible.midY)
        panel.dragMoved(CGSize(width: visible.midX - size.width / 2 - panel.frame.minX,
                               height: panel.frame.minY - (visible.midY - size.height / 2)),
                        grabbed: grab)
        // To the nearest point: with the Dock showing, the middle of the screen is a half.
        #expect(abs(panel.frame.minX - (visible.midX - size.width / 2)) <= 0.5)
        #expect(abs(panel.frame.minY - (visible.midY - size.height / 2)) <= 0.5)
        #expect(panel.frame.size == size)
        // Off the middle, so a drop right here isn't a snap.
        mouse.location.y += 200
        panel.dragMoved(CGSize(width: 0, height: -200), grabbed: grab)
        return (panel, visible)
    }
}
