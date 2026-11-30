import AppKit

/// A dragged part of one display: all Ask is shown in screenshot mode.
struct ScreenRegion: Equatable {
    let displayID: CGDirectDisplayID
    /// In global AppKit points (bottom-left origin), inside that display's frame.
    let rect: CGRect
}

/// Where the part of the screen Ask may see is dragged out (screenshot mode). An overlay
/// over every display in the app; a fake in tests.
@MainActor
protocol RegionPicking: AnyObject {
    /// The dragged part, kept outlined until it's cleared or redrawn.
    var selection: ScreenRegion? { get }
    var isArmed: Bool { get }
    /// The selection changed: drawn, redrawn, or cleared by a click.
    var onChange: (() -> Void)? { get set }
    /// The screen becomes a canvas: a drag draws the part, a click clears it.
    func arm()
    /// Clicks go back to the apps; the outline and the selection are gone.
    func disarm()
}
