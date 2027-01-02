import AVKit
import SwiftUI

/// The player layer is only as large as the fitted movie, so AVFoundation never
/// draws black bars over the photo area's gray.
struct GalleryVideoSurface: NSViewRepresentable {
    let player: AVPlayer
    let presentationSize: CGSize
    let presentation: GalleryVideoPresentationController

    func makeNSView(context: Context) -> GalleryVideoSurfaceView {
        let view = GalleryVideoSurfaceView()
        view.configure(player: player, presentationSize: presentationSize)
        presentation.attach(to: view.playerLayer)
        return view
    }

    func updateNSView(_ view: GalleryVideoSurfaceView, context: Context) {
        view.configure(player: player, presentationSize: presentationSize)
        presentation.attach(to: view.playerLayer)
    }
}

final class GalleryVideoSurfaceView: NSView {
    let playerLayer = AVPlayerLayer()
    private(set) var presentationSize = CGSize(width: 16, height: 9)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        prepareLayers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        prepareLayers()
    }

    func configure(player: AVPlayer, presentationSize: CGSize) {
        if playerLayer.player !== player { playerLayer.player = player }
        self.presentationSize = presentationSize
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = Self.aspectFitRect(presentationSize, in: bounds)
        CATransaction.commit()
    }

    private func prepareLayers() {
        wantsLayer = true
        // Clear: an NSColor turned into a CGColor here can lose dark mode.
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = true
        playerLayer.videoGravity = .resizeAspectFill
        playerLayer.backgroundColor = NSColor.clear.cgColor
        layer?.addSublayer(playerLayer)
    }

    static func aspectFitRect(_ size: CGSize, in bounds: CGRect) -> CGRect {
        guard size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0,
              bounds.width > 0, bounds.height > 0 else { return bounds }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(
            x: bounds.midX - fitted.width / 2,
            y: bounds.midY - fitted.height / 2,
            width: fitted.width,
            height: fitted.height
        )
    }
}

@MainActor
final class GalleryVideoPresentationController: NSObject, ObservableObject,
    @preconcurrency AVPictureInPictureControllerDelegate {
    @Published private(set) var isPictureInPictureActive = false
    private var pictureInPictureController: AVPictureInPictureController?
    private weak var attachedLayer: AVPlayerLayer?

    var pictureInPictureSupported: Bool {
        AVPictureInPictureController.isPictureInPictureSupported()
    }

    func attach(to playerLayer: AVPlayerLayer) {
        guard attachedLayer !== playerLayer else { return }
        attachedLayer = playerLayer
        pictureInPictureController = pictureInPictureSupported
            ? AVPictureInPictureController(playerLayer: playerLayer)
            : nil
        pictureInPictureController?.delegate = self
    }

    func togglePictureInPicture() {
        guard let controller = pictureInPictureController else { return }
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        } else if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
        }
    }

    func toggleFullScreen() {
        NSApp.keyWindow?.toggleFullScreen(nil)
    }

    func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        isPictureInPictureActive = true
    }

    func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        isPictureInPictureActive = false
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: any Error
    ) {
        isPictureInPictureActive = false
    }
}
