import AppKit

/// Keeps LocalFlow's floating windows out of screen shares, recordings and screenshots:
/// each window that calls `cover` is left out of what other apps capture while the shield
/// is on. It only covers the pixels. The app still shows in the list of running apps.
@MainActor
final class CaptureShield {
    static let defaultsKey = "hideFromCapture"
    static let shared = CaptureShield(isOn: Settings.shared.hideFromCapture)

    /// On unless it was turned off in Settings.
    static func saved(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: defaultsKey) as? Bool ?? true
    }

    private let windows = NSHashTable<NSWindow>.weakObjects()

    var isOn: Bool {
        didSet {
            guard isOn != oldValue else { return }
            windows.allObjects.forEach(apply)
        }
    }

    init(isOn: Bool) {
        self.isOn = isOn
    }

    /// Call once when the window is made; it follows the shield from then on.
    func cover(_ window: NSWindow) {
        windows.add(window)
        apply(to: window)
    }

    var coveredCount: Int { windows.allObjects.count }

    func covers(_ window: NSWindow) -> Bool {
        windows.contains(window)
    }

    private func apply(to window: NSWindow) {
        window.sharingType = isOn ? .none : .readOnly
    }
}
