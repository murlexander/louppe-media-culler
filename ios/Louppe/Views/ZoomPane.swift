import AVFoundation
import SwiftUI
import UIKit

/// One zoom for every pane, so two shots can be judged on the same detail.
@MainActor final class SharedZoom {
    /// Zoom as a multiple of "fits the pane", and the middle of the view as a part of the photo.
    private(set) var scale: CGFloat = 1
    private(set) var center = CGPoint(x: 0.5, y: 0.5)
    /// Zoomed in at all, so that one finger moves the photo about.
    private(set) var isIn = false
    /// Zoomed in far enough to judge sharpness. It ends only when he is all the way out again,
    /// so that a pinch around the border does not read the large pictures over and over.
    private(set) var isClose = false
    /// The app is out of sight, where the large pictures only take memory.
    var isAway = false { didSet { if isAway != oldValue { for pane in panes.values { pane.sharpen() } } } }
    /// Whether the panes show the large pictures now.
    var showsSharp: Bool { isClose && !isAway }
    /// Tells the viewer that one of the two changed.
    var changed: () -> Void = {}
    private var panes: [ObjectIdentifier: (follow: () -> Void, sharpen: () -> Void)] = [:]

    func join(_ pane: AnyObject, follow: @escaping () -> Void, sharpen: @escaping () -> Void) { panes[ObjectIdentifier(pane)] = (follow, sharpen) }
    func leave(_ pane: AnyObject) { panes[ObjectIdentifier(pane)] = nil }

    /// Without a pane, every pane follows.
    func set(scale: CGFloat, center: CGPoint, from pane: AnyObject? = nil) {
        (self.scale, self.center) = (scale, center)
        let source = pane.map { ObjectIdentifier($0) }
        for (id, pane) in panes where id != source { pane.follow() }
        let isIn = scale > 1.05, isClose = scale > 1.3 || (self.isClose && isIn)
        guard isIn != self.isIn || isClose != self.isClose else { return }
        (self.isIn, self.isClose) = (isIn, isClose)
        for pane in panes.values { pane.sharpen() }
        changed()
    }

    func reset() { set(scale: 1, center: CGPoint(x: 0.5, y: 0.5)) }
}

/// A photo that zooms. Changing the photo keeps the zoom, which is what makes flipping between
/// near-identical shots useful.
struct ZoomPane: UIViewRepresentable {
    let photo: Photo
    /// Counts up when the photo was edited, or its card came back: the picture is read again.
    var edits = 0
    /// Of the video in view, once it is opened.
    var player: AVPlayer?
    let zoom: SharedZoom
    /// Which of two photos at once this is.
    var index = 0
    var tap: () -> Void = {}
    /// Whether two fingers may zoom now, and word that they do.
    var mayPinch: () -> Bool = { true }
    var pinched: () -> Void = {}
    /// For VoiceOver: the mark of the photo, and what can be done with it.
    var mark: Decision?
    var actions: [(name: String, run: () -> Void)] = []

    func makeUIView(context: Context) -> PaneView { PaneView(zoom: zoom) }

    func updateUIView(_ view: PaneView, context: Context) {
        view.pane = index
        view.tap = tap
        view.scroll.mayPinch = mayPinch
        view.pinched = pinched
        view.accessibilityValue = mark.name
        view.actions = actions
        view.show(photo, edits: edits)
        view.player = player
    }

    static func dismantleUIView(_ view: PaneView, coordinator: ()) { view.end() }
}

/// A hand that rests on the photo while a thumb goes through the photos is not half of a pinch.
final class PhotoScroll: UIScrollView {
    var mayPinch: () -> Bool = { true }

    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        gesture === pinchGestureRecognizer && !mayPinch() ? false : super.gestureRecognizerShouldBegin(gesture)
    }
}

final class PaneView: UIView, UIScrollViewDelegate, Ground {
    let place = FlowTouch.Place.photo
    var pane: Int?
    var tap: () -> Void = {}
    var pinched: () -> Void = {}
    var actions: [(name: String, run: () -> Void)] = []

    private let zoom: SharedZoom
    let scroll = PhotoScroll()
    private let picture = UIImageView()
    private let double = UITapGestureRecognizer()
    private let single = UITapGestureRecognizer()
    private var photo: Photo?
    private var edits = 0
    /// The picture in view is the large one that is kept while he looks closely.
    private var isSharp = false
    private var awaitsSharp = false
    /// What is being read for the photo in view. It stops when another photo takes its place.
    private var preview: ImageLoader.Request?
    private var following = false
    private var laidOut = CGSize.zero
    /// The moving picture lies on the still one, which shows until the first frame is there, and zooms with it.
    private var film: AVPlayerLayer?
    var player: AVPlayer? {
        didSet {
            guard player !== oldValue else { return }
            film?.removeFromSuperlayer()
            film?.player = nil
            film = player.map { AVPlayerLayer(player: $0) }
            guard let film else { return }
            film.frame = picture.bounds
            picture.layer.addSublayer(film)
        }
    }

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

        double.addTarget(self, action: #selector(doubleTapped))
        double.numberOfTapsRequired = 2
        single.addTarget(self, action: #selector(singleTapped))
        single.require(toFail: double)
        addGestureRecognizer(double)
        addGestureRecognizer(single)
        zoom.join(self, follow: { [weak self] in self?.follow() }, sharpen: { [weak self] in self?.sharpen() })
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
        preview = nil
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get { actions.map { action in UIAccessibilityCustomAction(name: action.name) { _ in action.run(); return true } } }
        set {}
    }

    func show(_ photo: Photo, edits: Int) {
        guard photo != self.photo || edits != self.edits else { return }
        // The pane lets go of the photo flicked past. The viewer still reads it as a neighbour,
        // so a slow card does not begin again when he comes back to it.
        stopReading()
        (self.photo, self.edits) = (photo, edits)
        (isSharp, awaitsSharp) = (false, false)
        accessibilityLabel = "\(photo.isVideo ? "Video" : "Photo"), \(photo.when(.dateTime.day().month(.wide).hour().minute().second()))"
        // The best copy at hand shows at once: never the photo before, and no blank where a tile is known.
        let sharp = zoom.showsSharp ? ImageLoader.shared.sharpPicture(photo.id) : nil
        let ready = sharp ?? ImageLoader.shared.ready(photo.id), hasPreview = ImageLoader.shared.hasPreview(photo.id)
        picture.image = ready
        isSharp = sharp != nil
        #if DEBUG
        FlickClock.showed(photo.id, sharp != nil ? "zoomed" : hasPreview ? "preview" : ready == nil ? "blank" : "tile")
        #endif
        if sharp == nil, !hasPreview { read(photo) }
        laidOut = .zero
        setNeedsLayout()
        layoutIfNeeded()
        sharpen()
    }

    private func read(_ photo: Photo) {
        preview = ImageLoader.shared.load(photo.id, .preview) { [weak self] image in
            guard let self, self.photo == photo, !self.isSharp else { return }
            self.picture.image = image
            #if DEBUG
            if ImageLoader.shared.hasPreview(photo.id) { FlickClock.sharpened(photo.id) }
            #endif
        }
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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        film?.frame = picture.bounds
        CATransaction.commit()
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

    /// Close up, the large picture takes over as soon as it is at hand: at once for a photo whose
    /// neighbour he was just looking at. It gives way again when he is all the way out.
    private func sharpen() {
        guard let photo else { return }
        guard zoom.showsSharp else {
            awaitsSharp = false
            guard isSharp else { return }
            isSharp = false
            picture.image = ImageLoader.shared.ready(photo.id)
            if !ImageLoader.shared.hasPreview(photo.id) { read(photo) }
            return
        }
        guard !isSharp else { return }
        if let image = ImageLoader.shared.sharpPicture(photo.id) { return take(image, of: photo) }
        guard !awaitsSharp else { return }
        awaitsSharp = true
        ImageLoader.shared.whenSharp(photo.id) { [weak self] image in self?.take(image, of: photo) }
    }

    private func take(_ image: UIImage, of photo: Photo) {
        guard self.photo == photo, zoom.showsSharp, !isSharp else { return }
        // From here on the smaller picture, if it comes later, must not take its place.
        isSharp = true
        picture.image = image
        #if DEBUG
        FlickClock.closeUp(photo.id)
        #endif
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerPicture(); share() }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { share() }

    /// Two fingers zoom. The stroke of the first ends without a mark.
    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) { pinched() }

    /// A zoom too small to see would only keep a slide from closing the viewer or going on.
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        guard !following, zoom.scale > 1, zoom.scale < 1.15 else { return }
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.2, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { self.zoom.reset() }
    }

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
