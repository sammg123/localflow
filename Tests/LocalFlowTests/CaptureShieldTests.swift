import AppKit
import Foundation
import ScreenCaptureKit
import Testing
@testable import LocalFlow

@MainActor
@Suite("Kept out of screen shares and recordings")
struct CaptureShieldTests {
    private func window() -> NSWindow {
        _ = NSApplication.shared
        return NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
    }

    @Test("a covered window is left out of captures while the shield is on")
    func coverHides() {
        let shield = CaptureShield(isOn: true)
        let covered = window()
        #expect(covered.sharingType != .none) // AppKit's own default shows it

        shield.cover(covered)

        #expect(covered.sharingType == .none)
    }

    @Test("with the shield off a covered window is captured like any other")
    func offShows() {
        let shield = CaptureShield(isOn: false)
        let covered = window()

        shield.cover(covered)

        #expect(covered.sharingType == .readOnly)
    }

    @Test("turning the shield off and on reaches every window already covered")
    func flipReachesCoveredWindows() {
        let shield = CaptureShield(isOn: true)
        let first = window()
        let second = window()
        shield.cover(first)
        shield.cover(second)

        shield.isOn = false
        #expect(first.sharingType == .readOnly && second.sharingType == .readOnly)

        shield.isOn = true
        #expect(first.sharingType == .none && second.sharingType == .none)
    }

    @Test("a window nobody covered is left alone")
    func othersUntouched() {
        let shield = CaptureShield(isOn: true)
        let other = window()
        let before = other.sharingType

        shield.isOn = false
        shield.isOn = true

        #expect(other.sharingType == before)
    }

    @Test("the shield doesn't keep a closed window alive")
    func windowsAreHeldWeakly() {
        let shield = CaptureShield(isOn: true)
        weak var gone: NSWindow?
        autoreleasepool {
            let short = window()
            short.isReleasedWhenClosed = false
            shield.cover(short)
            gone = short
        }
        #expect(gone == nil)
        shield.isOn = false // nothing left to reach, and no crash
    }

    @Test("the outline, the pill and the answer window with its corner chip join the shield as they're made")
    func floatingWindowsJoin() {
        _ = NSApplication.shared
        let shield = CaptureShield.shared
        func made<T>(_ make: () -> T) -> (T, Int) {
            let before = shield.coveredCount
            let thing = make()
            return (thing, shield.coveredCount - before)
        }

        let glow = made { ScreenGlow() }
        let pill = made { HUDPanel() }
        let answer = made { AnswerPanel(closeHint: "") }

        #expect(glow.1 == 1)
        #expect(pill.1 == 1)
        #expect(answer.1 == 2)
    }

    @Test("it's on unless turned off, and the choice is remembered")
    func settingDefaultsOnAndPersists() throws {
        let name = "CaptureShieldTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        #expect(CaptureShield.saved(in: defaults))

        defaults.set(false, forKey: CaptureShield.defaultsKey)
        #expect(!CaptureShield.saved(in: defaults))
    }
}

/// A real capture of the real screen: a small magenta square near the bottom-left corner
/// for about a second. Nothing is clicked or typed. Run with LOCALFLOW_E2E=1 and its own --filter.
@MainActor
@Suite("Kept out of screen shares and recordings: on screen", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["LOCALFLOW_E2E"] == "1" && CGPreflightScreenCaptureAccess()))
struct CaptureShieldOnScreenTests {
    private let events = ScreenMouse()

    @Test("a covered window is missing from a capture of everything on the display, and back in it once the shield is off")
    func coveredWindowIsNotCaptured() async throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.main)
        let displayID = try #require(ScreenCapturer.displayID(of: screen))
        let rect = CGRect(x: screen.frame.minX + 120, y: screen.frame.minY + 160, width: 160, height: 120)
        let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.isOpaque = true
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
        let shield = CaptureShield(isOn: true)
        shield.cover(panel)
        panel.orderFrontRegardless()
        events.pump(0.4)
        defer { panel.orderOut(nil) }

        let hidden = try await centerColor(of: rect, on: screen, displayID: displayID)
        #expect(!isMagenta(hidden), "the covered window showed up in the capture: \(hidden)")

        shield.isOn = false
        events.pump(0.4)
        let shown = try await centerColor(of: rect, on: screen, displayID: displayID)
        #expect(isMagenta(shown), "the capture can't see this window at all, so the check above proves nothing: \(shown)")
    }

    private func isMagenta(_ color: NSColor) -> Bool {
        color.redComponent > 0.8 && color.greenComponent < 0.5 && color.blueComponent > 0.8
    }

    /// Captures `rect` with every window on the display in it, LocalFlow's own included,
    /// the way a screen share or recorder would.
    private func centerColor(of rect: CGRect, on screen: NSScreen, displayID: CGDirectDisplayID) async throws -> NSColor {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let display = try #require(content.displays.first { $0.displayID == displayID })
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = RegionCapture.sourceRect(for: rect, screenFrame: screen.frame)
        configuration.width = Int(rect.width)
        configuration.height = Int(rect.height)
        configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, excludingWindows: []), configuration: configuration)
        let bitmap = NSBitmapImageRep(cgImage: image)
        let color = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2))
        return try #require(color.usingColorSpace(.sRGB))
    }
}
