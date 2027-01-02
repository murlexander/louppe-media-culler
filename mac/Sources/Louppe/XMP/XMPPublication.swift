import Darwin
import Foundation

/// What the preview saw of the whole same-stem family, including files that
/// aren't exported.
struct XMPPublicationSourceValidation: Equatable, Sendable {
    struct Member: Equatable, Sendable {
        let path: XMPExactFileSystemPath
        let identity: FileOperationJournal.FileIdentity
    }

    let members: [Member]
    let membership: XMPFamilyMembership
    let parent: DurableFileIO.DirectoryBinding
    let sourceFolder: URL?
    let sourceFolderIdentity: SessionPersistence.SourceFolderIdentity?

    init(family: XMPSidecarFamilyPlan, sourceFolder: URL?,
         sourceFolderIdentity: SessionPersistence.SourceFolderIdentity?) throws {
        guard let sidecar = family.canonicalSidecar else {
            throw XMPPublicationSourceChanged()
        }
        membership = try XMPFamilyMembership(members: family.members)
        members = try family.members.map { member in
            guard let identity = member.scannedIdentity,
                  member.mediaPath.parent == sidecar.parent else {
                throw XMPPublicationSourceChanged()
            }
            return Member(path: member.mediaPath, identity: identity)
        }
        guard !members.isEmpty else { throw XMPPublicationSourceChanged() }
        do { parent = try DurableFileIO.DirectoryBinding(url: sidecar.parent.url) }
        catch { throw XMPPublicationSourceChanged() }
        self.sourceFolder = sourceFolder
        self.sourceFolderIdentity = sourceFolderIdentity
        if let sourceFolder {
            let root = try XMPExactFileSystemPath(url: sourceFolder)
            let prefix = root.bytes + Data([UInt8(ascii: "/")])
            guard sidecar.parent == root || sidecar.parent.bytes.starts(with: prefix) else {
                throw XMPPublicationSourceChanged()
            }
        }
        try validate()
    }

    func validate() throws {
        do { try parent.requireCurrentPath() }
        catch { throw XMPPublicationSourceChanged() }
        if let sourceFolder {
            guard let sourceFolderIdentity,
                  sourceFolderIdentity.matches(folder: sourceFolder) else {
                throw XMPPublicationSourceChanged()
            }
        }
        for member in members {
            guard let info = try? DurableFileIO.status(of: member.path.url),
                  info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
                  let live = try? FileOperationJournal.captureIdentity(
                    at: member.path.url,
                    volumeRoot: URL(fileURLWithPath: member.identity.volumeRootPath),
                    volumeUUIDString: member.identity.volumeUUIDString
                  ), live == member.identity else {
                throw XMPPublicationSourceChanged()
            }
        }
    }
}

struct XMPPublicationSourceChanged: LocalizedError {
    var errorDescription: String? {
        L10n.text("The media files or source folder changed after scanning. Rescan the folder before publishing XMP.")
    }
}

/// Hands each element to one of several concurrent workers.
private actor WorkQueue<Element: Sendable> {
    private var remaining: ArraySlice<Element>

    init(_ elements: [Element]) { remaining = elements[...] }

    func next() -> Element? { remaining.popFirst() }
}

/// Throttled progress that several workers report to.
private final class SharedProgress: @unchecked Sendable {
    private let lock = NSLock()
    private let total: Int
    private let callback: XMPPublicationPlanner.Progress
    private var done = 0
    private var lastReport: UInt64 = 0

    init(total: Int, callback: @escaping XMPPublicationPlanner.Progress) {
        self.total = total
        self.callback = callback
    }

    func advance() {
        lock.lock()
        done += 1
        let currentDone = done
        let now = DispatchTime.now().uptimeNanoseconds
        let shouldReport = currentDone == total
            || now &- lastReport >= 50_000_000
        if shouldReport { lastReport = now }
        lock.unlock()
        if shouldReport { callback(currentDone, total) }
    }
}

enum XMPPublicationPlanner {
    typealias Progress = @Sendable (_ done: Int, _ total: Int) -> Void
    static let concurrencyLimit = 3

    static func preflight(
        _ input: XMPPublicationInput,
        isCancelled: @escaping @Sendable () -> Bool,
        progress: @escaping Progress,
        resolveDirectory: (@Sendable ([XMPStemFamilyMember]) throws -> [XMPSidecarFamilyPlan])? = nil
    ) async -> XMPPublicationPlan? {
        let families: [XMPSidecarFamilyPlan]
        do {
            families = try resolveFamilies(input.members, isCancelled: isCancelled,
                resolveDirectory: resolveDirectory).filter { family in
                    try XMPSidecarResolver.checkCancellation(isCancelled)
                    return family.members.contains {
                        input.selectedMediaPaths.contains($0.mediaPath)
                    }
                }
        } catch { return nil }
        let reporter = SharedProgress(total: families.count, callback: progress)
        let queue = WorkQueue(Array(families.enumerated()))
        var preparedEntries: [(Int, XMPPublicationPlanEntry)] = []
        await withTaskGroup(of: [(Int, XMPPublicationPlanEntry)].self) { group in
            let workers = min(concurrencyLimit, max(families.count, 1))
            for _ in 0..<workers {
                group.addTask {
                    let store = XMPMetadataStore()
                    var local: [(Int, XMPPublicationPlanEntry)] = []
                    while !isCancelled(), !Task.isCancelled, let (order, family) = await queue.next() {
                        local.append((order, await preflightEntry(family, input: input, store: store)))
                        reporter.advance()
                    }
                    return local
                }
            }
            for await local in group { preparedEntries.append(contentsOf: local) }
        }
        guard !isCancelled(), !Task.isCancelled, preparedEntries.count == families.count else {
            return nil
        }
        return XMPPublicationPlan(
            id: UUID(),
            profile: input.profile,
            selectedItemCount: input.selectedItemCount,
            physicalFileCount: input.selectedPhysicalFileCount,
            entries: preparedEntries.sorted { $0.0 < $1.0 }.map(\.1)
        )
    }

    private static func resolveFamilies(
        _ members: [XMPStemFamilyMember],
        isCancelled: @Sendable () -> Bool,
        resolveDirectory: (@Sendable ([XMPStemFamilyMember]) throws -> [XMPSidecarFamilyPlan])?
    ) throws -> [XMPSidecarFamilyPlan] {
        try XMPSidecarResolver.resolveFolders(of: members, isCancelled: isCancelled) { members in
            do {
                return try resolveDirectory?(members)
                    ?? XMPSidecarResolver.resolve(members: members, isCancelled: isCancelled)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return members.map {
                    XMPSidecarFamilyPlan(
                        members: [$0],
                        canonicalSidecar: nil,
                        extensionQualifiedSidecars: [],
                        excludedACRCompanions: [],
                        metadata: nil,
                        disposition: .filenameCollision
                    )
                }
            }
        }
    }

    private static func preflightEntry(
        _ family: XMPSidecarFamilyPlan,
        input: XMPPublicationInput,
        store: XMPMetadataStore
    ) async -> XMPPublicationPlanEntry {
        let id = family.members.first?.mediaPath.bytes.base64EncodedString()
            ?? UUID().uuidString
        func entry(
            _ category: XMPPublicationCategory,
            _ message: String,
            sidecar: XMPExactFileSystemPath? = nil
        ) -> XMPPublicationPlanEntry {
            XMPPublicationPlanEntry(
                id: id,
                filenames: family.members.map(\.mediaPath.url.lastPathComponent).sorted(),
                canonicalSidecar: sidecar,
                category: category,
                message: message,
                bestEffortFilenames: bestEffortFilenames(of: family.members),
                applicationPacketCount: family.extensionQualifiedSidecars.count,
                excludedACRCompanionCount: family.excludedACRCompanions.count,
                canonicalSidecarExisted: sidecar?.entryExists == true
            )
        }
        switch family.disposition {
        case .unsupportedMedia:
            return entry(.unsupportedMedia, L10n.text("Video and audio files do not support XMP publication."))
        case .metadataConflict:
            var conflict = entry(
                .sameStemMetadataConflict,
                L10n.text("Files sharing this stem have different Louppe metadata and will be skipped."),
                sidecar: family.canonicalSidecar
            )
            conflict.sameStemConflict = .make(
                id: id,
                sessionGeneration: input.sessionGeneration,
                family: family,
                selectedMediaPaths: input.selectedMediaPaths
            )
            return conflict
        case .filenameCollision:
            return entry(
                .destinationCollision,
                L10n.text("More than one filesystem name resolves to this sidecar; nothing will be overwritten.")
            )
        case .publish:
            guard let path = family.canonicalSidecar,
                  let metadata = family.metadata else {
                return entry(
                    .destinationCollision,
                    L10n.text("Louppe could not determine one safe sidecar path.")
                )
            }
            do {
                let validation = try XMPPublicationSourceValidation(
                    family: family, sourceFolder: input.sourceFolder,
                    sourceFolderIdentity: input.sourceFolderIdentity
                )
                let prepared = try await store.prepareWrite(
                    path: path,
                    metadata: metadata,
                    sourceValidation: validation
                )
                if prepared.action != .alreadyCurrent {
                    try await store.requireWritable(prepared)
                }
                let message = switch prepared.action {
                case .create: L10n.text("The sidecar is ready to create.")
                case .update: L10n.text("The sidecar is ready to update.")
                case .alreadyCurrent: L10n.text("The sidecar already contains the selected Louppe metadata.")
                }
                var ready = entry(prepared.category, message)
                ready.canonicalSidecar = path
                ready.metadata = metadata
                ready.fingerprint = prepared.preflightFingerprint
                ready.sourceValidation = validation
                ready.changeCounts = prepared.changeCounts
                ready.canonicalSidecarExisted = prepared.action != .create
                return ready
            } catch {
                var failed = entry(category(for: error), error.localizedDescription, sidecar: path)
                failed.metadata = metadata
                return failed
            }
        }
    }

    /// Files whose embedded metadata other applications may prefer to a sidecar.
    static func bestEffortFilenames(of members: [XMPStemFamilyMember]) -> [String] {
        members.map(\.mediaPath.url)
            .filter { bestEffortExtensions.contains($0.pathExtension.lowercased()) }
            .map(\.lastPathComponent)
            .sorted()
    }

    private static let bestEffortExtensions: Set<String> = [
        "jpg", "jpeg", "tif", "tiff", "dng", "heic", "heif", "png",
    ]

    static func category(for error: Error) -> XMPPublicationCategory {
        if error is XMPFamilyMembership.Changed { return .externalModificationConflict }
        if error is XMPPublicationSourceChanged { return .externalModificationConflict }
        if error is DurableFileIO.DestinationChanged { return .externalModificationConflict }
        if let posix = error as? POSIXError, posix.code == .EEXIST {
            return .externalModificationConflict
        }
        if let mapping = error as? XMPFieldMappingError {
            switch mapping {
            case .ownershipConflict:
                return .externalModificationConflict
            case .invalidPacket, .serialization, .verification, .propertyMissing,
                 .namespaceCapacityExhausted:
                return .malformedXMP
            }
        }
        if let store = error as? XMPMetadataStore.StoreError {
            switch store {
            case .unsafeFileType, .missingParent:
                return .unsafeFileType
            case .fileChanged:
                return .externalModificationConflict
            case .permissionDenied:
                return .readOnlyPermissionFailure
            case .couldNotOpen(let code), .couldNotInspect(let code),
                 .couldNotRead(let code):
                return code == EACCES || code == EPERM || code == EROFS
                    ? .readOnlyPermissionFailure
                    : .malformedXMP
            case .packetTooLarge:
                return .malformedXMP
            }
        }
        return .readOnlyPermissionFailure
    }
}

enum XMPPublicationWorker {
    typealias Progress = XMPPublicationPlanner.Progress

    private struct Partial: Sendable {
        var created = 0
        var updated = 0
        var alreadyCurrent = 0
        var details: [XMPPublicationPlanEntry] = []
    }

    static func publish(
        _ plan: XMPPublicationPlan,
        cancelFlag: CancelFlag,
        progress: @escaping Progress
    ) async -> XMPPublicationResult {
        let publishable = plan.entries.filter(\.category.canPublish)
        let queue = WorkQueue(publishable)
        let reporter = SharedProgress(
            total: publishable.count,
            callback: progress
        )
        var partials: [Partial] = []
        await withTaskGroup(of: Partial.self) { group in
            let workers = min(
                XMPPublicationPlanner.concurrencyLimit,
                max(publishable.count, 1)
            )
            for _ in 0..<workers {
                group.addTask {
                    let store = XMPMetadataStore()
                    var partial = Partial()
                    while !cancelFlag.isSet, let entry = await queue.next() {
                        guard let path = entry.canonicalSidecar,
                              let metadata = entry.metadata,
                              let fingerprint = entry.fingerprint,
                              let validation = entry.sourceValidation else {
                            partial.details.append(runtimeFailure(
                                entry,
                                category: .unsafeFileType,
                                message: L10n.text("The immutable publication plan is incomplete.")
                            ))
                            reporter.advance()
                            continue
                        }
                        do {
                            let prepared = try await store.prepareWrite(
                                path: path,
                                metadata: metadata,
                                sourceValidation: validation
                            )
                            guard prepared.preflightFingerprint == fingerprint else {
                                throw XMPMetadataStore.StoreError.fileChanged
                            }
                            if cancelFlag.isSet { break }
                            switch try await store.commit(
                                prepared,
                                sourceValidation: validation,
                                isCancelled: { cancelFlag.isSet }
                            ) {
                            case .create: partial.created += 1
                            case .update: partial.updated += 1
                            case .alreadyCurrent: partial.alreadyCurrent += 1
                            }
                        } catch is CancellationError {
                            break
                        } catch {
                            partial.details.append(runtimeFailure(
                                entry,
                                category: XMPPublicationPlanner.category(for: error),
                                message: error.localizedDescription
                            ))
                        }
                        reporter.advance()
                    }
                    return partial
                }
            }
            for await partial in group { partials.append(partial) }
        }

        let preflightIssues = plan.entries.filter { !$0.category.canPublish }
        let runtimeIssues = partials.flatMap(\.details)
        let details = preflightIssues + runtimeIssues
        let conflicts = details.count(where: { $0.category.isConflict })
        let failed = details.count(where: { $0.category.isFailure })
        let skipped = details.count - conflicts - failed
        return XMPPublicationResult(
            created: partials.reduce(0) { $0 + $1.created },
            updated: partials.reduce(0) { $0 + $1.updated },
            alreadyCurrent: partials.reduce(0) { $0 + $1.alreadyCurrent },
            skipped: skipped,
            conflicts: conflicts,
            failed: failed,
            cancelled: cancelFlag.isSet,
            details: details
        )
    }

    private static func runtimeFailure(
        _ entry: XMPPublicationPlanEntry,
        category: XMPPublicationCategory,
        message: String
    ) -> XMPPublicationPlanEntry {
        var failed = entry
        failed.category = category
        failed.message = message
        return failed
    }
}
