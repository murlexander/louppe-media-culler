import AVFoundation
import CoreGraphics
import ImageIO

/// A still from the start of a video, to stand for it in the grid.
enum VideoFrame {
    static func first(of file: CardFile, on card: any Card, side: Int) async throws -> CGImage {
        guard let address = try await card.address(of: file) else {
            guard let data = try await card.thumbnail(of: file, side: side), let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw CardError.unreadable(file.name) }
            return image
        }
        let isScoped = address.startAccessingSecurityScopedResource()
        defer { if isScoped { address.stopAccessingSecurityScopedResource() } }
        let maker = AVAssetImageGenerator(asset: AVURLAsset(url: address))
        maker.appliesPreferredTrackTransform = true
        maker.maximumSize = CGSize(width: side, height: side)
        do { return try await maker.image(at: .zero).image } catch is CancellationError { throw CancellationError() } catch { throw CardError.unreadable(file.name) }
    }
}
