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
    /// The most the kept pictures may take on this device.
    @ObservationIgnored nonisolated private let limit: Int
    @ObservationIgnored private var written = 0
    /// The same shot may be open twice, such as a card in its reader and as a folder. The last one is read.
    @ObservationIgnored private var origins: [String: [Origin]] = [:]
    /// A reading, and everyone who waits for it, each with how much it matters to them.
    @ObservationIgnored private var underway: [String: (task: Task<CGImage, any Error>, waiters: [Int: CardQueue.Priority])] = [:]
    @ObservationIgnored private var waiters = 0
    /// Pictures on their way to this device.
    @ObservationIgnored private var keeping: [String: Task<Void, Never>] = [:]
    /// Whether the RAW beside a JPEG holds the same picture large enough, by the name of the JPEG, once that is known.
    @ObservationIgnored private var isInRAW: [String: Bool] = [:]

    init(folder: URL, limit: Int = 600 << 20) { (self.folder, self.limit) = (folder, limit) }

    // MARK: Where shots are

    func add(_ shots: [CardPhoto], on card: any Card, queue: CardQueue) {
        for shot in shots {
            origins[shot.id, default: []].removeAll { $0.card === card }
            origins[shot.id]!.append(Origin(shot: shot, card: card, queue: queue))
            isInRAW[CardPhoto.file(.still, of: shot.id)] = nil
        }
    }

    func remove(_ ids: some Sequence<String>, of card: any Card) {
        for id in ids {
            origins[id]?.removeAll { $0.card === card }
            if origins[id]?.isEmpty != false { origins[id] = nil }
            for name in [id, CardPhoto.file(.raw, of: id), CardPhoto.file(.still, of: id)] { unreadable.remove(name) }
        }
    }

    /// The files of a shot are photos of their own too, each with nothing but that file.
    func origin(_ id: String) -> Origin? {
        guard let origin = origins[CardPhoto.shot(of: id)]?.last, let kind = CardPhoto.kind(of: id) else { return origins[id]?.last }
        guard origin.shot.kinds.contains(kind) else { return nil }
        return Origin(shot: origin.shot.alone(kind), card: origin.card, queue: origin.queue)
    }

    // MARK: Pictures

    /// The picture as large as a phone needs it. Requests for the same shot share one reading.
    func preview(_ id: String, _ priority: CardQueue.Priority) async throws -> CGImage {
        if let image = try await fromRAW(id, priority) { return image }
        while true {
            do { return try await share(id, priority) } catch is CancellationError {
                // Someone else’s reading was stopped just as this one joined it.
                try Task.checkCancellation()
            }
        }
    }

    /// The JPEG of a pair as the camera also put it into the RAW, where it is a third of the size. The two then
    /// share one reading. Nil for any other photo, for a RAW with nothing large enough, and for a file that can’t
    /// be read: the JPEG is read then, and says itself what is wrong. A broken RAW has its sign on its own tile.
    private func fromRAW(_ id: String, _ priority: CardQueue.Priority) async throws -> CGImage? {
        guard CardPhoto.kind(of: id) == .still, isInRAW[id] != false else { return nil }
        let shot = CardPhoto.shot(of: id), raw = CardPhoto.file(.raw, of: shot)
        do {
            // Once known it holds for a card that was pulled too, whose pictures are kept under the name of the RAW.
            if isInRAW[id] == nil {
                guard let pair = origins[shot]?.last, pair.shot.raw != nil, let still = pair.shot.still else { return nil }
                let beginsWell = try await pair.queue.run(id, priority) { try await PictureFile(file: still, card: pair.card).beginsWell() }
                guard beginsWell else { return nil }
            }
            let image = try await preview(raw, priority), isLarge = max(image.width, image.height) >= Self.side
            isInRAW[id] = isLarge
            return isLarge ? image : nil
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }

    private func share(_ id: String, _ priority: CardQueue.Priority) async throws -> CGImage {
        waiters += 1
        let waiter = waiters
        if let running = underway[id] {
            underway[id]!.waiters[waiter] = priority
            if let queue = origin(id)?.queue { Task { await queue.raise(id, to: priority) } }
            return try await waited(id, running.task, waiter)
        }
        let origin = origin(id), place = place(of: id)
        let task = Task {
            await keeping[id]?.value
            if let kept = await Self.kept(place) { return kept }
            guard let origin else { throw CardError.disconnected }
            // Whoever joined meanwhile may want it more.
            let priority = self.priority(of: id) ?? priority
            let image = try await Foreground.shared.unpaused { try await self.read(id, origin, priority) }
            keep(image, of: id, at: place)
            return image
        }
        underway[id] = (task, [waiter: priority])
        return try await waited(id, task, waiter)
    }

    private func waited(_ id: String, _ task: Task<CGImage, any Error>, _ waiter: Int) async throws -> CGImage {
        defer { leave(id, task, waiter) }
        do {
            let image = try await withTaskCancellationHandler { try await task.value } onCancel: { Task { @MainActor in self.leave(id, task, waiter) } }
            if unreadable.contains(id) { unreadable.remove(id) }
            return image
        } catch {
            // A card that was pulled or gives nothing out says nothing about the file.
            let isCard = switch error as? CardError { case .disconnected, .closed: true; default: false }
            if !(error is CancellationError), !isCard, origin(id) != nil { unreadable.insert(id) }
            throw error
        }
    }

    /// A tile that scrolled away, or a photo he flicked past, stops waiting at once. The last one
    /// to lose interest stops the reading, so that it stands in nobody’s way.
    private func leave(_ id: String, _ task: Task<CGImage, any Error>, _ waiter: Int) {
        guard underway[id]?.task == task, underway[id]!.waiters.removeValue(forKey: waiter) != nil, underway[id]!.waiters.isEmpty else { return }
        task.cancel()
        // Nobody may join it any more. Whoever did would ask again and again, get the same answer
        // at once each time, and never let go of the main thread.
        underway[id] = nil
    }

    /// Everything there is to see without developing a RAW, for zooming in.
    func original(_ id: String) async throws -> CGImage {
        guard let origin = origin(id) else { throw CardError.disconnected }
        return try await origin.queue.run(id + " original", .inView) { try await PictureFile(file: origin.shot.sharpest, card: origin.card).picture(side: 0) }
    }

    private func read(_ id: String, _ origin: Origin, _ priority: CardQueue.Priority) async throws -> CGImage {
        let (card, queue) = (origin.card, origin.queue)
        if let video = origin.shot.video { return try await queue.run(id, priority) { try await VideoFrame.first(of: video, on: card, side: Self.side) } }
        let file = PictureFile(file: origin.shot.shown, card: card) {
            // He may have opened it since.
            try await queue.giveWay(id, await self.priority(of: id) ?? priority)
        }
        // A disk reads faster than pictures are made, and the files would pile up in memory.
        guard card.isCamera else { return try await queue.run(id, priority) { try await file.picture(side: Self.side) } }
        return try await queue.run(id, priority) { try await file.source(side: Self.side) }.picture()
    }

    private func priority(of id: String) -> CardQueue.Priority? { underway[id]?.waiters.values.max() }

    // MARK: Kept on this device

    private nonisolated func place(of id: String) -> URL {
        // Names on a card may hold any character, a file name here may not.
        folder.appending(path: Data(id.utf8).base64EncodedString().replacing("/", with: "_").suffix(200) + ".jpg")
    }

    @concurrent private nonisolated static func kept(_ place: URL) async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(place as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    /// Nobody waits for this but a second look at the same photo.
    private func keep(_ image: CGImage, of id: String, at place: URL) {
        keeping[id] = Task {
            wrote(await Self.keep(image, at: place))
            keeping[id] = nil
        }
    }

    /// Answers how many bytes it took.
    @concurrent private nonisolated static func keep(_ image: CGImage, at place: URL) async -> Int {
        let data = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return 0 }
        CGImageDestinationAddImage(file, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(file) else { return 0 }
        try? FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Only a copy for speed: without room for it the card is read again.
        do { try data.write(to: place, options: .atomic) } catch { return 0 }
        return data.length
    }

    /// A long look through a large card must not fill the device either.
    private func wrote(_ bytes: Int) {
        written += bytes
        guard written > limit / 6 else { return }
        written = 0
        Task { await trim() }
    }

    /// Makes room by removing the copies made longest ago.
    @concurrent nonisolated func trim() async {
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
