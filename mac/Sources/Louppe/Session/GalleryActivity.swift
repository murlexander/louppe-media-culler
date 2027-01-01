import Combine
import CoreGraphics

/// Gallery-only status that changes several times per step. Only the toolbar
/// spinner and the zoom pill read it, so it publishes here instead of
/// redrawing every `SessionStore` observer.
@MainActor
final class GalleryActivity: ObservableObject {
    /// Big-photo decodes in flight. A count, so overlapping loads during fast
    /// navigation can't blank the toolbar's spinner early.
    @Published var fullImageLoads = 0
    @Published private(set) var photoRepresentation: PhotoRepresentation = .preview
    private(set) var photoRepresentationRevision: PhotoContentRevision?
    @Published private(set) var fittedPhotoZoomScale: CGFloat?
    private(set) var fittedPhotoZoomRevision: PhotoContentRevision?
    private(set) var fittedPhotoZoomMode: ZoomMode?
    /// The RAW photo that shows its camera preview after Use Preview.
    var previewFallbackRevision: PhotoContentRevision?

    func setPhotoRepresentation(_ representation: PhotoRepresentation, revision: PhotoContentRevision) {
        let changed = photoRepresentationRevision != revision || photoRepresentation != representation
        photoRepresentationRevision = revision
        if changed { photoRepresentation = representation }
    }

    func setFittedPhotoZoomScale(_ scale: CGFloat, revision: PhotoContentRevision, mode: ZoomMode) {
        if fittedPhotoZoomRevision == revision,
           fittedPhotoZoomMode == mode,
           let fittedPhotoZoomScale,
           abs(fittedPhotoZoomScale - scale) < 0.001 { return }
        fittedPhotoZoomRevision = revision
        fittedPhotoZoomMode = mode
        fittedPhotoZoomScale = scale
    }
}

/// Quality-cue evidence changes publish here, not on `SessionStore`: the
/// background walk measures every photo, and only cue icons, Info's cue rows
/// and Filter's coverage line read the results. Observers read the evidence
/// from the store. Cue filter visibility still publishes through the store.
@MainActor
final class QualityCuePublication: ObservableObject {}
