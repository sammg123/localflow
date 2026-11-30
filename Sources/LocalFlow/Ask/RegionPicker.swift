import AppKit

/// What covers the displays while the screen is a canvas. The overlay windows in the app;
/// a fake in tests.
@MainActor
protocol RegionOverlaySurface: AnyObject {
    /// The pointer went down at a global AppKit point, on this display.
    var onPress: ((CGPoint, RegionDisplay) -> Void)? { get set }
    var onDrag: ((CGPoint) -> Void)? { get set }
    var onRelease: ((CGPoint) -> Void)? { get set }
    /// Covers exactly these displays, taking every click on them.
    func show(on displays: [RegionDisplay])
    func hide()
    /// Draws the part's outline (and dims the rest), or clears it.
    func outline(_ selection: ScreenRegion?)
}

/// The screenshot-mode canvas: while armed, every display is covered by a see-through
/// overlay that takes the mouse. A drag draws the one part of the screen Ask may see, a new
/// press deletes it, and a click leaves nothing selected. The part stays outlined until
/// the canvas is disarmed. The overlays never take the keyboard and never activate the app,
/// so the Ask box above them keeps typing.
@MainActor
final class RegionPicker: RegionPicking {
    private(set) var selection: ScreenRegion?
    private(set) var isArmed = false
    var onChange: (() -> Void)?

    private let overlays: RegionOverlaySurface
    private let displays: @MainActor () -> [RegionDisplay]
    private var canvas = RegionCanvas()
    /// The displays the canvas covers, as they were when it last covered them.
    private var covered: [RegionDisplay] = []
    private var screenWatch: NSObjectProtocol?

    /// - Parameters:
    ///   - displays: the displays there are right now, read on every arm.
    ///   - watchesScreens: follow displays being plugged in and out while armed (off in tests).
    init(overlays: RegionOverlaySurface? = nil,
         displays: @escaping @MainActor () -> [RegionDisplay] = RegionDisplay.connected,
         watchesScreens: Bool = true) {
        self.overlays = overlays ?? RegionOverlayWindows()
        self.displays = displays
        self.overlays.onPress = { [weak self] point, display in
            self?.apply { $0.pressed(at: point, on: display) }
        }
        self.overlays.onDrag = { [weak self] point in self?.apply { $0.dragged(to: point) } }
        self.overlays.onRelease = { [weak self] point in self?.apply { $0.released(at: point) } }
        guard watchesScreens else { return }
        screenWatch = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
    }

    deinit {
        if let screenWatch { NotificationCenter.default.removeObserver(screenWatch) }
    }

    func arm() {
        isArmed = true
        covered = displays()
        overlays.show(on: covered)
    }

    func disarm() {
        isArmed = false
        overlays.hide()
        canvas = RegionCanvas()
        select(nil)
    }

    /// A display was plugged in, unplugged or rearranged: cover what there is now. A part
    /// on a display that's gone, moved or resized goes with it: the box would no longer be
    /// around what it was drawn around.
    func screensChanged() {
        guard isArmed else { return }
        let before = covered
        covered = displays()
        overlays.show(on: covered)
        guard let selection else { return }
        let was = before.first { $0.id == selection.displayID }
        guard was == nil || !covered.contains(where: { $0 == was }) else { return }
        canvas = RegionCanvas()
        select(nil)
    }

    /// A mouse event from the overlays. One that arrives after disarming does nothing.
    private func apply(_ event: (RegionCanvas) -> RegionCanvas) {
        guard isArmed else { return }
        canvas = event(canvas)
        select(canvas.selection)
    }

    private func select(_ next: ScreenRegion?) {
        guard next != selection else { return }
        selection = next
        overlays.outline(next)
        onChange?()
    }
}

extension RegionDisplay {
    /// Every display connected right now.
    @MainActor
    static func connected() -> [RegionDisplay] {
        NSScreen.screens.compactMap { screen in
            ScreenCapturer.displayID(of: screen).map { RegionDisplay(id: $0, frame: screen.frame) }
        }
    }
}
