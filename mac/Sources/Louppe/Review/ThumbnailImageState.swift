import AppKit

/// A realized cell owns validated pixels even after the shared NSCache evicts
/// its entry. Only a content revision change retires those retained pixels.
struct ThumbnailImageState {
    private(set) var revision: PhotoContentRevision
    private(set) var image: NSImage?

    /// Returns whether a decode is needed. Cache misses never erase matching
    /// retained pixels, including when a lazy cell's task restarts on re-entry.
    mutating func prepare(revision: PhotoContentRevision, hasVisualPreview: Bool) -> Bool {
        if self.revision != revision {
            self.revision = revision
            image = nil
        }
        if !hasVisualPreview { image = nil }
        return hasVisualPreview && image == nil
    }

    mutating func accept(_ image: NSImage?, revision: PhotoContentRevision) {
        guard self.revision == revision else { return }
        self.image = image
    }
}
