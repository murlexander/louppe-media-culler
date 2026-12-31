import SwiftUI
import UIKit

/// Two fingers on a trackpad and the wheel of a mouse turn the wheel under the photo. Neither marks or closes anything.
/// The trackpad moves a scroll view that nobody sees, so that it runs on and stops as everything on an iPad does.
@MainActor final class ScrollTouch: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    /// Whether it may begin now, on the strip or elsewhere.
    var mayTurn: (_ onStrip: Bool) -> Bool = { _ in false }
    /// The photo in view, and how many there are.
    var stand: () -> (place: Int, count: Int) = { (0, 1) }
    /// The wheel stands here now, with fractions between two photos.
    var turned: (Double) -> Void = { _ in }
    /// It came to the first or the last photo and would go on: -1 or 1. Once in a scroll.
    var bumped: (Int) -> Void = { _ in }
    var rested: () -> Void = {}
    /// A notch of the wheel of a mouse: one photo on or back.
    var stepped: (Int) -> Void = { _ in }

    /// The fingers have left the trackpad, and it still runs.
    private(set) var isRunningOn = false
    private var isTurning = false
    private var place = 0.0
    /// Which way this scroll goes, once that is clear. The other way is left alone.
    private var isUpright: Bool?
    private var last = CGPoint.zero
    private var saidEnd = false
    private var notch = ContinuousClock.now

    fileprivate let scroll = ScrollView()
    fileprivate let notches = UIPanGestureRecognizer()
    /// The scroll view has room in every direction. Where the photos end is known here alone, so that turning round at
    /// an end goes back at once.
    private static let room: CGFloat = 1_000_000
    private static let middle = CGPoint(x: room / 2, y: room / 2)

    override init() {
        super.init()
        scroll.delegate = self
        scroll.contentSize = CGSize(width: Self.room, height: Self.room)
        scroll.contentOffset = Self.middle
        scroll.scrollsToTop = false
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.isUserInteractionEnabled = false
        scroll.accessibilityElementsHidden = true
        scroll.mayBegin = { [weak self] in self?.mayBegin($0) == true }
        // Fingers on the screen, and a click that drags, are for ThumbTouch.
        scroll.panGestureRecognizer.allowedTouchTypes = []
        scroll.panGestureRecognizer.allowedScrollTypesMask = .continuous
        notches.allowedTouchTypes = []
        notches.allowedScrollTypesMask = .discrete
        notches.delegate = self
        notches.addTarget(self, action: #selector(notched))
    }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool { mayBegin(gesture) }

    private func mayBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let host = gesture.view else { return false }
        let strip = Self.strip(in: host)
        return mayTurn(strip?.bounds.contains(gesture.location(in: strip)) == true)
    }

    /// By its place in the window. A pointer without a finger finds only the view around it all.
    private static func strip(in view: UIView) -> UIView? {
        if (view as? any Ground)?.place == .strip { return view }
        return view.subviews.lazy.compactMap { strip(in: $0) }.first
    }

    /// Ends the scroll where it is, also while the fingers are still on the trackpad. Says whether there was one.
    @discardableResult
    func halt() -> Bool {
        guard isTurning else { return false }
        (isTurning, isRunningOn) = (false, false)
        scroll.panGestureRecognizer.isEnabled = false
        scroll.panGestureRecognizer.isEnabled = true
        scroll.setContentOffset(scroll.contentOffset, animated: false)
        return true
    }

    // MARK: The trackpad

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        (isTurning, isRunningOn, saidEnd, isUpright) = (true, false, false, nil)
        (place, last) = (Double(stand().place), scrollView.contentOffset)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard isTurning else { return }
        let now = scrollView.contentOffset, way = CGSize(width: now.x - last.x, height: now.y - last.y)
        if isUpright == nil {
            guard max(abs(way.width), abs(way.height)) > 3 else { return }
            isUpright = abs(way.height) > abs(way.width)
        }
        last = now
        let end = Double(stand().count - 1), aim = place + Double(isUpright == true ? way.height : way.width) / FlowTouch.pitch
        place = max(0, min(end, aim))
        turned(place)
        guard aim != place else { return }
        if !saidEnd {
            saidEnd = true
            bumped(aim > place ? 1 : -1)
        }
        // The photo stands still, so the next key or tap is about it. Fingers on the trackpad can still turn round.
        if isRunningOn, halt() { rested() }
    }

    /// It comes to rest at a photo. With Reduce Motion that is the nearest one.
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset target: UnsafeMutablePointer<CGPoint>) {
        guard isTurning else { return }
        let now = scrollView.contentOffset, isUpright = isUpright == true
        let way = UIAccessibility.isReduceMotionEnabled ? 0 : isUpright ? target.pointee.y - now.y : target.pointee.x - now.x
        let left = ((place + Double(way) / FlowTouch.pitch).rounded() - place) * FlowTouch.pitch
        target.pointee = isUpright ? CGPoint(x: now.x, y: now.y + left) : CGPoint(x: now.x + left, y: now.y)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if decelerate, isTurning { isRunningOn = true } else { rest() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { rest() }

    private func rest() {
        let wasTurning = isTurning
        (isTurning, isRunningOn) = (false, false)
        scroll.contentOffset = Self.middle
        if wasTurning { rested() }
    }

    // MARK: The mouse

    /// The system tells of a notch by points, more of them the faster the wheel turns, so only the way counts.
    @objc private func notched(_ pan: UIPanGestureRecognizer) {
        let way = pan.translation(in: pan.view)
        guard way != .zero else { return }
        pan.setTranslation(.zero, in: pan.view)
        // Two reports this close together are one notch, or a wheel that spins freely.
        guard .now - notch > .milliseconds(25) else { return }
        notch = .now
        stepped((abs(way.y) > abs(way.x) ? way.y : way.x) < 0 ? 1 : -1)
    }
}

/// Its recognizer sits on the whole screen, and asks before it begins.
fileprivate final class ScrollView: UIScrollView {
    var mayBegin: (UIGestureRecognizer) -> Bool = { _ in true }

    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        gesture === panGestureRecognizer ? mayBegin(gesture) : super.gestureRecognizerShouldBegin(gesture)
    }
}

/// Lets `ScrollTouch` hear every scroll over the screen it is part of, and none over a sheet or a menu that lies on it.
struct ScrollWatching: UIViewRepresentable {
    let touch: ScrollTouch

    func makeUIView(context: Context) -> WatchView { WatchView(touch: touch) }
    func updateUIView(_ view: WatchView, context: Context) {}

    final class WatchView: UIView {
        private let touch: ScrollTouch
        private var recognizers: [UIGestureRecognizer] { [touch.scroll.panGestureRecognizer, touch.notches] }

        init(touch: ScrollTouch) {
            self.touch = touch
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            addSubview(touch.scroll)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            touch.scroll.frame = bounds
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            for one in recognizers { one.view?.removeGestureRecognizer(one) }
            guard window != nil else { return }
            var next: UIResponder? = self
            while let one = next, !(one is UIViewController) { next = one.next }
            guard let screen = (next as? UIViewController)?.view else { return }
            for one in recognizers { screen.addGestureRecognizer(one) }
        }
    }
}
