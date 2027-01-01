import SwiftUI

enum PhotosLibraryFailure {
    case selection(String)
    case preparation(String)
    case noAccess

    var message: String {
        switch self {
        case .selection(let message), .preparation(let message): return message
        case .noAccess: return PhotosLibraryError.permissionDenied.localizedDescription
        }
    }
    var isMissingAccess: Bool {
        if case .noAccess = self { return true }
        return false
    }
    var isSelectionFailure: Bool {
        if case .selection = self { return true }
        return false
    }
}

@MainActor
final class PhotosLibraryBrowser: ObservableObject {
    @Published var query: PhotosLibraryQuery
    @Published private(set) var albums: [PhotosLibraryAlbum] = []
    @Published private(set) var snapshot: PhotosLibrarySnapshot?
    /// nil until `refreshAccess` has read it.
    @Published private(set) var access: PhotosLibraryAccess?
    @Published private(set) var isLoading = false
    @Published var isOpening = false
    @Published var progress: PhotosBatchProgress?
    @Published var failure: PhotosLibraryFailure?
    /// The chooser reopens after an opening ended without a review: its next
    /// appearance keeps the failure and selection instead of loading again.
    var keepsChooserStateOnce = false
    var error: String? { failure?.message }
    private var generation = UUID()
    private let defaults: UserDefaults
    private let service: any PhotosLibraryClient

    init(defaults: UserDefaults = .standard, service: any PhotosLibraryClient = PhotosLibraryService.shared) {
        self.defaults = defaults
        self.service = service
        query = defaults.data(forKey: "photosReview.query").flatMap {
            try? JSONDecoder().decode(PhotosLibraryQuery.self, from: $0)
        } ?? PhotosLibraryQuery()
    }

    func stageOpening(snapshot: PhotosLibrarySnapshot) {
        generation = UUID()
        isLoading = false
        self.snapshot = snapshot
        query = snapshot.query
    }

    /// Reads what macOS allows and never asks for it.
    func refreshAccess() async { access = await service.access() }

    /// Loads once access that was missing has been given in System Settings.
    func retryAfterMissingAccess() async {
        guard failure?.isMissingAccess == true, !isLoading, !isOpening else { return }
        await refreshAccess()
        if access == .allPhotos || access == .selectedPhotos { await load() }
    }

    func load() async {
        let token = UUID()
        generation = token
        isLoading = true
        snapshot = nil
        failure = nil
        let selection = query
        do {
            try await service.authorize()
            let albums = try await service.albums()
            guard generation == token else { return }
            try Task.checkCancellation()
            let result = try await service.select(selection)
            guard generation == token else { return }
            try Task.checkCancellation()
            self.albums = albums
            snapshot = result
            remember()
        } catch is CancellationError {
            if generation == token { isLoading = false }
        } catch PhotosLibraryError.permissionDenied {
            if generation == token, !Task.isCancelled { failure = .noAccess }
        } catch {
            guard generation == token else { return }
            if !Task.isCancelled { self.failure = .selection(error.localizedDescription) }
        }
        if generation == token { isLoading = false }
    }
    func remember() {
        if let data = try? JSONEncoder().encode(query) { defaults.set(data, forKey: "photosReview.query") }
    }
}
