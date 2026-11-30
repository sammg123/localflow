import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Lets buttons work on the first click, without making the panel key first.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A click anywhere in the bubble, the scrolling answer included, brings it back in
/// front of the apps that were clicked over it. Pressing on the answer's words takes the
/// keyboard so Cmd+C reaches the selection (the text view asks for it; buttons don't, so
/// a click on one leaves the keyboard with the app being worked in). While Ask's box is
/// open in it, it takes the keyboard like the Ask window does.
private final class AnswerWindow: NSPanel {
    /// Whether the latest press landed on the answer's words.
    private var pressedOnText = false
    /// Ask's box is open in it.
    var takesKeyboard = false

    override var canBecomeKey: Bool { takesKeyboard || pressedOnText || isKeyWindow }

    /// Only a fresh press on the words takes the keyboard again, never a later makeKey.
    override func resignKey() {
        pressedOnText = false
        super.resignKey()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            orderFrontRegardless()
            pressedOnText = isText(at: event.locationInWindow)
        }
        super.sendEvent(event)
    }

    /// The selectable answer is a text field over a text view; the buttons and the rest
    /// are drawn by SwiftUI.
    private func isText(at point: NSPoint) -> Bool {
        var view = contentView?.superview?.hitTest(point)
        while let current = view {
            if current is NSTextField || current is NSText { return true }
            view = current.superview
        }
        return false
    }
}

/// The answer bubble, where the pill appears. It opens floating over everything, so the
/// app being worked in can't come back in front of it before it's seen; the first click
/// anywhere else drops it to an ordinary window, so that app (and any app clicked after)
/// comes in front. Non-activating, so clicking it never takes focus from the app being
/// worked in. Minimizes to a chip in the corner (the – button, Esc, or by itself once
/// another window covers it completely) and expands back from the chip. Dragged by its
/// background it goes anywhere, snapping to dead center, home or the top right, and the
/// next answer opens where it was left. While it shows a conversation, Ask's box opens
/// inside it (it takes the keyboard and sits over everything until the box closes), and
/// the grabber at its top makes the conversation taller or shorter.
@MainActor
final class AnswerPanel: BoxHost {
    static let width: CGFloat = 460
    /// Taller answers scroll inside the bubble.
    static let maxBodyHeight: CGFloat = 380
    /// Covering checks wait this long after the bubble appears, while it fades in.
    private static let settleTime: TimeInterval = 0.4

    let model = AnswerModel()
    var onClose: (() -> Void)?
    var onMinimizeChange: (() -> Void)?
    var onOpenChats: (() -> Void)?
    var onAskAgain: (() -> Void)?
    var onNewChat: (() -> Void)?
    var onInputSend: (() -> Void)?
    var onInputCancel: (() -> Void)?

    private let panel: AnswerWindow
    private let hosting: NSHostingView<AnswerView>
    private var closeHint: String
    private var replyHint = ""
    private var conversationCloseHint = ""
    /// Ask's box, while it's open in the window.
    private var input: ComposerModel?
    private var keys: ComposerKeys?
    /// What the view is given while no box is open in the window.
    private let noInput = ComposerModel()
    /// Where the pointer and the conversation's height were when the grabber was grabbed.
    private var resize: (pointerY: CGFloat, height: CGFloat)?
    private let savedHeight: @MainActor () -> Double
    private let saveHeight: @MainActor (Double) -> Void
    private var chip: AnswerChipPanel!
    private var screen: NSScreen?
    private var shownAt = Date.distantPast
    private var settleCheck: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    /// Waiting for the first click outside the bubble, while it floats.
    private var clickWatchers: [Any] = []
    private var keyMonitor: Any?
    /// Where the pointer is, in screen points (a test stands in for it).
    private let pointerLocation: @MainActor () -> CGPoint
    /// Where it sits; kept for the next answer (this run of the app only).
    private(set) var spot = ComposerSpot.home
    /// The drag under way and where in the bubble it was grabbed. A grab anywhere else is
    /// a new drag, and so is any after a show, hide or minimize: a bubble put away
    /// mid-drag never hears the release.
    private var drag: (grabbed: CGPoint, drag: AgentDrag)?

    private(set) var isMinimized = false
    /// Up in any form: the full bubble or the chip.
    var isVisible: Bool { panel.isVisible || chip.isVisible }
    var frame: NSRect { panel.frame }
    var isKey: Bool { panel.isKeyWindow }
    var chipFrame: NSRect { chip.frame }
    /// A chat is showing: the box opens in this window.
    var hasConversation: Bool { isVisible && model.takesFollowUps }
    var isTakingInput: Bool { input != nil }
    // For the on-screen tests.
    var level: NSWindow.Level { panel.level }

    /// - Parameters:
    ///   - savedHeight: how tall the conversation was last dragged (0 = never), and
    ///   - saveHeight: where a new height is kept; Settings in the app.
    init(closeHint: String, pointerLocation: @escaping @MainActor () -> CGPoint = { NSEvent.mouseLocation },
         savedHeight: @escaping @MainActor () -> Double = { Settings.shared.askTranscriptHeight },
         saveHeight: @escaping @MainActor (Double) -> Void = { Settings.shared.askTranscriptHeight = $0 }) {
        self.pointerLocation = pointerLocation
        self.closeHint = closeHint
        self.savedHeight = savedHeight
        self.saveHeight = saveHeight
        panel = AnswerWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 120),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.level = .normal
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        CaptureShield.shared.cover(panel)
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        hosting = FirstClickHostingView(rootView: AnswerView(model: model, closeHint: closeHint))
        panel.contentView = hosting
        refreshView()
        chip = AnswerChipPanel(
            model: model,
            onExpand: { [weak self] in self?.expand() },
            onClose: { [weak self] in self?.onClose?() }
        )
        observe()
    }

    private func refreshView() {
        hosting.rootView = AnswerView(
            model: model,
            closeHint: closeHint,
            input: input ?? noInput,
            showsInput: input != nil,
            replyHint: replyHint,
            conversationCloseHint: conversationCloseHint,
            onCopy: { [model] in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(model.answer, forType: .string)
            },
            onOpenChats: { [weak self] in self?.onOpenChats?() },
            onMinimize: { [weak self] in self?.minimize() },
            onClose: { [weak self] in self?.onClose?() },
            onDragMoved: { [weak self] in self?.dragMoved($0, grabbed: $1) },
            onDragEnded: { [weak self] in self?.dragEnded() },
            onAskAgain: { [weak self] in self?.onAskAgain?() },
            onNewChat: { [weak self] in self?.onNewChat?() },
            onInputSend: { [weak self] in self?.onInputSend?() },
            onResizeMoved: { [weak self] in self?.resizeMoved() },
            onResizeEnded: { [weak self] in self?.resizeEnded() },
            onResizeReset: { [weak self] in self?.resizeReset() },
            onResizeNudged: { [weak self] in self?.resizeNudged(by: $0) }
        )
    }

    func updateCloseHint(_ hint: String) {
        closeHint = hint
        refreshView()
    }

    func updateConversationHints(reply: String, close: String) {
        replyHint = reply
        conversationCloseHint = close
        refreshView()
    }

    /// A question goes up: under the chat so far (a conversation), or on its own. One
    /// that joins a conversation already on screen appears in it where it is.
    func show(question: String, earlier: [AnswerTurn], style: AnswerStyle, on screen: NSScreen?) {
        let joins = panel.isVisible && !isMinimized && style == .conversation && model.style == .conversation
        model.begin(question: question, earlier: earlier, style: style, keepingLayout: joins)
        guard !joins else { return fit() }
        self.screen = screen
        model.transcriptHeight = TranscriptHeight.saved(savedHeight(), limit: heightLimit)
        isMinimized = false
        drag = nil
        chip.hide()
        present()
    }

    func hide() {
        abandonInput()
        resize = nil
        drag = nil
        settleCheck?.cancel()
        stopWatchingClicks()
        removeKeyMonitor()
        isMinimized = false
        chip.hide()
        guard panel.isVisible else { return }
        panel.orderOut(nil)
    }

    func minimize() {
        guard panel.isVisible, !isMinimized else { return }
        abandonInput()
        resize = nil
        drag = nil
        settleCheck?.cancel()
        stopWatchingClicks()
        removeKeyMonitor()
        isMinimized = true
        panel.orderOut(nil)
        chip.show(on: screen)
        onMinimizeChange?()
    }

    func expand() {
        guard isMinimized else { return }
        isMinimized = false
        chip.hide()
        present()
        onMinimizeChange?()
    }

    /// - Parameter fades: false when it only stepped out to hand the keyboard back.
    private func present(fades: Bool = true) {
        fit()
        shownAt = Date()
        panel.alphaValue = fades ? 0 : 1
        panel.level = .floating
        panel.orderFrontRegardless()
        watchForClickElsewhere()
        installKeyMonitor()
        guard fades else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
            panel.animator().alphaValue = 1
        }
    }

    /// Fit the content now: a question set after the first layout, or a long one, didn't
    /// always grow the window and squeezed out the working row or a line.
    private func fit() {
        hosting.layoutSubtreeIfNeeded()
        panel.setContentSize(hosting.fittingSize)
        place()
    }

    // MARK: - Ask's box, inside a conversation

    /// The box opens under the conversation, right where the window is: it takes the
    /// keyboard and sits over everything (the screenshot-mode canvas included) until the
    /// box closes. A tucked-away conversation comes back for it.
    func showInput(_ input: ComposerModel, on screen: NSScreen?, inPlace: Bool) {
        endInput() // a box already open here gives up its keys first
        self.input = input
        drag = nil
        resize = nil
        settleCheck?.cancel()
        stopWatchingClicks()
        if isMinimized {
            isMinimized = false
            chip.hide()
            onMinimizeChange?()
        }
        let keys = ComposerKeys(model: input) { [weak self] in self?.panel }
        keys.takesModeKeys = true
        keys.onSend = { [weak self] in self?.onInputSend?() }
        keys.onCancel = { [weak self] in self?.onInputCancel?() }
        self.keys = keys
        panel.takesKeyboard = true
        panel.becomesKeyOnlyIfNeeded = false // any click in it keeps the keyboard in the box's window
        refreshView()
        fit()
        panel.alphaValue = 1
        panel.level = .screenSaver
        panel.orderFrontRegardless()
        panel.makeKey()
        installKeyMonitor()
        keys.install()
    }

    /// The box closes and the conversation stays, floating again. If it had the keyboard
    /// it steps out and back in, so the app being worked in gets the keyboard again.
    func hideInput(after outcome: ComposerOutcome) {
        guard input != nil else { return }
        endInput()
        refreshView()
        guard panel.isVisible else { return }
        if panel.isKeyWindow { panel.orderOut(nil) }
        present(fades: false)
    }

    private func endInput() {
        keys?.remove()
        keys = nil
        input = nil
        panel.takesKeyboard = false
        panel.becomesKeyOnlyIfNeeded = true
    }

    /// The window is going away (✕, minimized, replaced) with the box open in it: the
    /// box closes with it, and Ask hears it as a cancel.
    private func abandonInput() {
        guard input != nil else { return }
        endInput()
        refreshView()
        onInputCancel?()
    }

    // MARK: - Made taller or shorter by its grabber

    private var heightLimit: CGFloat {
        TranscriptHeight.limit(visibleHeight: (screen ?? NSScreen.main)?.visibleFrame.height ?? 0)
    }

    /// The conversation follows the pointer: up is taller. The window keeps its spot (at
    /// home its bottom edge), so there it grows up under the pointer.
    func resizeMoved() {
        let pointerY = pointerLocation().y
        let start = resize ?? (pointerY, model.shownTranscriptHeight)
        resize = start
        model.transcriptHeight = TranscriptHeight.dragged(from: start.height, pointerStart: start.pointerY,
                                                          pointer: pointerY, limit: heightLimit)
    }

    /// Let go: it opens at this height from now on.
    func resizeEnded() {
        guard resize != nil else { return }
        resize = nil
        saveHeight(Double(model.transcriptHeight ?? 0))
    }

    /// Back to fitting what's said.
    func resizeReset() {
        resize = nil
        model.transcriptHeight = nil
        saveHeight(0)
    }

    func resizeNudged(by amount: CGFloat) {
        model.transcriptHeight = TranscriptHeight.clamped(model.shownTranscriptHeight + amount, limit: heightLimit)
        saveHeight(Double(model.transcriptHeight ?? 0))
    }

    private func observe() {
        let center = NotificationCenter.default
        // The hosting view sizes the window to the answer, keeping the TOP edge fixed.
        // Re-place it after every resize: at home the bubble grows upward, centered it
        // grows both ways.
        observers.append(center.addObserver(forName: NSWindow.didResizeNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        })
        observers.append(center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkCovered() }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated { self?.otherAppActivated(pid) }
        })
    }

    /// Clicks in other apps (global) and in LocalFlow's other windows (local).
    private func watchForClickElsewhere() {
        guard clickWatchers.isEmpty else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            let underClick = event.cgEvent?.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent) ?? 0
            MainActor.assumeIsolated {
                self?.stepBack(behind: underClick > 0 ? Int(underClick)
                    : NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0))
            }
        }) {
            clickWatchers.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            MainActor.assumeIsolated {
                if let self, event.window !== self.panel { self.stepBack(behind: event.windowNumber) }
            }
            return event
        }) {
            clickWatchers.append(local)
        }
    }

    private func stopWatchingClicks() {
        clickWatchers.forEach(NSEvent.removeMonitor)
        clickWatchers = []
    }

    /// Cmd+C and Cmd+A for selected words. (LocalFlow has no Edit menu, which is what
    /// normally routes them, and the app is usually not active.)
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, event.window === self.panel, let action = Self.editAction(for: event) else { return event }
                return self.panel.firstResponder?.tryToPerform(action, with: nil) == true ? nil : event
            }
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    static func editAction(for event: NSEvent) -> Selector? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags == .command else { return nil }
        switch Int(event.keyCode) {
        case kVK_ANSI_C: return #selector(NSText.copy(_:))
        case kVK_ANSI_A: return #selector(NSText.selectAll(_:))
        default: return nil
        }
    }

    /// Becomes an ordinary window behind the clicked one, so that app comes in front
    /// however its own click and this one race.
    private func stepBack(behind clicked: Int) {
        stopWatchingClicks()
        panel.level = .normal
        guard let id = CGWindowID(exactly: clicked),
              let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              let number = Self.windowToGoBehind(clicked, among: windows) else { return }
        panel.order(.below, relativeTo: number)
    }

    /// Switching apps without a click (Cmd-Tab) counts as clicking that app. The app being
    /// worked in taking the keyboard back as the Ask window closes doesn't.
    private func otherAppActivated(_ pid: pid_t?) {
        guard let pid, pid != ProcessInfo.processInfo.processIdentifier, !clickWatchers.isEmpty,
              Date().timeIntervalSince(shownAt) >= Self.settleTime else { return }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        stepBack(behind: Self.frontWindow(of: pid, among: windows) ?? 0)
    }

    /// Completely covered by another window: tuck into the chip so it's one click away
    /// instead of lost behind it.
    private func checkCovered() {
        guard panel.isVisible, !isMinimized, input == nil, !panel.occlusionState.contains(.visible) else { return }
        let settling = Self.settleTime - Date().timeIntervalSince(shownAt)
        guard settling <= 0 else {
            settleCheck?.cancel()
            settleCheck = Task { [weak self] in
                try? await Task.sleep(for: .seconds(settling))
                guard !Task.isCancelled else { return }
                self?.checkCovered()
            }
            return
        }
        guard isCoveredByAWindow() else { return }
        minimize()
    }

    /// Occlusion also reports a locked screen, a sleeping display and Mission Control,
    /// none of which should tuck the bubble away; only a real window over it does.
    private func isCoveredByAWindow() -> Bool {
        let options: CGWindowListOption = [.optionOnScreenAboveWindow, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, CGWindowID(panel.windowNumber)) as? [[String: Any]] else {
            return false
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? panel.frame.maxY
        let frame = panel.frame
        let bubble = CGRect(x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height)
        return Self.isCovered(bubble, by: windows)
    }

    /// Whether one ordinary, visible window (as CGWindowListCopyWindowInfo lists them)
    /// sits over all of `bubble`. Both in top-left screen coordinates.
    static func isCovered(_ bubble: CGRect, by windows: [[String: Any]]) -> Bool {
        windows.contains { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
            return rect.contains(bubble)
        }
    }

    /// The clicked window, when it's an ordinary app window (as CGWindowListCopyWindowInfo
    /// lists them) the bubble can go behind. The desktop, Dock and menu bar don't count.
    static func windowToGoBehind(_ number: Int, among windows: [[String: Any]]) -> Int? {
        guard number > 0 else { return nil }
        let isOrdinary = windows.contains { info in
            (info[kCGWindowNumber as String] as? Int) == number && (info[kCGWindowLayer as String] as? Int) == 0
        }
        return isOrdinary ? number : nil
    }

    /// An app's frontmost ordinary window, from CGWindowListCopyWindowInfo's
    /// front-to-back list.
    static func frontWindow(of pid: pid_t, among windows: [[String: Any]]) -> Int? {
        let front = windows.first { info in
            (info[kCGWindowOwnerPID as String] as? Int) == Int(pid) && (info[kCGWindowLayer as String] as? Int) == 0
        }
        return front?[kCGWindowNumber as String] as? Int
    }

    /// At its spot for its current size: home keeps the bottom edge where the pill sits,
    /// dead center stays centered, anywhere else keeps its top edge. Left alone mid-drag.
    private func place() {
        guard drag == nil, let screen = screen ?? NSScreen.main else { return }
        let target = spot.frame(size: panel.frame.size, in: screen.visibleFrame)
        if panel.frame.origin != target.origin { panel.setFrameOrigin(target.origin) }
        panel.invalidateShadow()
    }

    // MARK: - Dragged by its background

    /// Follows the pointer, onto any screen, kept wholly on it. `translation` is how far the
    /// pointer has come (only the first move's counts) and `grabbed` where in the bubble it
    /// went down. Words still arriving grow it downward under the pointer meanwhile.
    func dragMoved(_ translation: CGSize, grabbed: CGPoint) {
        let pointer = pointerLocation()
        let drag = self.drag.flatMap { $0.grabbed == grabbed ? $0.drag : nil }
            ?? AgentDrag(pointer: pointer, translation: translation, frame: panel.frame)
        self.drag = (grabbed, drag)
        if let under = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) { screen = under }
        guard let screen = screen ?? NSScreen.main else { return }
        let moved = drag.frame(at: pointer)
        let size = panel.frame.size
        let hanging = NSRect(x: moved.minX, y: moved.maxY - size.height, width: size.width, height: size.height)
        panel.setFrameOrigin(AgentPlacement.clamped(hanging, in: screen.visibleFrame).origin)
    }

    /// Let go: it snaps to dead center, home or the top right when it's close to one, else
    /// stays put, and the next answer opens there.
    /// Words that arrived during the glide grew it from the old size: placed again once there.
    func dragEnded() {
        guard drag != nil else { return }
        drag = nil
        guard let screen = screen ?? NSScreen.main else { return }
        spot = ComposerSpot.dropped(panel.frame, in: screen.visibleFrame)
        panel.glide(to: spot.frame(size: panel.frame.size, in: screen.visibleFrame)) { [weak self] in
            self?.place()
        }
    }
}
