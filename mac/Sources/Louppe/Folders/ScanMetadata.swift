import Foundation

/// Capture metadata of the scanned files, read in parallel.
extension FolderScanner {
    /// Bounded long-lived workers claim deterministic slots. Cancellation
    /// stops new reads; results remain private until both identity barriers.
    ///
    /// Cache hits do no filesystem I/O; misses check identity before and
    /// after their read. A complete file and folder barrier must therefore
    /// follow before results gain any authority. `validatesIdentities` runs
    /// it here; pass false only when the caller runs its own final barrier
    /// after all later slow work (`SessionOpeningWorker`).
    static func prepareMetadata(
        in inventory: Inventory,
        isCancelled: @Sendable () -> Bool = { false },
        beforeFinalIdentityValidation: () throws -> Void = {},
        recorder: SessionOpeningRecorder? = nil,
        stageWillBegin: (SessionOpeningStage) throws -> Void = { _ in },
        metadataReaderForTesting: (@Sendable (URL) throws -> MetadataExtractor.ScanInfo)? = nil,
        metadataIndex: ArchiveMetadataIndex? = nil,
        commitsMetadataIndex: Bool = true,
        validatesIdentities: Bool = true,
        metadataReady: (@Sendable (PhotoItem) -> Void)? = nil,
        metadataInterest: OpeningMetadataInterest? = nil,
        metadataWorkers: Int? = nil,
        admissionFloor: Int = 0,
        foregroundWork: ForegroundWorkCoordinator = .shared
    ) throws -> [PhotoItem] {
        try stageWillBegin(.metadata)
        let workers = min(maxMetadataConcurrency, max(1, metadataWorkers ?? maxMetadataConcurrency))
        // Injected readers stay isolated from application caches by default.
        let index = metadataIndex ?? (metadataReaderForTesting == nil
            ? ArchiveMetadataIndex(folder: inventory.root, isCancelled: isCancelled) : nil)
        func measure<T>(_ stage: SessionOpeningStage, _ work: () throws -> T) rethrows -> T {
            guard let recorder else { return try work() }
            return try recorder.measure(stage, work)
        }
        let result = try measure(.metadata) {
            try makeItems(for: inventory.items, isCancelled: isCancelled,
                          recorder: recorder, metadataReaderForTesting: metadataReaderForTesting,
                          metadataIndex: index, metadataReady: metadataReady, metadataInterest: metadataInterest,
                          workers: workers, admissionFloor: admissionFloor, foregroundWork: foregroundWork)
        }
        try stageWillBegin(.chronologicalSort)
        let sorted = measure(.chronologicalSort) { sortItems(result) }
        let metadataCommit = commitsMetadataIndex ? index?.prepareCommit(sorted, isCancelled: isCancelled) : nil
        try beforeFinalIdentityValidation()
        try stageWillBegin(.metadataIdentityValidation)
        if !validatesIdentities {
            precondition(metadataCommit == nil, "a cache commit needs this function's identity barrier")
            if isCancelled() { throw CancellationError() }
            return sorted
        }
        try measure(.metadataIdentityValidation) {
            try validateScannedIdentities(sorted, isCancelled: isCancelled)
            try validateDirectories(in: inventory, isCancelled: isCancelled)
        }
        if isCancelled() { throw CancellationError() }
        if metadataCommit?.commit(isCancelled: isCancelled) == true {
            // Optional cache I/O must not move the publication boundary ahead
            // of a source replacement that happens while the snapshot is written.
            try validateScannedIdentities(sorted, isCancelled: isCancelled)
            try validateDirectories(in: inventory, isCancelled: isCancelled)
        }
        if isCancelled() { throw CancellationError() }
        return sorted
    }

    /// How many EXIF readers run at once during a scan. Header parsing mixes
    /// file I/O with CPU work, so a handful of workers saturates it without
    /// competing with the rest of the system.
    private static let maxMetadataConcurrency = min(8, max(1, ProcessInfo.processInfo.activeProcessorCount))

    /// Each long-lived worker claims the next inventory slot, avoiding slow
    /// chunks on mixed-media folders. One writer fills each slot; chronological
    /// sorting sees the same deterministic input as a serial metadata pass.
    private static func makeItems(
        for inventoryItems: [PhotoItem],
        isCancelled: @Sendable () -> Bool,
        recorder: SessionOpeningRecorder?,
        metadataReaderForTesting: (@Sendable (URL) throws -> MetadataExtractor.ScanInfo)?,
        metadataIndex: ArchiveMetadataIndex?,
        metadataReady: (@Sendable (PhotoItem) -> Void)?,
        metadataInterest: OpeningMetadataInterest?,
        workers: Int = maxMetadataConcurrency,
        admissionFloor: Int = 0,
        foregroundWork: ForegroundWorkCoordinator = .shared
    ) throws -> [PhotoItem] {
        if isCancelled() { throw CancellationError() }
        guard !inventoryItems.isEmpty else { return [] }
        let results = MetadataSlots(inventoryItems)
        let loaded = results.loadedCount
        recorder?.recordMetadataHits(loaded)
        guard loaded < inventoryItems.count else {
            recorder?.progress(.metadata, completed: loaded, total: loaded)
            return inventoryItems
        }
        let slotByPhysicalID = metadataInterest.map { _ in
            Dictionary(uniqueKeysWithValues: inventoryItems.enumerated().flatMap { slot, item in
                item.individualFiles.map { ($0.id, slot) }
            })
        }
        recorder?.progress(.metadata, completed: loaded, total: inventoryItems.count)
        DispatchQueue.concurrentPerform(iterations: min(workers, inventoryItems.count)) { worker in
            while !isCancelled() {
                let deferredSince = ContinuousClock.now
                var slot: Int?
                repeat {
                    let preferred = metadataInterest?.currentPhysicalFileID.flatMap { slotByPhysicalID?[$0] }
                    let admitsRead = worker < admissionFloor || metadataReaderForTesting != nil
                        || foregroundWork.shouldAdmitBackgroundWork(deferredSince: deferredSince)
                    slot = results.claim(prioritizing: preferred, allowing: {
                        admitsRead || metadataIndex?.metadata(for: inventoryItems[$0].primaryFile) != nil
                    })
                    if slot != nil { break }
                    // Wait before claiming: the floor workers must be able
                    // to finish every file while demand stays held.
                    if isCancelled() || !results.hasUnclaimedWork { return }
                    Thread.sleep(forTimeInterval: 0.015)
                } while !isCancelled()
                guard let slot else { return }
                do {
                    let source = inventoryItems[slot]
                    recorder?.recordMetadataLookup(metadataIndex?.missReason(for: source.primaryFile) ?? .none)
                    let file = try autoreleasepool {
                        try enrichMetadata(for: source.primaryFile, metadataReaderForTesting: metadataReaderForTesting,
                                           metadataIndex: metadataIndex, checksCacheHits: false,
                                           worker: worker, foregroundWork: foregroundWork, isCancelled: isCancelled)
                    }
                    if isCancelled() { return }
                    let item = PhotoItem(primaryFile: file, pairedFile: partnerWithKnownLocation(
                        source.pairedFile, of: file, in: metadataIndex))
                    let completed = results.store(item, at: slot)
                    metadataReady?(item)
                    if completed % 25 == 0 || completed == inventoryItems.count {
                        recorder?.progress(.metadata, completed: completed, total: inventoryItems.count)
                    }
                } catch {
                    results.record(error)
                    return
                }
            }
        }
        if isCancelled() { throw CancellationError() }
        return try results.finished()
    }

    /// A RAW without a location may have a JPEG with one. Take it when an
    /// earlier opening read it, never by opening it.
    static func partnerWithKnownLocation(
        _ partner: PhotoFile?, of primary: PhotoFile, in metadataIndex: ArchiveMetadataIndex?
    ) -> PhotoFile? {
        guard primary.location == nil, let partner, !partner.metadataIsLoaded,
              let known = metadataIndex?.metadata(for: partner), known.latitude != nil else { return partner }
        return known.applying(to: partner)
    }

    /// Fixed result slots for a parallel pass; each index is written by
    /// exactly one worker before `files()` reads them all.
    final class PhotoFileSlots: @unchecked Sendable {
        private let storage: UnsafeMutablePointer<PhotoFile?>
        private let count: Int

        init(count: Int) {
            self.count = count
            storage = .allocate(capacity: max(count, 1))
            storage.initialize(repeating: nil, count: count)
        }

        deinit {
            storage.deinitialize(count: count)
            storage.deallocate()
        }

        func set(_ file: PhotoFile, at index: Int) { storage[index] = file }

        func files() -> [PhotoFile] {
            UnsafeBufferPointer(start: storage, count: count).map { $0! }
        }
    }

    /// Runs `body` for `0..<count` on at most `maxMetadataConcurrency`
    /// workers, each over one contiguous range of at least `minimumChunk`
    /// indices, so small inputs stay on the calling thread in order.
    /// Cancellation is polled before every index and before an empty pass.
    /// The first error wins and stops the other workers at their next index.
    static func forEachInParallel(
        count: Int,
        minimumChunk: Int,
        isCancelled: @Sendable () -> Bool,
        _ body: @Sendable (Int) throws -> Void
    ) throws {
        if isCancelled() { throw CancellationError() }
        guard count > 0 else { return }
        let chunkSize = max(minimumChunk, (count + maxMetadataConcurrency - 1) / maxMetadataConcurrency)
        let chunks = (count + chunkSize - 1) / chunkSize
        let failure = FirstFailure()
        if chunks == 1 {
            runChunk(0, chunkSize: chunkSize, count: count, failure: failure, isCancelled: isCancelled, body)
        } else {
            DispatchQueue.concurrentPerform(iterations: chunks) { chunk in
                runChunk(chunk, chunkSize: chunkSize, count: count, failure: failure, isCancelled: isCancelled, body)
            }
        }
        if let error = failure.error { throw error }
        if isCancelled() { throw CancellationError() }
    }

    private static func runChunk(_ chunk: Int, chunkSize: Int, count: Int, failure: FirstFailure,
                                 isCancelled: @Sendable () -> Bool, _ body: @Sendable (Int) throws -> Void) {
        for index in (chunk * chunkSize)..<min(count, (chunk + 1) * chunkSize) {
            if failure.hasFailed { return }
            if isCancelled() { failure.record(CancellationError()); return }
            do { try body(index) } catch { failure.record(error); return }
        }
    }

    private final class FirstFailure: @unchecked Sendable {
        private let lock = NSLock()
        private var first: Error?

        var error: Error? { lock.withLock { first } }
        var hasFailed: Bool { error != nil }

        func record(_ error: Error) { lock.withLock { first = first ?? error } }
    }

    static func prepareMissingMetadata(
        in files: [PhotoFile],
        isCancelled: @Sendable () -> Bool,
        metadataReaderForTesting: (@Sendable (URL) throws -> MetadataExtractor.ScanInfo)? = nil,
        metadataIndex: ArchiveMetadataIndex? = nil
    ) throws -> [PhotoFile] {
        guard files.contains(where: { !$0.metadataIsLoaded }) else {
            return files
        }
        let prepared = PhotoFileSlots(count: files.count)
        try forEachInParallel(count: files.count, minimumChunk: 1, isCancelled: isCancelled) { index in
            let file = files[index]
            prepared.set(file.metadataIsLoaded ? file : try enrichMetadata(
                for: file, metadataReaderForTesting: metadataReaderForTesting,
                metadataIndex: metadataIndex, isCancelled: isCancelled), at: index)
        }
        return prepared.files()
    }

    /// Prepares a previously lightweight JPEG partner to become a visible
    /// standalone item after its RAW counterpart is removed. Callers run this
    /// off the main actor because it may read image metadata from disk.
    static func prepareStandaloneFiles(
        _ files: [PhotoFile]
    ) throws -> [PhotoFile] {
        try prepareMissingMetadata(in: files, isCancelled: { false })
    }

    /// Serial post-Ready re-check: no opening admission floor, including
    /// injected readers. The fresh inventory supplies filesystem date fallbacks.
    static func recheckMetadata(for file: PhotoFile, index: ArchiveMetadataIndex,
                                metadataReader: (@Sendable (URL) throws -> MetadataExtractor.ScanInfo)?,
                                foregroundWork: ForegroundWorkCoordinator,
                                isCancelled: @Sendable () -> Bool) throws -> PhotoFile {
        try waitForAdmission(foregroundWork, isCancelled: isCancelled)
        return try enrichMetadata(for: file, metadataReaderForTesting: metadataReader, metadataIndex: index,
                                  usesCachedMetadata: false, worker: 0, isCancelled: isCancelled)
    }

    private static func waitForAdmission(_ foregroundWork: ForegroundWorkCoordinator,
                                         isCancelled: @Sendable () -> Bool) throws {
        let deferredSince = ContinuousClock.now
        while !foregroundWork.shouldAdmitBackgroundWork(deferredSince: deferredSince) {
            if isCancelled() { throw CancellationError() }
            Thread.sleep(forTimeInterval: 0.015)
        }
        if isCancelled() { throw CancellationError() }
    }

    /// A miss waits for admission, then checks identity, reads, and checks
    /// again: the bytes read belong to the scanned file. A cache hit is keyed
    /// by the scanned identity and reads nothing; with `checksCacheHits`
    /// false it does no I/O at all, so the caller's later complete barrier
    /// must reject a replacement (opening and `prepareMetadata`). Lazy
    /// enrichment has no later barrier and checks hits before and after.
    private static func enrichMetadata(
        for file: PhotoFile,
        metadataReaderForTesting: (@Sendable (URL) throws -> MetadataExtractor.ScanInfo)?,
        metadataIndex: ArchiveMetadataIndex? = nil,
        checksCacheHits: Bool = true,
        usesCachedMetadata: Bool = true,
        worker: Int? = nil,
        foregroundWork: ForegroundWorkCoordinator = .shared,
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> PhotoFile {
        if isCancelled() { throw CancellationError() }
        if usesCachedMetadata, let cached = metadataIndex?.metadata(for: file) {
            if checksCacheHits { try validateMetadataSource(file) }
            let ready = cached.applying(to: file)
            if checksCacheHits { try validateMetadataSource(file) }
            if isCancelled() { throw CancellationError() }
            return ready
        }
        if metadataReaderForTesting == nil, worker == nil {
            // Scan workers handle admission before claiming a slot. Lazy
            // enrichment still yields here before its independent read.
            try waitForAdmission(foregroundWork, isCancelled: isCancelled)
        }
        try validateMetadataSource(file)
        let metadata = file.metadataSnapshot
        let kind = mediaKind(ofExtension: file.url.pathExtension.lowercased())
        let info: MetadataExtractor.ScanInfo
        if kind != .photo {
            info = MetadataExtractor.ScanInfo()
        } else if let metadataReaderForTesting {
            info = try metadataReaderForTesting(file.url)
        } else {
            info = MetadataExtractor.scanInfo(for: file.url, isCancelled: isCancelled)
        }
        let videoInfo = kind == .video
            ? VideoMetadataExtractor.scanInfo(for: file.url, isCancelled: isCancelled)
            : nil
        let audioInfo = kind == .audio
            ? AudioMetadataExtractor.scanInfo(for: file.url, isCancelled: isCancelled)
            : nil
        let captured = info.captureDateEvidence ?? videoInfo?.captureDateEvidence
        let movie = videoInfo?.camera
        if isCancelled() { throw CancellationError() }
        try validateMetadataSource(file)
        if isCancelled() { throw CancellationError() }
        metadataIndex?.recordExtraction(for: file,
            succeeded: info.extractionSucceeded
                && (videoInfo?.extractionSucceeded ?? true)
                && (audioInfo?.extractionSucceeded ?? true))
        return PhotoFile(
            id: file.id,
            url: file.url,
            displayRelativePath: file.legacyPersistenceID,
            captureDate: info.captureDate ?? file.captureDate,
            captureDateEvidence: captured
                ?? (info.captureDate == nil ? file.captureDateEvidence : nil),
            cameraModel: info.cameraModel ?? movie?.cameraModel,
            lensModel: info.lensModel ?? movie?.lensModel,
            filmSimulation: info.filmSimulation ?? movie?.filmSimulation,
            aperture: info.aperture ?? MediaNumeric.aperture(movie?.aperture),
            shutterSpeed: info.shutterSpeed ?? MediaNumeric.shutterSpeed(movie?.shutterSpeed),
            iso: info.iso ?? MediaNumeric.iso(movie?.iso),
            mediaKind: kind,
            duration: videoInfo?.duration ?? audioInfo?.duration,
            videoDimensions: videoInfo?.dimensions,
            videoCodec: videoInfo?.codec,
            videoFrameRate: videoInfo?.frameRate,
            videoIsPlayable: videoInfo?.isPlayable ?? false,
            audioCodec: audioInfo?.codec,
            audioIsPlayable: audioInfo?.isPlayable ?? false,
            modificationDate: file.modificationDate,
            fileSize: file.fileSize,
            scannedIdentity: file.scannedIdentity,
            metadataIsLoaded: true,
            rating: metadata.rating,
            ratedAt: metadata.ratedAt,
            starRating: metadata.starRating,
            starsChangedAt: metadata.starsChangedAt,
            colorLabel: metadata.colorLabel,
            colorChangedAt: metadata.colorChangedAt,
            location: info.location ?? videoInfo?.location
        )
    }

    /// A cached physical-file record must never adopt metadata from a
    /// replacement at the same path. Synthetic/legacy records retain their
    /// existing identity-less API; production scans always capture identity.
    private static func validateMetadataSource(_ file: PhotoFile) throws {
        guard let expected = file.scannedIdentity else { return }
        let actual = try? FileOperationJournal.captureIdentity(at: file.url)
        guard let actual,
              FileOperationJournal.identitiesMatch(
                expected: expected,
                actual: actual,
                includeStatusChange: true
              ) else {
            IdentityMismatch(url: file.url, expected: expected, actual: actual).log()
            throw ScanError.fileChangedDuringMetadataLoad
        }
    }

    /// Fixed slots and at most eight workers, with no task per photo and no
    /// chunk imbalance when videos/RAWs take longer than JPEG headers.
    private final class MetadataSlots: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [PhotoItem?]
        private var next = 0
        private var claimed: [Bool]
        private var completed: Int
        private var firstError: Error?
        /// Files discovery already built from the metadata index.
        let loadedCount: Int

        init(_ items: [PhotoItem]) {
            claimed = items.map(\.primaryFile.metadataIsLoaded)
            values = items.map { $0.primaryFile.metadataIsLoaded ? $0 : nil }
            loadedCount = claimed.count { $0 }
            completed = loadedCount
        }

        func claim(prioritizing preferred: Int?, allowing: (Int) -> Bool) -> Int? {
            lock.lock()
            defer { lock.unlock() }
            guard firstError == nil else { return nil }
            if let preferred, values.indices.contains(preferred), !claimed[preferred], allowing(preferred) {
                claimed[preferred] = true
                return preferred
            }
            while next < values.count, claimed[next] { next += 1 }
            guard next < values.count, allowing(next) else { return nil }
            claimed[next] = true
            defer { next += 1 }
            return next
        }

        var hasUnclaimedWork: Bool {
            lock.withLock {
                while next < values.count, claimed[next] { next += 1 }
                return firstError == nil && next < values.count
            }
        }

        func store(_ item: PhotoItem, at index: Int) -> Int {
            lock.lock()
            defer { lock.unlock() }
            values[index] = item
            completed += 1
            return completed
        }

        func record(_ error: Error) {
            lock.lock()
            defer { lock.unlock() }
            if firstError == nil { firstError = error }
        }

        func finished() throws -> [PhotoItem] {
            lock.lock()
            defer { lock.unlock() }
            if let firstError { throw firstError }
            guard completed == values.count else { throw CancellationError() }
            return values.compactMap { $0 }
        }
    }
}
