import AppKit
import Foundation
import Testing
@testable import LocalFlow

/// The screenshot-mode canvas on the real screen, drawn on by mouse events queued for it in
/// this process (see `ScreenMouse`): the real pointer never moves. The canvas covers every
/// display for about two seconds. Run with LOCALFLOW_E2E=1, each test with its own --filter.
@MainActor
@Suite("Screenshot mode: on screen", .serialized, .enabled(if: ProcessInfo.processInfo.environment["LOCALFLOW_E2E"] == "1"))
struct RegionOnScreenTests {
    private let events = ScreenMouse()

    @Test("armed, a window covers each display under the Ask box without taking the keyboard; a drag draws the part, a click clears it, disarming takes it all away")
    func canvasDrawsAndClears() throws {
        let overlays = RegionOverlayWindows()
        let picker = RegionPicker(overlays: overlays, watchesScreens: false)
        let display = try #require(RegionDisplay.connected().first)
        events.perform { picker.arm() }
        events.pump(0.2)
        defer {
            events.perform { picker.disarm() }
            events.pump(0.1)
        }

        #expect(overlays.windows.count == NSScreen.screens.count)
        let window = try #require(overlays.windows.first)
        #expect(window.isVisible)
        #expect(window.frame == display.frame)
        #expect(window.level.rawValue == NSWindow.Level.screenSaver.rawValue - 1)
        #expect(!window.canBecomeKey)
        #expect(CaptureShield.shared.covers(window)) // left out of screen shares and recordings
        #expect(!window.isKeyWindow)
        #expect(!window.ignoresMouseEvents)
        #expect(!NSApp.isActive)

        let start = NSPoint(x: display.frame.minX + 200, y: display.frame.minY + 300)
        events.drag(window, from: start, by: CGVector(dx: 240, dy: -120))
        #expect(picker.selection == ScreenRegion(
            displayID: display.id,
            rect: CGRect(x: start.x, y: start.y - 120, width: 240, height: 120)))

        events.click(NSPoint(x: display.frame.midX, y: display.frame.midY), in: window)
        #expect(picker.selection == nil)

        events.perform { picker.disarm() }
        events.pump(0.1)
        #expect(!window.isVisible)
        #expect(!picker.isArmed)
    }

    @Test("a part of the screen is captured at the size asked for", .enabled(if: CGPreflightScreenCaptureAccess()))
    func capturesThePart() async throws {
        let display = try #require(RegionDisplay.connected().first)
        let screen = try #require(NSScreen.screens.first { ScreenCapturer.displayID(of: $0) == display.id })
        let rect = CGRect(x: display.frame.minX + 100, y: display.frame.maxY - 200, width: 300, height: 120)

        let png = try await ScreenCapturer.capturePNG(region: ScreenRegion(displayID: display.id, rect: rect))

        let image = try #require(NSBitmapImageRep(data: png))
        let expected = RegionCapture.outputSize(points: rect.size, scale: screen.backingScaleFactor)
        #expect(image.pixelsWide == expected.width)
        #expect(image.pixelsHigh == expected.height)
    }
}
