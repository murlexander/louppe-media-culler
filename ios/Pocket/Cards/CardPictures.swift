import CoreGraphics
import Foundation
import ImageIO
import Observation
import UIKit
import UniformTypeIdentifiers

/// Pictures of shots on cards. Each is read from its card once, at a size that fills a phone, and
/// kept on this device, so that flipping is quick and a pulled card can still be looked through.
@MainActor @Observable final class CardPictures {
    static let shared = CardPictures(folder: URL.cachesDirectory.appending(path: "card-pictures-1"))

    /// Shots whose picture could not be read, though the card is there.
    private(set) var unreadable: Set<String> = []

    struct Origin { let shot: CardPhoto, card: any Card, queue: CardQueue }

    nonisolated static let side = 1400
    @ObservationIgnored nonisolated private let folder: URL
    @ObservationIgnored private var origins: [String: Origin] = [:]
    @ObservationIgnored private var underway: [String: (task: Task<CGImage, any Error>, wanted: Int)] = [:]

    init(folder: URL) { self.folder = folder }

    // MARK: Where shots are

    func add(_ shots: [CardPhoto], on card: any Card, queue: CardQueue) {
        for shot in shots { origins[shot.id] = Origin(shot: shot, card: card, queue: queue) }
    }

    func remove(_ ids: some Sequence<String>) {
        for id in ids {
            origins[id] = nil
            unreadable.remove(id)
        }
    }

    func origin(_ id: String) -> Origin? { origins[id] }

    // MARK: Pictures

    /// The picture as large as a phone needs it. Requests for the same shot share one reading.
    func preview(_ id: String, _ priority: CardQueue.Priority) async throws -> CGImage {
        while true {
            do { return try await share(id, priority) } catch is CancellationError {
                // Someone else’s reading was stopped just as this one joined it.
                try Task.checkCancellation()
            }
        }
    }

    private func share(_ id: String, _ priority: CardQueue.Priority) async throws -> CGImage {
        if let running = underway[id] {
            underway[id]!.wanted += 1
            if let queue = origins[id]?.queue { Task { await queue.raise(id, to: priority) } }
            return try await waited(id, running.task)
        }
        let origin = origins[id], place = place(of: id)
        let task = Task {
            if let kept = await Self.kept(place) { return kept }
            guard let origin else { throw CardError.disconnected }
            let image = try await Foreground.shared.unpaused { try await origin.queue.run(id, priority) { try await Self.read(origin, side: Self.side) } }
            await Self.keep(image, at: place)
            return image
        }
        underway[id] = (task, 1)
        return try await waited(id, task)
    }

    private func waited(_ id: String, _ task: Task<CGImage, any Error>) async throws -> CGImage {
        defer {
            // The last one to lose interest stops the reading.
            if underway[id]?.task == task {
                underway[id]!.wanted -= 1
                if underway[id]!.wanted == 0 { task.cancel(); underway[id] = nil }
            }
        }
        do {
            let image = try await withTaskCancellationHandler { try await task.value } onCancel: { Task { @MainActor in self.leave(id, task) } }
            if unreadable.contains(id) { unreadable.remove(id) }
            return image
        } catch {
            // An answer that comes after the card was pulled says nothing about the file.
            if !(error is CancellationError), (error as? CardError) != .disconnected, origins[id] != nil { unreadable.insert(id) }
            throw error
        }
    }

    /// A tile that scrolled away stops waiting at once, unless someone else wants the same picture.
    private func leave(_ id: String, _ task: Task<CGImage, any Error>) {
        if let running = underway[id], running.task == task, running.wanted == 1 { task.cancel() }
    }

    /// Everything there is to see without developing a RAW, for zooming in.
    func original(_ id: String) async throws -> CGImage {
        guard let origin = origins[id] else { throw CardError.disconnected }
        return try await origin.queue.run(id + " original", .inView) { try await PictureFile(file: origin.shot.sharpest, card: origin.card).picture(side: 0) }
    }

    private nonisolated static func read(_ origin: Origin, side: Int) async throws -> CGImage {
        guard let video = origin.shot.video else { return try await PictureFile(file: origin.shot.shown, card: origin.card).picture(side: side) }
        return try await VideoFrame.first(of: video, on: origin.card, side: side)
    }

    // MARK: Kept on this device

    private nonisolated func place(of id: String) -> URL {
        // Names on a card may hold any character, a file name here may not.
        folder.appending(path: Data(id.utf8).base64EncodedString().replacing("/", with: "_").suffix(200) + ".jpg")
    }

    @concurrent private nonisolated static func kept(_ place: URL) async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(place as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    @concurrent private nonisolated static func keep(_ image: CGImage, at place: URL) async {
        let data = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(file, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(file) else { return }
        try? FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Only a copy for speed: without room for it the card is read again.
        try? data.write(to: place, options: .atomic)
    }

    /// Makes room by removing the copies made longest ago.
    @concurrent nonisolated func trim(to limit: Int = 600 << 20) async {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []).compactMap { url in
            (try? url.resourceValues(forKeys: keys)).map { (url: url, size: $0.fileSize ?? 0, date: $0.contentModificationDate ?? .distantPast) }
        }.sorted { $0.date > $1.date }
        var total = 0
        for file in files {
            total += file.size
            if total > limit { try? FileManager.default.removeItem(at: file.url) }
        }
    }
}
