import CoreLocation
import Foundation
import Photos

/// Where imported shots go. Tests put something else in between to fail at any moment.
protocol PhotoStore: Sendable {
    /// Adds the files as one photo or video and returns its name. The files are moved out of their
    /// folder. `note` hears that name before anything is kept; if it throws, nothing is added. Without
    /// a date, Photos takes the one in the file, and without a place too.
    func add(_ files: [ImportedFile], date: Date?, place: PlaceGuess.Place?, note: @escaping @Sendable (String) throws -> Void) async throws -> String

    /// Which of these are in the library.
    func present(_ ids: [String]) async -> Set<String>
}

struct ImportedFile: Sendable {
    let place: URL
    let file: CardFile
}

struct PhotosStore: PhotoStore {
    func add(_ files: [ImportedFile], date: Date?, place: PlaceGuess.Place?, note: @escaping @Sendable (String) throws -> Void) async throws -> String {
        let box = Box()
        do {
            try await PHPhotoLibrary.shared().performChanges { @Sendable in
                let request = PHAssetCreationRequest.forAsset()
                guard let id = request.placeholderForCreatedAsset?.localIdentifier else { return }
                // Without its files the request is refused, so a name that was not written down is never used.
                do { try note(id) } catch { box.error = error; return }
                box.id = id
                // Photos dates some RAWs by the import, and they would be missing from their trip.
                if let date { request.creationDate = date }
                if let place {
                    request.location = CLLocation(coordinate: CLLocationCoordinate2D(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude), altitude: 0,
                                                  horizontalAccuracy: place.accuracy, verticalAccuracy: -1, timestamp: date ?? .now)
                }
                for (index, file) in files.enumerated() {
                    let options = PHAssetResourceCreationOptions()
                    options.originalFilename = file.file.name
                    options.shouldMoveFile = true
                    // The JPEG or HEIF is the photo, and its RAW the other form of it.
                    request.addResource(with: file.file.kind == .video ? .video : index == 0 ? .photo : .alternatePhoto, fileURL: file.place, options: options)
                }
            }
        } catch { throw box.error ?? error }
        guard let id = box.id else { throw box.error ?? CocoaError(.fileWriteUnknown) }
        return id
    }

    @concurrent func present(_ ids: [String]) async -> Set<String> { Set(PhotoAssets.fetch(ids).keys) }

    private final class Box: @unchecked Sendable { var id: String?; var error: (any Error)? }
}
