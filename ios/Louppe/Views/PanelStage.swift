import SwiftUI

/// The filter panel as it grows out of its button and goes back into it.
///
/// Not a popover: after a tap beside it, iOS's own keeps the next tap on the button waiting for more than a second.
/// It lies on the window, over the bars, as the menu of a held photo does, and takes every touch while it is open.
struct PanelStage<Content: View>: UIViewRepresentable {
    let isOpen: Bool
    /// The button it grows out of.
    let button: PanelButton
    /// Nil while it is closed and need not be made.
    let content: Content?
    let close: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIView { UIView() }

    func updateUIView(_ view: UIView, context: Context) {
        let keeper = context.coordinator
        if let content, keeper.panel == nil, let window = view.window { keeper.panel = PanelController(content, at: button, in: window) }
        keeper.panel?.close = close
        if isOpen, let content { keeper.panel?.show(content) } else { keeper.panel?.leave() }
    }

    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        coordinator.panel?.view.removeFromSuperview()
        coordinator.panel = nil
    }

    @MainActor final class Coordinator { var panel: PanelController<Content>? }
}

/// Where the filter button stands, the first one in the bar at the bottom.
@MainActor final class PanelButton {
    weak var grid: UIViewController?
    private var frame: CGRect?

    /// In the window. The round glass reaches beyond the sign in it.
    fileprivate func place(in window: UIView) -> CGRect {
        let screens = sequence(first: grid, next: { $0?.parent }).compactMap(\.self)
        if let sign = screens.lazy.compactMap({ $0.toolbarItems?.first }).first?.frame(in: window), !sign.isEmpty {
            let now = CGRect(x: sign.minX + sign.height / 2 - 24, y: sign.midY - 24, width: 48, height: 48)
            // Under a finger the glass swells a little, and the panel would stand elsewhere each time.
            if let frame, abs(frame.minX - now.minX) < 4, abs(frame.minY - now.minY) < 4 { return frame }
            frame = now
        }
        return frame ?? CGRect(x: 28, y: window.bounds.height - 76, width: 48, height: 48)
    }
}

@MainActor final class PanelController<Content: View>: UIViewController {
    var close: () -> Void = {}
    private var content: Content
    private let host: UIHostingController<Sized>, button: PanelButton
    /// Measures what the panel holds. The one on the screen counts in the safe area of the place where it stood last.
    private let ruler: UIHostingController<Sized>
    private let glass = UIVisualEffectView(), scroll = PanelScroll()
    /// As large as in the bar, where it doesn't grow with the text.
    private let sign = UIImageView(image: UIImage(systemName: "line.3.horizontal.decrease", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular, scale: .large)))
    private var width: CGFloat = 372, height: CGFloat = 0
    private var start = CGRect.zero
    private var isOpen = false, isOpening = false
    /// How often it was opened or closed.
    private var moves = 0
    private var round = 0

    struct Sized: View {
        let content: Content, width: CGFloat, round: Int
        /// New each time it opens, or rows that came since the last time would grow in while the glass does.
        var body: some View { content.frame(width: width).fixedSize().id(round) }
    }

    /// Made before it is needed: SwiftUI takes a while to build it, the first time most of all.
    init(_ content: Content, at button: PanelButton, in window: UIWindow) {
        (self.content, self.button) = (content, button)
        host = UIHostingController(rootView: Sized(content: content, width: 372, round: 0))
        ruler = UIHostingController(rootView: host.rootView)
        super.init(nibName: nil, bundle: nil)
        view.frame = window.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.isHidden = true
        view.accessibilityViewIsModal = true
        window.addSubview(view)
        host.sizingOptions = .preferredContentSize
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        glass.cornerConfiguration = .capsule(maximumRadius: 34)
        glass.clipsToBounds = true
        addChild(host)
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.delaysContentTouches = false
        scroll.addSubview(host.view)
        glass.contentView.addSubview(scroll)
        host.didMove(toParent: self)
        sign.tintColor = .label
        glass.contentView.addSubview(sign)
        view.addSubview(glass)
        start = button.place(in: view)
        fit()
        host.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        host.view.layoutIfNeeded()
    }

    required init?(coder: NSCoder) { fatalError() }

    private var window: CGRect { view.bounds }

    /// As wide as the thumb reaches, and as high as what it holds. It scrolls only where the window has no room for that,
    /// from the bottom, where the thumb is.
    private var place: CGRect {
        let top = view.safeAreaInsets.top + 8, bottom = start.maxY
        let height = min(height, bottom - top)
        return CGRect(x: max(16, view.safeAreaInsets.left, min(start.minX, window.width - 16 - width)), y: bottom - height, width: width, height: height)
    }

    private func fit() {
        width = min(372, window.width - 32)
        host.rootView = Sized(content: content, width: width, round: round)
        ruler.rootView = host.rootView
        height = ruler.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
    }

    /// The glass has this size, and what it holds keeps the size of the open panel, at the corner of the button.
    private func stand(_ frame: CGRect) {
        let size = place.size
        glass.frame = frame
        let isNew = scroll.contentSize != CGSize(width: width, height: height) || scroll.bounds.height != size.height
        scroll.frame = CGRect(x: 0, y: frame.height - size.height, width: size.width, height: size.height)
        if isNew {
            host.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
            scroll.contentSize = host.view.frame.size
            scroll.contentOffset.y = height - size.height
        }
        sign.center = CGPoint(x: 24, y: frame.height - 24)
    }

    /// Opens it with this, or changes what the open one holds.
    func show(_ content: Content) {
        self.content = content
        guard !isOpen else { return host.rootView = Sized(content: content, width: width, round: round) }
        isOpen = true
        (moves, round) = (moves + 1, round + 1)
        let isNew = view.isHidden, isCalm = UIAccessibility.isReduceMotionEnabled
        start = button.place(in: view)
        view.superview?.bringSubviewToFront(view)
        view.isHidden = false
        view.isUserInteractionEnabled = true
        seen = window.size
        fit()
        if isNew {
            stand(isCalm ? place : start)
            (scroll.alpha, sign.alpha) = (0, isCalm ? 0 : 1)
            glass.effect = isCalm ? nil : UIGlassEffect(style: .regular)
        }
        isOpening = true
        scroll.wakes = CACurrentMediaTime() + 0.25
        grow()
        UIView.animate(withDuration: 0.12, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) { (self.scroll.alpha, self.sign.alpha) = (1, 0) }
        UIAccessibility.post(notification: .screenChanged, argument: host.view)
    }

    private func grow() {
        let mine = moves
        UIView.animate(springDuration: 0.3, bounce: 0.12, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.glass.effect = UIGlassEffect(style: .regular)
            self.stand(self.place)
        } completion: { _ in
            if mine == self.moves { self.isOpening = false }
        }
    }

    /// Takes no touch from now on, so that the next one is for the grid or the button.
    func leave() {
        guard isOpen else { return }
        isOpen = false
        moves += 1
        let mine = moves, isCalm = UIAccessibility.isReduceMotionEnabled
        view.isUserInteractionEnabled = false
        UIView.animate(withDuration: 0.12, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) { self.scroll.alpha = 0 }
        // The bar is back by then, and the glass must not lie on it as a second button.
        UIView.animate(withDuration: 0.12, delay: isCalm ? 0 : 0.13, options: [.beginFromCurrentState, .curveEaseOut]) { (self.glass.effect, self.sign.alpha) = (nil, 0) }
        UIView.animate(springDuration: 0.25, bounce: 0, options: .beginFromCurrentState) {
            if !isCalm { self.stand(self.start) }
        } completion: { _ in
            guard mine == self.moves else { return }
            self.view.isHidden = true
            // A question or a sheet that he opened from it has VoiceOver by now.
            if self.view.window?.rootViewController?.presentedViewController == nil { UIAccessibility.post(notification: .screenChanged, argument: nil) }
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if touches.contains(where: { $0.view === view }) { close() }
    }

    override func accessibilityPerformEscape() -> Bool {
        close()
        return true
    }

    /// Its rows come and go frame by frame.
    override func preferredContentSizeDidChange(forChildContentContainer container: any UIContentContainer) {
        super.preferredContentSizeDidChange(forChildContentContainer: container)
        guard isOpen, abs(height - host.preferredContentSize.height) >= 0.5 else { return }
        height = host.preferredContentSize.height
        if isOpening { grow() } else { UIView.performWithoutAnimation { stand(place) } }
    }

    /// The window turned or got another size.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard isOpen, seen != window.size else { seen = window.size; return }
        start.origin.y += window.height - seen.height
        seen = window.size
        fit()
        UIView.performWithoutAnimation { stand(place) }
    }
    private var seen = CGSize.zero
}

/// A choice of the panel stands where the button was, so the second of two quick taps on the button must not choose it.
private final class PanelScroll: UIScrollView {
    var wakes: CFTimeInterval = 0

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit != nil && CACurrentMediaTime() < wakes ? self : hit
    }
}
