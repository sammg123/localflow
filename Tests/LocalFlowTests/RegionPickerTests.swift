import AppKit
import Foundation
import Testing
@testable import LocalFlow

/// Stands in for the overlay windows: records what it's told and lets a test press, drag
/// and release on it.
@MainActor
final class FakeRegionOverlays: RegionOverlaySurface {
    var onPress: ((CGPoint, RegionDisplay) -> Void)?
    var onDrag: ((CGPoint) -> Void)?
    var onRelease: ((CGPoint) -> Void)?
    private(set) var shownOn: [RegionDisplay] = []
    private(set) var isShown = false
    private(set) var outlined: ScreenRegion?
    private(set) var shows = 0

    func show(on displays: [RegionDisplay]) {
        shownOn = displays
        isShown = true
        shows += 1
    }

    func hide() {
        isShown = false
    }

    func outline(_ selection: ScreenRegion?) {
        outlined = selection
    }

    func drag(from start: CGPoint, to end: CGPoint, on display: RegionDisplay) {
        onPress?(start, display)
        onDrag?(CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2))
        onRelease?(end)
    }
}

@MainActor
@Suite("Screenshot mode: the canvas over the screen")
struct RegionPickerTests {
    private let main = RegionDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982))
    private let second = RegionDisplay(id: 2, frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080))

    private final class Screens {
        var displays: [RegionDisplay]
        init(_ displays: [RegionDisplay]) { self.displays = displays }
    }

    private func make(_ displays: [RegionDisplay]? = nil) -> (RegionPicker, FakeRegionOverlays, Screens) {
        let overlays = FakeRegionOverlays()
        let screens = Screens(displays ?? [main, second])
        let picker = RegionPicker(overlays: overlays, displays: { screens.displays }, watchesScreens: false)
        return (picker, overlays, screens)
    }

    @Test("arming covers every display; nothing is selected yet")
    func armCovers() {
        let (picker, overlays, _) = make()
        #expect(!picker.isArmed)
        picker.arm()
        #expect(picker.isArmed)
        #expect(overlays.isShown)
        #expect(overlays.shownOn == [main, second])
        #expect(picker.selection == nil)
    }

    @Test("a drag selects the part, outlines it and says so")
    func dragSelects() {
        let (picker, overlays, _) = make()
        var changes = 0
        picker.onChange = { changes += 1 }
        picker.arm()
        overlays.drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300), on: main)
        let expected = ScreenRegion(displayID: 1, rect: CGRect(x: 100, y: 100, width: 300, height: 200))
        #expect(picker.selection == expected)
        #expect(overlays.outlined == expected)
        #expect(changes == 2) // half way, then the full drag
    }

    @Test("a new press deletes the old part before anything new is drawn")
    func pressDeletes() {
        let (picker, overlays, _) = make()
        picker.arm()
        overlays.drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300), on: main)
        var changes = 0
        picker.onChange = { changes += 1 }
        overlays.onPress?(CGPoint(x: 600, y: 600), main)
        #expect(picker.selection == nil)
        #expect(overlays.outlined == nil)
        #expect(changes == 1)
    }

    @Test("a click anywhere clears the part")
    func clickClears() {
        let (picker, overlays, _) = make()
        picker.arm()
        overlays.drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300), on: main)
        overlays.onPress?(CGPoint(x: 1700, y: 500), second)
        overlays.onRelease?(CGPoint(x: 1700, y: 500))
        #expect(picker.selection == nil)
    }

    @Test("a part can be drawn on any display, one at a time")
    func anyDisplay() {
        let (picker, overlays, _) = make()
        picker.arm()
        overlays.drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300), on: main)
        overlays.drag(from: CGPoint(x: 1600, y: 200), to: CGPoint(x: 1900, y: 500), on: second)
        #expect(picker.selection == ScreenRegion(displayID: 2, rect: CGRect(x: 1600, y: 200, width: 300, height: 300)))
    }

    @Test("disarming takes the canvas away and forgets the part")
    func disarmClears() {
        let (picker, overlays, _) = make()
        picker.arm()
        overlays.drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300), on: main)
        var changes = 0
        picker.onChange = { changes += 1 }
        picker.disarm()
        #expect(!picker.isArmed)
        #expect(!overlays.isShown)
        #expect(picker.selection == nil)
        #expect(overlays.outlined == nil)
        #expect(changes == 1)
    }

    @Test("disarming with nothing selected says nothing")
    func disarmQuiet() {
        let (picker, _, _) = make()
        var changes = 0
        picker.onChange = { changes += 1 }
        picker.arm()
        picker.disarm()
        #expect(changes == 0)
    }

    @Test("a drag that arrives after disarming selects nothing")
    func lateEventsIgnored() {
        let (picker, overlays, _) = make()
        picker.arm()
        overlays.onPress?(CGPoint(x: 100, y: 100), main)
        picker.disarm()
        overlays.onDrag?(CGPoint(x: 300, y: 300))
        overlays.onRelease?(CGPoint(x: 400, y: 400))
        #expect(picker.selection == nil)
    }

    @Test("arming again starts clean, on the displays there are now")
    func armAgain() {
        let (picker, overlays, screens) = make()
        picker.arm()
        overlays.drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300), on: main)
        picker.disarm()
        screens.displays = [main]
        picker.arm()
        #expect(picker.selection == nil)
        #expect(overlays.shownOn == [main])
    }

    @Test("a display unplugged while armed takes its part with it and the canvas covers what's left")
    func displayUnplugged() {
        let (picker, overlays, screens) = make()
        picker.arm()
        overlays.drag(from: CGPoint(x: 1600, y: 200), to: CGPoint(x: 1900, y: 500), on: second)
        screens.displays = [main]
        picker.screensChanged()
        #expect(picker.selection == nil)
        #expect(overlays.shownOn == [main])
        #expect(picker.isArmed)
    }

    @Test("a display that moved or changed size takes its part with it: the box would no longer be where it was drawn")
    func displayRearranged() {
        let (picker, overlays, screens) = make()
        picker.arm()
        overlays.drag(from: CGPoint(x: 1600, y: 200), to: CGPoint(x: 1900, y: 500), on: second)
        #expect(picker.selection != nil)

        let moved = RegionDisplay(id: second.id, frame: second.frame.offsetBy(dx: 0, dy: 400))
        screens.displays = [main, moved]
        picker.screensChanged()

        #expect(picker.selection == nil)
        #expect(overlays.shownOn == [main, moved])
    }

    @Test("a change to another display leaves a part on this one alone")
    func otherDisplayChanged() {
        let (picker, overlays, screens) = make()
        picker.arm()
        overlays.drag(from: CGPoint(x: 100, y: 200), to: CGPoint(x: 400, y: 500), on: main)
        let kept = picker.selection

        screens.displays = [main]
        picker.screensChanged()

        #expect(kept != nil)
        #expect(picker.selection == kept)
    }

    @Test("a display change while not armed shows nothing")
    func displayChangeWhileIdle() {
        let (picker, overlays, _) = make()
        picker.screensChanged()
        #expect(!overlays.isShown)
        #expect(overlays.shows == 0)
    }
}

@MainActor
@Suite("Screenshot mode: what the overlay draws")
struct RegionOverlayDrawingTests {
    private let main = RegionDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982))
    private let second = RegionDisplay(id: 2, frame: CGRect(x: 1512, y: -200, width: 1920, height: 1080))

    @Test("with nothing selected nothing is outlined or dimmed")
    func nothingSelected() {
        #expect(RegionOverlayLook.outline(of: nil, on: main) == nil)
        #expect(!RegionOverlayLook.dims(nil))
    }

    @Test("the part is outlined in its own display's coordinates")
    func outlineIsLocal() {
        let region = ScreenRegion(displayID: 2, rect: CGRect(x: 1612, y: 0, width: 300, height: 200))
        #expect(RegionOverlayLook.outline(of: region, on: second) == CGRect(x: 100, y: 200, width: 300, height: 200))
    }

    @Test("other displays are dimmed with no outline: they're outside the part too")
    func otherDisplayDimmed() {
        let region = ScreenRegion(displayID: 2, rect: CGRect(x: 1612, y: 0, width: 300, height: 200))
        #expect(RegionOverlayLook.outline(of: region, on: main) == nil)
        #expect(RegionOverlayLook.dims(region))
    }
}
