import AppKit

/// The screenshot-mode canvas. (Placeholder: the overlay lands with the region picker.)
@MainActor
final class RegionPicker: RegionPicking {
    private(set) var selection: ScreenRegion?
    private(set) var isArmed = false
    var onChange: (() -> Void)?

    func arm() { isArmed = true }

    func disarm() {
        isArmed = false
        selection = nil
    }
}
