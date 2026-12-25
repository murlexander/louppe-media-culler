import SwiftUI
import UIKit

/// One zoom for every pane, so two shots can be judged on the same detail.
@MainActor final class SharedZoom {
    /// Zoom as a multiple of "fits the pane", and the middle of the view as a part of the photo.
    private(set) var scale: CGFloat = 1
    private(set) var center = CGPoint(x: 0.5, y: 0.5)
    private var panes: [ObjectIdentifier: () -> Void] = [:]

    func join(_ pane: AnyObject, follow: @escaping () -> Void) { panes[ObjectIdentifier(pane)] = follow }
    func leave(_ pane: AnyObject) { panes[ObjectIdentifier(pane)] = nil }

    /// Without a pane, every pane follows.
    func set(scale: CGFloat, center: CGPoint, from pane: AnyObject? = nil) {
        (self.scale, self.center) = (scale, center)
        let source = pane.map { ObjectIdentifier($0) }
        for (id, follow) in panes where id != source { follow() }
    }

    func reset() { set(scale: 1, center: CGPoint(x: 0.5, y: 0.5)) }
}

/// A photo that zooms. Changing the photo keeps the zoom, which is what makes flipping between
/// near-identical shots useful.
struct ZoomPane: UIViewRepresentable {
    let photo: Photo
    let zoom: SharedZoom
    /// Drags that are not panning a zoomed photo.
    var drag: (UIPanGestureRecognizer) -> Void = { _ in }
    /// The side that was tapped: -1 left, 1 right, 0 the middle or anywhere when sides do not count.
    var tap: (Int) -> Void = { _ in }
    /// Taps on the left and right of the photo act at once, and only the middle zooms on a double tap.
    var hasSides = false
    /// For VoiceOver: the mark of the photo, and what can be done with it.
    var mark: Decision?
    var actions: [(name: String, run: () -> Void)] = []

    func makeUIView(context: Context) -> PaneView { PaneView(zoom: zoom) }

    func updateUIView(_ view: PaneView, context: Context) {
        view.drag = drag
        view.tap = tap
        view.hasSides = hasSides
        view.accessibilityValue = mark.name
        view.actions = actions
        view.show(photo)
    }

    static func dismantleUIView(_ view: PaneView, coordinator: ()) { view.end() }
}

final class PaneView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    var drag: (UIPanGestureRecognizer) -> Void = { _ in }
    var tap: (Int) -> Void = { _ in }
    var hasSides = false
    var actions: [(name: String, run: () -> Void)] = []

    private let zoom: SharedZoom
    private let scroll = UIScrollView()
    private let picture = UIImageView()
    private let pan = UIPanGestureRecognizer()
    private let double = UITapGestureRecognizer()
    private let single = UITapGestureRecognizer()
    /// A tap on a side, which never waits for a second one.
    private let quick = UITapGestureRecognizer()
    private var photo: Photo?
    private var asksOriginal = false
    private var hasOriginal = false
    /// What is being read for the photo in view. It stops when another photo takes its place.
    private var preview: ImageLoader.Request?
    /// Where the finger of the present drag came down.
    private(set) var touchDown = CGPoint.zero
    private var original: ImageLoader.Request?
    private var following = false
    private var laidOut = CGSize.zero

    init(zoom: SharedZoom) {
        self.zoom = zoom
        super.init(frame: .zero)
        clipsToBounds = true
        scroll.delegate = self
        scroll.maximumZoomScale = 8
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.decelerationRate = .fast
        picture.contentMode = .scaleToFill
        picture.layer.minificationFilter = .trilinear
        scroll.addSubview(picture)
        addSubview(scroll)

        pan.addTarget(self, action: #selector(panned))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        double.addTarget(self, action: #selector(doubleTapped))
        double.numberOfTapsRequired = 2
        single.addTarget(self, action: #selector(singleTapped))
        single.require(toFail: double)
        quick.addTarget(self, action: #selector(sideTapped))
        for tap in [double, single, quick] {
            tap.delegate = self
            addGestureRecognizer(tap)
        }
        zoom.join(self) { [weak self] in self?.follow() }
        isAccessibilityElement = true
        accessibilityTraits = .image
        accessibilityIdentifier = "pane"
    }

    required init?(coder: NSCoder) { fatalError() }

    func end() {
        zoom.leave(self)
        stopReading()
    }

    private func stopReading() {
        ImageLoader.shared.cancel(preview)
        ImageLoader.shared.cancel(original)
        (preview, original) = (nil, nil)
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get { actions.map { action in UIAccessibilityCustomAction(name: action.name) { _ in action.run(); return true } } }
        set {}
    }

    func show(_ photo: Photo) {
        guard photo != self.photo else { return }
        // A photo flicked past is no longer worth a place in the line for the card.
        stopReading()
        self.photo = photo
        (asksOriginal, hasOriginal) = (false, false)
        accessibilityLabel = "Photo, \(photo.when(.dateTime.day().month(.wide).hour().minute().second()))"
        // The best copy at hand shows at once: never the photo before, and no blank where a tile is known.
        let ready = ImageLoader.shared.ready(photo.id), isSharp = ImageLoader.shared.hasPreview(photo.id)
        picture.image = ready
        #if DEBUG
        FlickClock.showed(photo.id, isSharp ? "preview" : ready == nil ? "blank" : "tile")
        #endif
        if !isSharp {
            preview = ImageLoader.shared.load(photo.id, .preview) { [weak self] image in
                guard let self, self.photo == photo, !self.hasOriginal else { return }
                self.picture.image = image
                #if DEBUG
                if ImageLoader.shared.hasPreview(photo.id) { FlickClock.sharpened(photo.id) }
                #endif
            }
        }
        laidOut = .zero
        setNeedsLayout()
        layoutIfNeeded()
        sharpen()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOut, bounds.width > 0, bounds.height > 0, let photo else { return }
        laidOut = bounds.size
        following = true
        scroll.zoomScale = 1
        scroll.frame = bounds
        let ratio = photo.aspectRatio
        let fitted = bounds.width / bounds.height > ratio
            ? CGSize(width: bounds.height * ratio, height: bounds.height) : CGSize(width: bounds.width, height: bounds.width / ratio)
        picture.frame = CGRect(origin: .zero, size: fitted)
        scroll.contentSize = fitted
        following = false
        follow()
    }

    /// Takes the shared zoom.
    private func follow() {
        guard laidOut != .zero else { return }
        following = true
        scroll.zoomScale = zoom.scale
        centerPicture()
        let size = scroll.contentSize
        let wanted = CGPoint(x: zoom.center.x * size.width - bounds.width / 2, y: zoom.center.y * size.height - bounds.height / 2)
        let inset = scroll.contentInset
        scroll.contentOffset = CGPoint(
            x: max(-inset.left, min(wanted.x, max(-inset.left, size.width - bounds.width + inset.right))),
            y: max(-inset.top, min(wanted.y, max(-inset.top, size.height - bounds.height + inset.bottom))))
        following = false
        sharpen()
    }

    private func centerPicture() {
        let size = scroll.contentSize
        let x = max(0, (bounds.width - size.width) / 2), y = max(0, (bounds.height - size.height) / 2)
        scroll.contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    private func share() {
        guard !following, laidOut != .zero else { return }
        let size = scroll.contentSize
        guard size.width > 0, size.height > 0 else { return }
        zoom.set(scale: scroll.zoomScale, center: CGPoint(x: (scroll.contentOffset.x + bounds.width / 2) / size.width,
                                                          y: (scroll.contentOffset.y + bounds.height / 2) / size.height), from: self)
    }

    /// The original is decoded only once someone zooms in.
    private func sharpen() {
        guard let photo, !asksOriginal, zoom.scale > 1.3 else { return }
        asksOriginal = true
        original = ImageLoader.shared.load(photo.id, .original) { [weak self] image in
            guard let self, self.photo == photo else { return }
            // From here on the preview, if it comes later, must not take its place.
            self.hasOriginal = true
            self.picture.image = image
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerPicture(); share() }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { share() }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) { sharpen() }

    /// A second finger makes it a pinch. The stroke of the first ends without a mark.
    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        pan.isEnabled = false
        pan.isEnabled = true
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        gestureRecognizer !== pan || scroll.zoomScale < 1.05
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // A drag is known only some points after it began. A stroke counts from where the finger came down.
        guard gestureRecognizer !== pan else { touchDown = touch.location(in: self); return true }
        guard hasSides else { return gestureRecognizer !== quick }
        let isMiddle = abs(touch.location(in: self).x / max(bounds.width, 1) - 0.5) < 0.15
        return gestureRecognizer === quick ? !isMiddle : isMiddle
    }

    @objc private func panned() { drag(pan) }
    @objc private func singleTapped() { tap(0) }
    @objc private func sideTapped() { tap(quick.location(in: self).x < bounds.midX ? -1 : 1) }

    /// Moves every pane in one animation. The scroll view's own animated zoom reports positions
    /// on the way that the other pane would take over.
    @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
        let size = picture.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let point = tap.location(in: picture)
        let isZoomed = zoom.scale > 1.05
        let center = isZoomed ? CGPoint(x: 0.5, y: 0.5)
            : CGPoint(x: max(0, min(1, point.x / size.width)), y: max(0, min(1, point.y / size.height)))
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.28, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.zoom.set(scale: isZoomed ? 1 : 3, center: center)
        }
    }
}
