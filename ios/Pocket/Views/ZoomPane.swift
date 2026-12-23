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
    var tap: () -> Void = {}
    var inCloud: (Bool) -> Void = { _ in }

    func makeUIView(context: Context) -> PaneView { PaneView(zoom: zoom) }

    func updateUIView(_ view: PaneView, context: Context) {
        view.drag = drag
        view.tap = tap
        view.inCloud = inCloud
        view.show(photo)
    }

    static func dismantleUIView(_ view: PaneView, coordinator: ()) { view.end() }
}

final class PaneView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    var drag: (UIPanGestureRecognizer) -> Void = { _ in }
    var tap: () -> Void = {}
    var inCloud: (Bool) -> Void = { _ in }

    private let zoom: SharedZoom
    private let scroll = UIScrollView()
    private let picture = UIImageView()
    private let pan = UIPanGestureRecognizer()
    private var photo: Photo?
    private var hasOriginal = false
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
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        double.numberOfTapsRequired = 2
        addGestureRecognizer(double)
        let single = UITapGestureRecognizer(target: self, action: #selector(singleTapped))
        single.require(toFail: double)
        addGestureRecognizer(single)
        zoom.join(self) { [weak self] in self?.follow() }
        isAccessibilityElement = true
        accessibilityTraits = .image
        accessibilityIdentifier = "pane"
    }

    required init?(coder: NSCoder) { fatalError() }

    func end() { zoom.leave(self) }

    func show(_ photo: Photo) {
        guard photo != self.photo else { return }
        self.photo = photo
        hasOriginal = false
        accessibilityLabel = "Photo, \(photo.date.formatted(.dateTime.day().month(.wide).hour().minute().second()))"
        picture.image = ImageLoader.shared.ready(photo.id)
        inCloud(false)
        ImageLoader.shared.load(photo.id, .preview) { [weak self] image in
            if let self, self.photo == photo, !self.hasOriginal { self.picture.image = image }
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
        guard let photo, !hasOriginal, zoom.scale > 1.3 else { return }
        hasOriginal = true
        ImageLoader.shared.load(photo.id, .original, missing: { [weak self] in
            if self?.photo == photo { self?.inCloud(true) }
        }) { [weak self] image in
            if self?.photo == photo { self?.picture.image = image }
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerPicture(); share() }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { share() }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) { sharpen() }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        gestureRecognizer !== pan || scroll.zoomScale < 1.05
    }

    @objc private func panned() { drag(pan) }
    @objc private func singleTapped() { tap() }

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
