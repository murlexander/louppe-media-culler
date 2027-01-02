import AVKit
import XCTest
@testable import Louppe

@MainActor
final class VideoPlayerViewTests: XCTestCase {
    func testControllerReplacesSameIDPhysicalVideoReplacement() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "louppe-video-replacement-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("SAME.MOV")
        let fixedDate = Date(timeIntervalSince1970: 1_650_000_000)
        try Data("first".utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes(
            [.modificationDate: fixedDate],
            ofItemAtPath: url.path
        )
        let first = makeVideoItem(at: url, modificationDate: fixedDate)
        let controller = VideoPlaybackController()
        controller.prepare(first)
        let firstPlayerItem = try XCTUnwrap(controller.player.currentItem)

        try Data("other".utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes(
            [.modificationDate: fixedDate],
            ofItemAtPath: url.path
        )
        let replacement = makeVideoItem(
            at: url,
            modificationDate: fixedDate
        )
        XCTAssertEqual(first.id, replacement.id)
        XCTAssertNotEqual(first.contentRevision, replacement.contentRevision)

        controller.prepare(replacement)
        let replacementPlayerItem = try XCTUnwrap(
            controller.player.currentItem
        )
        XCTAssertFalse(firstPlayerItem === replacementPlayerItem)
        XCTAssertFalse(controller.represents(first))
        XCTAssertTrue(controller.represents(replacement))
        controller.stop()
    }

    func testDelayedFirstAFailureCannotPoisonReplacementA() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "louppe-video-aba-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: folder) }
        let aURL = folder.appendingPathComponent("A.wav")
        let bURL = folder.appendingPathComponent("B.wav")
        try writeSilentWAV(to: aURL)
        try writeSilentWAV(to: bURL)
        let a = makeVideoItem(
            at: aURL,
            modificationDate: try XCTUnwrap(
                aURL.resourceValues(
                    forKeys: [.contentModificationDateKey]
                ).contentModificationDate
            )
        )
        let b = makeVideoItem(
            at: bURL,
            modificationDate: try XCTUnwrap(
                bURL.resourceValues(
                    forKeys: [.contentModificationDateKey]
                ).contentModificationDate
            )
        )
        let controller = VideoPlaybackController()
        controller.prepare(a)
        let firstAPlayerItem = try XCTUnwrap(controller.player.currentItem)

        // Posting on the main queue invokes the observer now, but its
        // main-actor Task cannot run until this test yields. Recreate the same
        // A revision before that happens to exercise the A → B → A hazard.
        NotificationCenter.default.post(
            name: .AVPlayerItemFailedToPlayToEndTime,
            object: firstAPlayerItem,
            userInfo: [
                AVPlayerItemFailedToPlayToEndTimeErrorKey:
                    NSError(
                        domain: "LouppeTests.StalePlayer",
                        code: 1
                    ),
            ]
        )
        controller.prepare(b)
        controller.prepare(a)
        XCTAssertNil(controller.errorMessage)

        await Task.yield()

        XCTAssertNil(
            controller.errorMessage,
            "a queued failure from the first A must not poison the new A item"
        )
        controller.stop()
    }

    func testStartingFileOperationStopsActivePlayback() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "louppe-video-operation-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("ACTIVE.wav")
        try writeSilentWAV(to: url)
        let item = makeVideoItem(
            at: url,
            modificationDate: try XCTUnwrap(
                url.resourceValues(
                    forKeys: [.contentModificationDateKey]
                ).contentModificationDate
            )
        )
        let store = SessionStore()
        store.items = [item]
        store.phase = .ready
        store.videoPlayback.prepare(item)
        XCTAssertNotNil(store.videoPlayback.player.currentItem)

        XCTAssertTrue(store.exportWillStart(mode: .copy))

        XCTAssertNil(store.videoPlayback.player.currentItem)
        XCTAssertNil(store.videoPlayback.itemID)
        store.finishExport(
            mode: .copy,
            movedIDs: [],
            requiresRecovery: false
        )
    }

    /// The real scanner, thumbnail and player, on a movie made here.
    func testScannedMovieShowsItsFirstFrameAndSeeksWithoutStartingOrStopping() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("FIRST-FRAME.MOV")
        try await Self.writeRedThenGreenMovie(to: url)
        try Data("not a movie".utf8).write(to: folder.appendingPathComponent("BROKEN.MKV"))

        let items = try FolderScanner.scan(folder) { _ in }
        XCTAssertEqual(items.count, 2)
        let movie = try XCTUnwrap(items.first { $0.id == "FIRST-FRAME.MOV" })
        XCTAssertTrue(movie.isVideo && movie.videoIsPlayable)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(movie.duration), 1)
        XCTAssertEqual(movie.videoDimensions, CGSize(width: 96, height: 64))
        let broken = try XCTUnwrap(items.first { $0.id == "BROKEN.MKV" }, "a damaged movie stays visible")
        XCTAssertTrue(broken.isVideo && !broken.videoIsPlayable)
        XCTAssertEqual(MediaDurationFormat.display(broken.duration), "--:--")

        let loaded = await ImagePipeline.shared.thumbnail(for: movie)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(loaded?.tiffRepresentation)))
        let color = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?
            .usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(color.redComponent, 0.65)
        XCTAssertLessThan(color.greenComponent, 0.35)

        let playback = VideoPlaybackController()
        playback.prepare(movie)
        XCTAssertTrue(playback.seek(movie, by: 0.5))
        XCTAssertFalse(playback.isPlaying, "seeking a paused movie must not start it")
        playback.toggle(movie)
        XCTAssertTrue(playback.seek(movie, by: -0.5))
        XCTAssertTrue(playback.isPlaying, "seeking a playing movie must not pause it")
        playback.pause()
        XCTAssertTrue(!playback.isPlaying && playback.isActive(movie))
        playback.stop()
        XCTAssertFalse(playback.isActive(movie))
    }

    func testScannedAudioSharesThePlayerAndMakesNoThumbnail() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["TRACK.WAV", "SECOND.WAV"] { try writeSilentWAV(to: folder.appendingPathComponent(name)) }
        try Data("not audio".utf8).write(to: folder.appendingPathComponent("BROKEN.MP3"))

        let items = try FolderScanner.scan(folder) { _ in }
        XCTAssertEqual(items.count, 3)
        let track = try XCTUnwrap(items.first { $0.id == "TRACK.WAV" })
        XCTAssertTrue(track.isAudio && track.audioIsPlayable)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(track.duration), 1)
        XCTAssertNotNil(AudioMetadataExtractor.scanInfo(for: track.primaryURL).codec)
        let broken = try XCTUnwrap(items.first { $0.id == "BROKEN.MP3" }, "damaged audio stays visible")
        XCTAssertTrue(broken.isAudio && !broken.audioIsPlayable)
        XCTAssertEqual(MediaDurationFormat.display(broken.duration), "--:--")
        let thumbnail = await ImagePipeline.shared.thumbnail(for: track)
        XCTAssertNil(thumbnail)

        let second = try XCTUnwrap(items.first { $0.id == "SECOND.WAV" })
        let playback = VideoPlaybackController()
        playback.prepare(track)
        playback.toggle(track)
        XCTAssertTrue(playback.isPlaying)
        playback.prepare(second)
        XCTAssertTrue(playback.isActive(second))
        XCTAssertFalse(playback.isActive(track), "two files never play at once")
        playback.stop()
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("louppe-media-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    nonisolated private static func writeRedThenGreenMovie(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422, AVVideoWidthKey: 96, AVVideoHeightKey: 64])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        XCTAssertTrue(writer.startWriting(), "\(String(describing: writer.error))")
        writer.startSession(atSourceTime: .zero)
        for (second, bgra) in [[0, 0, 0xFF, 0xFF], [0, 0xFF, 0, 0xFF]].enumerated() {
            var created: CVPixelBuffer?
            CVPixelBufferCreate(nil, 96, 64, kCVPixelFormatType_32BGRA, nil, &created)
            let buffer = try XCTUnwrap(created)
            CVPixelBufferLockBaseAddress(buffer, [])
            let size = CVPixelBufferGetBytesPerRow(buffer) * 64
            let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
            for index in 0..<size { bytes[index] = UInt8(bgra[index % 4]) }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
            XCTAssertTrue(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(second), timescale: 1)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
    }

    private func makeVideoItem(
        at url: URL,
        modificationDate: Date,
        duration: TimeInterval? = nil
    ) -> PhotoItem {
        PhotoItem(
            id: url.lastPathComponent,
            primaryURL: url,
            pairedURL: nil,
            captureDate: nil,
            cameraModel: nil,
            lensModel: nil,
            mediaKind: .video,
            duration: duration,
            videoIsPlayable: true,
            primaryModificationDate: modificationDate,
            fileSize: 5
        )
    }

    private func writeSilentWAV(to url: URL) throws {
        let sampleRate: UInt32 = 8_000
        let sampleCount: UInt32 = 8_000
        let bytesPerSample: UInt16 = 2
        let dataByteCount = sampleCount * UInt32(bytesPerSample)
        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        appendLittleEndian(36 + dataByteCount, to: &data)
        data.append(contentsOf: "WAVEfmt ".utf8)
        appendLittleEndian(UInt32(16), to: &data)
        appendLittleEndian(UInt16(1), to: &data) // PCM
        appendLittleEndian(UInt16(1), to: &data) // mono
        appendLittleEndian(sampleRate, to: &data)
        appendLittleEndian(sampleRate * UInt32(bytesPerSample), to: &data)
        appendLittleEndian(bytesPerSample, to: &data)
        appendLittleEndian(UInt16(16), to: &data)
        data.append(contentsOf: "data".utf8)
        appendLittleEndian(dataByteCount, to: &data)
        data.append(Data(count: Int(dataByteCount)))
        try data.write(to: url, options: .atomic)
    }

    private func appendLittleEndian<T: FixedWidthInteger>(
        _ value: T,
        to data: inout Data
    ) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { bytes in
            data.append(contentsOf: bytes)
        }
    }
}
