import AppKit

/// A window with a conversation in it that Ask's box can open inside, instead of in a
/// window of its own: the agent's window, and the answer window while it shows a chat.
/// Fakes in tests.
@MainActor
protocol BoxHost: AnyObject {
    /// There's a conversation to write under: its window is up, or tucked away.
    var hasConversation: Bool { get }
    /// Its window is up, wherever it sits: the box opens right there.
    var isVisible: Bool { get }
    /// Return and Esc in the box.
    var onInputSend: (() -> Void)? { get set }
    var onInputCancel: (() -> Void)? { get set }
    /// Opens the box under the conversation: in place, or at home where the Ask window sits.
    func showInput(_ model: ComposerModel, on screen: NSScreen?, inPlace: Bool)
    func hideInput(after outcome: ComposerOutcome)
}

/// The one window Ask writes in, so the box is never a second window beside a
/// conversation: the agent's own window while there's an agent conversation, else the
/// answer window while it shows a chat, else the Ask window. With a host's window up,
/// the box opens right where it is; with the agent's tucked away, that window comes back
/// at home, centered at the bottom, where the Ask window sits.
@MainActor
final class AskWindows: ComposerSurface {
    var onSend: (() -> Void)? {
        didSet { ask.onSend = onSend }
    }
    var onCancel: (() -> Void)? {
        didSet { ask.onCancel = onCancel }
    }

    private let ask: ComposerSurface
    /// In the order they're tried: the agent's window first.
    private let hosts: [BoxHost]
    /// The window the box is in, when it isn't Ask's own.
    private var host: BoxHost?

    var model: ComposerModel { ask.model }

    /// - Parameter answer: the answer window, where a chat carries on.
    init(ask: ComposerSurface, agent: BoxHost, answer: BoxHost? = nil) {
        self.ask = ask
        hosts = [agent] + [answer].compactMap { $0 }
        for host in hosts {
            host.onInputSend = { [weak self] in self?.onSend?() }
            host.onInputCancel = { [weak self] in self?.onCancel?() }
        }
    }

    func show(on screen: NSScreen?) {
        guard let host = hosts.first(where: { $0.hasConversation }) else {
            self.host = nil
            return ask.show(on: screen)
        }
        ask.hide()
        self.host = host
        host.showInput(model, on: screen, inPlace: host.isVisible)
    }

    func hide() {
        finish(.cancelled)
    }

    func finish(_ outcome: ComposerOutcome) {
        if let host {
            host.hideInput(after: outcome)
        } else {
            ask.finish(outcome)
        }
        host = nil
    }

    func updateLevel(_ level: Float) {
        guard host != nil else { return ask.updateLevel(level) }
        model.level = model.level * 0.6 + level * 0.4
    }

    func takeKeyboard() {
        if host == nil { ask.takeKeyboard() }
    }
}
