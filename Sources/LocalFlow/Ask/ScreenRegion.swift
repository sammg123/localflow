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

/// One display the canvas covers.
struct RegionDisplay: Equatable {
    let id: CGDirectDisplayID
    /// In global AppKit points (bottom-left origin).
    let frame: CGRect
}

/// A drag's rectangle. Pure, so every drag is testable.
enum RegionDrag {
    /// A drag shorter than this on either side is a click, which selects nothing.
    static let minimumSide: CGFloat = 8

    /// The rectangle between where the pointer went down and where it is, in global AppKit
    /// points, kept inside the display. Nil when it's too small to be meant as a drag.
    static func rect(from start: CGPoint, to end: CGPoint, in bounds: CGRect) -> CGRect? {
        let first = clamped(start, to: bounds)
        let second = clamped(end, to: bounds)
        let rect = CGRect(x: min(first.x, second.x), y: min(first.y, second.y),
                          width: abs(first.x - second.x), height: abs(first.y - second.y))
        guard rect.width >= minimumSide, rect.height >= minimumSide else { return nil }
        return rect
    }

    private static func clamped(_ point: CGPoint, to bounds: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, bounds.minX), bounds.maxX), y: min(max(point.y, bounds.minY), bounds.maxY))
    }
}

/// The canvas's press, drag and release. Values only: each event returns a new canvas.
struct RegionCanvas: Equatable {
    private struct Press: Equatable {
        let display: RegionDisplay
        let start: CGPoint
    }

    private(set) var selection: ScreenRegion?
    private var press: Press?

    /// The pointer went down: the old part is deleted before anything new is drawn.
    func pressed(at point: CGPoint, on display: RegionDisplay) -> RegionCanvas {
        var next = self
        next.selection = nil
        next.press = Press(display: display, start: point)
        return next
    }

    /// The part follows the pointer, on the display the press began on.
    func dragged(to point: CGPoint) -> RegionCanvas {
        guard let press else { return self }
        var next = self
        next.selection = RegionDrag.rect(from: press.start, to: point, in: press.display.frame)
            .map { ScreenRegion(displayID: press.display.id, rect: $0) }
        return next
    }

    /// Let go: the part stays, or nothing does if it was only a click.
    func released(at point: CGPoint) -> RegionCanvas {
        guard press != nil else { return self }
        var next = dragged(to: point)
        next.press = nil
        return next
    }
}

/// Turning a dragged part into what the screenshot is asked for.
enum RegionCapture {
    /// The part within its display, in points from the display's TOP-left corner, as the
    /// screenshot's source rectangle wants it. Cut to the display.
    static func sourceRect(for rect: CGRect, screenFrame: CGRect) -> CGRect {
        let inside = rect.intersection(screenFrame)
        guard !inside.isNull else { return .zero }
        return CGRect(x: inside.minX - screenFrame.minX, y: screenFrame.maxY - inside.maxY,
                      width: inside.width, height: inside.height)
    }

    /// The picture's size in pixels: the part at the display's own sharpness, so small text
    /// in a small part stays readable, scaled down when its longest side is past the limit.
    static func outputSize(points: CGSize, scale: CGFloat,
                           maxSide: Int = AskImageSizing.maxSide) -> (width: Int, height: Int) {
        let width = max(1, Int((points.width * scale).rounded()))
        let height = max(1, Int((points.height * scale).rounded()))
        let fitted = AskImageSizing.fit(width: width, height: height, maxSide: maxSide)
        return (max(1, fitted.width), max(1, fitted.height))
    }
}
