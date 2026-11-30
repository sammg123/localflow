import AppKit
import SwiftUI

/// Whether an answer's newest words are kept in view as they arrive: yes, until the
/// reader scrolls away from the end to read something earlier, and again once they
/// scroll back to it.
struct OutputFollow: Equatable {
    /// Closer to the end than this counts as at the end.
    static let endSlack: CGFloat = 24

    private(set) var follows = true

    /// The reader scrolled (words arriving never count). `toEnd` is how much is still
    /// below what shows.
    mutating func readerScrolled(toEnd: CGFloat) {
        follows = toEnd <= Self.endSlack
    }

    /// A new question went up: its answer is followed from the start.
    mutating func restart() {
        follows = true
    }
}

/// Keeps a scroll view at the end of what's in it while the answer is being followed.
/// It works on the scroll view itself: the system says when a scroll is the reader's
/// (a swipe, the wheel, the scroller), which is the one thing that stops the following,
/// and moving the view there directly is immediate, with nothing to animate or restart.
@MainActor
final class ScrollFollower {
    /// Moves smaller than this are the view settling.
    private static let settle: CGFloat = 0.5

    private(set) var follow = OutputFollow()
    private weak var scrollView: NSScrollView?
    private weak var document: NSView?
    private var observers: [NSObjectProtocol] = []
    private var readerIsScrolling = false
    /// The follower itself is moving the view.
    private var isShowingEnd = false
    private var lastOffset: CGFloat = 0

    /// How much is still below what shows.
    var toEnd: CGFloat {
        guard let scrollView, let document = scrollView.documentView else { return 0 }
        let showing = scrollView.documentVisibleRect
        return document.isFlipped ? document.frame.height - showing.maxY : showing.minY - document.frame.minY
    }

    /// How far down it's scrolled.
    private var offset: CGFloat {
        guard let scrollView, let document = scrollView.documentView else { return 0 }
        let showing = scrollView.documentVisibleRect
        return document.isFlipped ? showing.minY : document.frame.maxY - showing.maxY
    }

    func attach(to scrollView: NSScrollView) {
        // The same view with the same thing in it: already watching.
        guard scrollView !== self.scrollView || scrollView.documentView !== document else { return }
        detach()
        self.scrollView = scrollView
        document = scrollView.documentView
        let center = NotificationCenter.default
        scrollView.documentView?.postsFrameChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        scrollView.contentView.postsBoundsChangedNotifications = true
        func watch(_ name: Notification.Name, _ object: Any?, _ handle: @escaping @MainActor (ScrollFollower) -> Void) {
            guard let object else { return }
            observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if let self { handle(self) }
                }
            })
        }
        // More words (the document grew) or a different window height (the part that shows did).
        watch(NSView.frameDidChangeNotification, scrollView.documentView) { $0.contentChanged() }
        watch(NSView.frameDidChangeNotification, scrollView.contentView) { $0.contentChanged() }
        // The reader, by a swipe or the scroller: the system says so.
        watch(NSScrollView.willStartLiveScrollNotification, scrollView) { $0.readerIsScrolling = true }
        watch(NSScrollView.didLiveScrollNotification, scrollView) { $0.readerScrolled() }
        watch(NSScrollView.didEndLiveScrollNotification, scrollView) {
            $0.readerIsScrolling = false
            $0.readerScrolled()
        }
        // The reader, by a clicking mouse wheel or the keyboard, which the system doesn't
        // announce: the view moved and it wasn't moved from here.
        watch(NSView.boundsDidChangeNotification, scrollView.contentView) { $0.viewMoved() }
        // Something new to show is followed from its end, wherever the old one was left.
        follow.restart()
        lastOffset = offset
        contentChanged()
    }

    func detach() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        scrollView = nil
        document = nil
        readerIsScrolling = false
    }

    /// A new question: followed from its first word, wherever the reader had got to.
    func restart() {
        follow.restart()
        showEnd()
    }

    /// Words arrived or the window changed size. Never while the reader's finger is on it.
    func contentChanged() {
        if follow.follows, !readerIsScrolling { showEnd() }
    }

    private func readerScrolled() {
        follow.readerScrolled(toEnd: toEnd)
        lastOffset = offset
    }

    /// The view moved without a swipe. Moved up, it's the reader leaving the end; while
    /// they're away from it, any move may be them coming back.
    private func viewMoved() {
        guard !isShowingEnd, !readerIsScrolling else { return }
        let now = offset
        if now < lastOffset - Self.settle || !follow.follows { follow.readerScrolled(toEnd: toEnd) }
        lastOffset = now
    }

    private func showEnd() {
        guard let scrollView, let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let overflow = max(document.frame.height - clip.bounds.height, 0)
        let y = document.isFlipped ? overflow : document.frame.minY
        guard abs(clip.bounds.minY - y) > Self.settle else { return }
        isShowingEnd = true
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scrollView.reflectScrolledClipView(clip)
        isShowingEnd = false
        lastOffset = offset
    }
}

/// Sits behind what scrolls, to find the scroll view it's in.
private struct ScrollFinder: NSViewRepresentable {
    let follower: ScrollFollower

    final class Probe: NSView {
        var follower: ScrollFollower?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                follower?.detach()
            } else if let enclosingScrollView {
                follower?.attach(to: enclosingScrollView)
            }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.follower = follower
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) {
        probe.follower = follower
        if let enclosing = probe.enclosingScrollView { follower.attach(to: enclosing) }
    }
}

/// A scroll view that stays at the end of what's in it while `words` grow, the way a
/// chat does, and goes back to the end whenever `restart` changes (a new question).
struct FollowingScroll<Restart: Equatable, Content: View>: View {
    /// Changes with every word.
    var words: String
    var restart: Restart
    @ViewBuilder var content: Content

    @State private var follower = ScrollFollower()

    var body: some View {
        ScrollView {
            content.background(ScrollFinder(follower: follower).accessibilityHidden(true))
        }
        .onChange(of: restart) { follower.restart() }
        .onChange(of: words) { follower.contentChanged() }
    }
}
