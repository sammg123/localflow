import AppKit
import ScreenCaptureKit

enum AskImageSizing {
    /// Longest side sent to the model. A 1512-point laptop screen goes at full size
    /// (about 1,500 image tokens, enough to read menu-bar text); bigger displays scale down.
    static let maxSide = 1920

    static func fit(width: Int, height: Int, maxSide: Int = maxSide) -> (width: Int, height: Int) {
        let longest = max(width, height)
        guard longest > maxSide, longest > 0 else { return (width, height) }
        let scale = Double(maxSide) / Double(longest)
        return (Int((Double(width) * scale).rounded()), Int((Double(height) * scale).rounded()))
    }
}

/// Takes the screenshot Ask answers from: the display under the mouse, in points,
/// with LocalFlow's own windows (the glow, the pill, the bubble) left out.
@MainActor
enum ScreenCapturer {
    /// The display the user is working on: the one with the mouse pointer.
    static func screenUnderMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }

    /// The number macOS knows a display by.
    static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    static func capturePNG(of screen: NSScreen) async throws -> Data {
        guard let displayID = displayID(of: screen) else {
            throw AskError.screenCaptureFailed("no display under the mouse")
        }
        return try await capturePNG(displayID: displayID)
    }

    /// Only the dragged part of its display, without LocalFlow's own windows (so never the
    /// canvas or the part's outline), at the display's own sharpness.
    static func capturePNG(region: ScreenRegion) async throws -> Data {
        guard let screen = NSScreen.screens.first(where: { displayID(of: $0) == region.displayID }) else {
            throw AskError.screenCaptureFailed("the display that part was on isn't connected anymore")
        }
        let source = RegionCapture.sourceRect(for: region.rect, screenFrame: screen.frame)
        guard source.width >= 1, source.height >= 1 else {
            throw AskError.screenCaptureFailed("that part of the screen is empty")
        }
        let filter = try await filterWithoutLocalFlow(displayID: region.displayID).filter
        let size = RegionCapture.outputSize(points: source.size, scale: screen.backingScaleFactor)
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = source
        configuration.width = size.width
        configuration.height = size.height
        // The pointer is wherever the drag ended, or on the Ask box: not part of the question.
        configuration.showsCursor = false
        return try await png(filter: filter, configuration: configuration)
    }

    /// The display, without LocalFlow's own windows.
    static func capturePNG(displayID: CGDirectDisplayID) async throws -> Data {
        let (filter, display) = try await filterWithoutLocalFlow(displayID: displayID)
        let size = AskImageSizing.fit(width: display.width, height: display.height)
        let configuration = SCStreamConfiguration()
        configuration.width = size.width
        configuration.height = size.height
        // The pointer stays in: "what is this?" usually means the thing it's on.
        configuration.showsCursor = true
        return try await png(filter: filter, configuration: configuration)
    }

    private static func filterWithoutLocalFlow(displayID: CGDirectDisplayID) async throws
        -> (filter: SCContentFilter, display: SCDisplay) {
        // All windows, not just on-screen ones, so LocalFlow is listed (and left out)
        // even in the instant before the outline and pill appear.
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw AskError.screenCaptureFailed("that display isn't available to capture")
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApp = content.applications.filter { $0.processID == ownPID }
        return (SCContentFilter(display: display, excludingApplications: ownApp, exceptingWindows: []), display)
    }

    private static func png(filter: SCContentFilter, configuration: SCStreamConfiguration) async throws -> Data {
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw AskError.screenCaptureFailed("couldn't encode the image")
        }
        return png
    }
}
