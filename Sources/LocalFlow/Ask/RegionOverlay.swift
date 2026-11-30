import AppKit
import SwiftUI

/// What an overlay draws for the part, per display.
enum RegionOverlayLook {
    static let outlineWidth: CGFloat = 2
    /// How dark everything outside the part goes.
    static let dim: CGFloat = 0.12
    /// Too faint to see, but never fully clear: the window server hands clicks on fully
    /// clear pixels to whatever is behind.
    static let clickCatcher: CGFloat = 0.01

    /// The part's outline in a display's own coordinates (from its bottom left), or nil
    /// when the part is on another display or there is none.
    static func outline(of selection: ScreenRegion?, on display: RegionDisplay) -> CGRect? {
        guard let selection, selection.displayID == display.id else { return nil }
        return selection.rect.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
    }

    /// Everything outside the part is dimmed, on every display, once there is a part.
    static func dims(_ selection: ScreenRegion?) -> Bool {
        selection != nil
    }
}

/// Covers one display. It can never take the keyboard, so the Ask box keeps it.
private final class RegionOverlayWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The canvas on one display: takes every press, drag and release, shows a crosshair, and
/// draws the part's outline with the rest dimmed.
final class RegionOverlayView: NSView {
    let display: RegionDisplay
    var onPress: ((CGPoint) -> Void)?
    var onDrag: ((CGPoint) -> Void)?
    var onRelease: ((CGPoint) -> Void)?

    var selection: ScreenRegion? {
        didSet { if selection != oldValue { needsDisplay = true } }
    }

    init(display: RegionDisplay) {
        self.display = display
        super.init(frame: NSRect(origin: .zero, size: display.frame.size))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Drag to choose what Ask sees")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("RegionOverlayView is built in code")
    }

    /// The first click draws; it doesn't just wake the window.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { onPress?(screenPoint(of: event)) }
    override func mouseDragged(with event: NSEvent) { onDrag?(screenPoint(of: event)) }
    override func mouseUp(with event: NSEvent) { onRelease?(screenPoint(of: event)) }

    private func screenPoint(of event: NSEvent) -> CGPoint {
        window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
    }

    // MARK: - Crosshair (best effort: LocalFlow is rarely the active app)

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .cursorUpdate],
            owner: self
        ))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseEntered(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseMoved(with event: NSEvent) { NSCursor.crosshair.set() }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let dimmed = RegionOverlayLook.dims(selection)
        NSColor.black.withAlphaComponent(dimmed ? RegionOverlayLook.dim : RegionOverlayLook.clickCatcher).setFill()
        guard let outline = RegionOverlayLook.outline(of: selection, on: display) else {
            bounds.fill()
            return
        }
        // Dim around the part, leaving it as it is on screen.
        let around = NSBezierPath(rect: bounds)
        around.appendRect(outline)
        around.windingRule = .evenOdd
        around.fill()
        NSColor.black.withAlphaComponent(RegionOverlayLook.clickCatcher).setFill()
        outline.fill()

        NSColor(AnswerView.askBlue).setStroke()
        let half = RegionOverlayLook.outlineWidth / 2
        let stroke = NSBezierPath(rect: outline.insetBy(dx: half, dy: half))
        stroke.lineWidth = RegionOverlayLook.outlineWidth
        stroke.stroke()
    }
}

/// One see-through window over each display, just under the Ask box and the agent's
/// window (which sit at the screen-saver level), over everything else, full-screen apps
/// included. LocalFlow's windows are left out of screenshots, so neither the dimming nor
/// the outline is ever in the picture.
@MainActor
final class RegionOverlayWindows: RegionOverlaySurface {
    var onPress: ((CGPoint, RegionDisplay) -> Void)?
    var onDrag: ((CGPoint) -> Void)?
    var onRelease: ((CGPoint) -> Void)?

    static let level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)

    private var overlays: [(window: NSPanel, view: RegionOverlayView)] = []
    private var selection: ScreenRegion?

    /// For the on-screen tests.
    var windows: [NSWindow] { overlays.map(\.window) }

    func show(on displays: [RegionDisplay]) {
        if overlays.map(\.view.display) != displays {
            overlays.forEach { $0.window.orderOut(nil) }
            overlays = displays.map(makeOverlay)
        }
        for overlay in overlays {
            overlay.view.selection = selection
            overlay.window.setFrame(overlay.view.display.frame, display: true)
            overlay.window.orderFrontRegardless()
        }
    }

    func hide() {
        overlays.forEach { $0.window.orderOut(nil) }
    }

    func outline(_ selection: ScreenRegion?) {
        self.selection = selection
        overlays.forEach { $0.view.selection = selection }
    }

    private func makeOverlay(for display: RegionDisplay) -> (window: NSPanel, view: RegionOverlayView) {
        let window = RegionOverlayWindow(
            contentRect: display.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        window.level = Self.level
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = false
        window.acceptsMouseMovedEvents = true
        window.hidesOnDeactivate = false
        CaptureShield.shared.cover(window)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let view = RegionOverlayView(display: display)
        view.onPress = { [weak self] point in self?.onPress?(point, display) }
        view.onDrag = { [weak self] point in self?.onDrag?(point) }
        view.onRelease = { [weak self] point in self?.onRelease?(point) }
        window.contentView = view
        return (window, view)
    }
}
