import AppKit
import Foundation
import Testing
@testable import LocalFlow

@Suite("Screenshot mode: the drag's math")
struct RegionDragTests {
    private let display = CGRect(x: 0, y: 0, width: 1512, height: 982)

    @Test("a drag down and to the right is the rectangle between the two points")
    func plainDrag() {
        let rect = RegionDrag.rect(from: CGPoint(x: 100, y: 500), to: CGPoint(x: 400, y: 300), in: display)
        #expect(rect == CGRect(x: 100, y: 300, width: 300, height: 200))
    }

    @Test("a drag up and to the left is the same rectangle")
    func reversedDrag() {
        let rect = RegionDrag.rect(from: CGPoint(x: 400, y: 300), to: CGPoint(x: 100, y: 500), in: display)
        #expect(rect == CGRect(x: 100, y: 300, width: 300, height: 200))
    }

    @Test("a drag past the edge of the display stops at the edge")
    func clampedToDisplay() {
        let rect = RegionDrag.rect(from: CGPoint(x: 1400, y: 900), to: CGPoint(x: 1700, y: 1200), in: display)
        #expect(rect == CGRect(x: 1400, y: 900, width: 112, height: 82))
    }

    @Test("on a second display the rectangle stays inside that display")
    func clampedToSecondDisplay() {
        let second = CGRect(x: 1512, y: -200, width: 1920, height: 1080)
        let rect = RegionDrag.rect(from: CGPoint(x: 1600, y: 0), to: CGPoint(x: 1400, y: -400), in: second)
        #expect(rect == CGRect(x: 1512, y: -200, width: 88, height: 200))
    }

    @Test("a press and release in place is a click, not a selection")
    func clickIsNothing() {
        let point = CGPoint(x: 300, y: 300)
        #expect(RegionDrag.rect(from: point, to: point, in: display) == nil)
    }

    @Test("a sliver thinner than the minimum on either side is a click", arguments: [
        CGPoint(x: 307, y: 600), CGPoint(x: 600, y: 307), CGPoint(x: 304, y: 304),
    ])
    func sliverIsNothing(end: CGPoint) {
        #expect(RegionDrag.rect(from: CGPoint(x: 300, y: 300), to: end, in: display) == nil)
    }

    @Test("exactly the minimum on both sides counts")
    func minimumCounts() {
        let side = RegionDrag.minimumSide
        let rect = RegionDrag.rect(from: CGPoint(x: 300, y: 300), to: CGPoint(x: 300 + side, y: 300 + side), in: display)
        #expect(rect == CGRect(x: 300, y: 300, width: side, height: side))
    }
}

@Suite("Screenshot mode: what's captured")
struct RegionCaptureTests {
    @Test("the capture rectangle is measured from the display's top left")
    func sourceRectOnMainDisplay() {
        let frame = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let source = RegionCapture.sourceRect(for: CGRect(x: 100, y: 100, width: 200, height: 300), screenFrame: frame)
        #expect(source == CGRect(x: 100, y: 582, width: 200, height: 300))
    }

    @Test("on a second display it's measured from that display's own top left")
    func sourceRectOnSecondDisplay() {
        let frame = CGRect(x: 1512, y: -200, width: 1920, height: 1080)
        let source = RegionCapture.sourceRect(for: CGRect(x: 1612, y: 0, width: 100, height: 100), screenFrame: frame)
        #expect(source == CGRect(x: 100, y: 780, width: 100, height: 100))
    }

    @Test("a rectangle hanging off the display is cut to it")
    func sourceRectCutToDisplay() {
        let frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let source = RegionCapture.sourceRect(for: CGRect(x: 900, y: 700, width: 300, height: 300), screenFrame: frame)
        #expect(source == CGRect(x: 900, y: 0, width: 100, height: 100))
    }

    @Test("a small part is captured at the display's full sharpness")
    func retinaSize() {
        let size = RegionCapture.outputSize(points: CGSize(width: 200, height: 100), scale: 2)
        #expect(size.width == 400)
        #expect(size.height == 200)
    }

    @Test("a big part is scaled down to the longest side Ask sends")
    func bigPartScaledDown() {
        let size = RegionCapture.outputSize(points: CGSize(width: 1500, height: 800), scale: 2)
        #expect(size.width == AskImageSizing.maxSide)
        #expect(size.height == 1024)
    }

    @Test("the picture is never zero pixels on a side")
    func neverEmpty() {
        let size = RegionCapture.outputSize(points: CGSize(width: 0.2, height: 4000), scale: 1)
        #expect(size.width >= 1)
        #expect(size.height >= 1)
    }
}

@Suite("Screenshot mode: press, drag, release")
struct RegionCanvasTests {
    private let main = RegionDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982))
    private let second = RegionDisplay(id: 2, frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080))

    @Test("a drag draws the part as it goes and keeps it on release")
    func dragDraws() {
        let pressed = RegionCanvas().pressed(at: CGPoint(x: 100, y: 100), on: main)
        #expect(pressed.selection == nil)
        let dragging = pressed.dragged(to: CGPoint(x: 300, y: 250))
        #expect(dragging.selection == ScreenRegion(displayID: 1, rect: CGRect(x: 100, y: 100, width: 200, height: 150)))
        let done = dragging.released(at: CGPoint(x: 320, y: 260))
        #expect(done.selection == ScreenRegion(displayID: 1, rect: CGRect(x: 100, y: 100, width: 220, height: 160)))
    }

    @Test("a new press deletes the old part straight away")
    func pressDeletes() {
        let drawn = RegionCanvas().pressed(at: CGPoint(x: 100, y: 100), on: main).released(at: CGPoint(x: 300, y: 300))
        #expect(drawn.selection != nil)
        #expect(drawn.pressed(at: CGPoint(x: 500, y: 500), on: main).selection == nil)
    }

    @Test("a click clears the part and draws nothing")
    func clickClears() {
        let drawn = RegionCanvas().pressed(at: CGPoint(x: 100, y: 100), on: main).released(at: CGPoint(x: 300, y: 300))
        let clicked = drawn.pressed(at: CGPoint(x: 700, y: 700), on: main).released(at: CGPoint(x: 701, y: 700))
        #expect(clicked.selection == nil)
    }

    @Test("there's one part across all displays: drawing on another display replaces it")
    func oneAcrossDisplays() {
        let drawn = RegionCanvas().pressed(at: CGPoint(x: 100, y: 100), on: main).released(at: CGPoint(x: 300, y: 300))
        let other = drawn.pressed(at: CGPoint(x: 1600, y: 100), on: second).released(at: CGPoint(x: 1800, y: 400))
        #expect(other.selection == ScreenRegion(displayID: 2, rect: CGRect(x: 1600, y: 100, width: 200, height: 300)))
    }

    @Test("a drag that leaves its display stops at that display's edge")
    func staysOnItsDisplay() {
        let dragged = RegionCanvas().pressed(at: CGPoint(x: 1400, y: 100), on: main).released(at: CGPoint(x: 1700, y: 300))
        #expect(dragged.selection == ScreenRegion(displayID: 1, rect: CGRect(x: 1400, y: 100, width: 112, height: 200)))
    }

    @Test("a move or a release with no press does nothing")
    func strayEvents() {
        #expect(RegionCanvas().dragged(to: CGPoint(x: 5, y: 5)).selection == nil)
        let drawn = RegionCanvas().pressed(at: CGPoint(x: 100, y: 100), on: main).released(at: CGPoint(x: 300, y: 300))
        #expect(drawn.released(at: CGPoint(x: 900, y: 900)) == drawn)
        #expect(drawn.dragged(to: CGPoint(x: 900, y: 900)) == drawn)
    }
}
