import Darwin
import Foundation

enum XMPPublicationCategory: String, CaseIterable, Sendable {
    case create
    case update
    case alreadyCurrent
    case unsupportedMedia
    case crossFolderPair
    case sameStemMetadataConflict
    case destinationCollision
    case malformedXMP
    case readOnlyPermissionFailure
    case unsafeFileType
    case externalModificationConflict

    var label: String {
        switch self {
        case .create: return L10n.text("Create")
        case .update: return L10n.text("Update")
        case .alreadyCurrent: return L10n.text("Already current")
        case .unsupportedMedia: return L10n.text("Unsupported media")
        case .crossFolderPair: return L10n.text("Cross-folder pair sidecars skipped")
        case .sameStemMetadataConflict: return L10n.text("Same-stem metadata conflict")
        case .destinationCollision: return L10n.text("Destination collision")
        case .malformedXMP: return L10n.text("Malformed XMP")
        case .readOnlyPermissionFailure: return L10n.text("Read-only or permission failure")
        case .unsafeFileType: return L10n.text("Symlink or unsafe file type")
        case .externalModificationConflict: return L10n.text("External modification conflict")
        }
    }

    var canPublish: Bool {
        self == .create || self == .update || self == .alreadyCurrent
    }

    var isConflict: Bool {
        self == .sameStemMetadataConflict
            || self == .destinationCollision
            || self == .externalModificationConflict
    }

    var isFailure: Bool {
        self == .malformedXMP
            || self == .readOnlyPermissionFailure
            || self == .unsafeFileType
    }
}

struct XMPPublicationChangeCounts: Equatable, Sendable {
    var stars = 0
    var colors = 0
    var flags = 0
    var keywords = 0

    static func + (
        lhs: XMPPublicationChangeCounts,
        rhs: XMPPublicationChangeCounts
    ) -> XMPPublicationChangeCounts {
        XMPPublicationChangeCounts(
            stars: lhs.stars + rhs.stars,
            colors: lhs.colors + rhs.colors,
            flags: lhs.flags + rhs.flags,
            keywords: lhs.keywords + rhs.keywords
        )
    }
}

enum XMPMetadataDimension: String, CaseIterable, Hashable, Sendable {
    case decision
    case stars
    case color
}

/// One same-name conflict. SessionStore applies a resolution by file ID and scan
/// identity, never by path.
struct XMPSameStemConflictDescriptor: Equatable, Sendable, Identifiable {
    enum Role: String, Equatable, Sendable {
        case raw
        /// The RAW's same-stem companion: JPEG, HEIF or JPEG XL.
        case jpeg
        case other
    }

    enum Ineligibility: Equatable, Sendable {
        case ambiguousFamily
        case unsupportedMembers
        case missingSessionIdentity
    }

    enum ResolutionEligibility: Equatable, Sendable {
        case eligible
        case ineligible(Ineligibility)
    }

    struct Member: Equatable, Sendable, Identifiable {
        let id: String
        let exactPath: XMPExactFileSystemPath
        let role: Role
        let metadata: PhotoFileMetadataSnapshot
        let scannedIdentity: FileOperationJournal.FileIdentity
        let wasSelectedForExport: Bool

        var filename: String { exactPath.url.lastPathComponent }
    }

    let id: String
    let sessionGeneration: UInt64
    let members: [Member]
    let differingDimensions: Set<XMPMetadataDimension>
    let resolutionEligibility: ResolutionEligibility

    var rawMember: Member? { members.first(where: { $0.role == .raw }) }
    var jpegMember: Member? { members.first(where: { $0.role == .jpeg }) }

    /// Checked again before ratings change, so that a malformed request can't pick
    /// the wrong winner.
    var isStructurallyResolvable: Bool {
        guard resolutionEligibility == .eligible,
              members.count == 2,
              members.count(where: { $0.role == .raw }) == 1,
              members.count(where: { $0.role == .jpeg }) == 1,
              let raw = rawMember,
              let jpeg = jpegMember,
              raw.id != jpeg.id,
              raw.exactPath != jpeg.exactPath,
              raw.metadata.fileID == raw.id,
              jpeg.metadata.fileID == jpeg.id,
              FolderScanner.rawExtensions.contains(
                raw.exactPath.url.pathExtension.lowercased()
              ),
              FolderScanner.isRAWCompanionExtension(
                jpeg.exactPath.url.pathExtension
              ) else { return false }

        var actualDifferences: Set<XMPMetadataDimension> = []
        if raw.metadata.rating != jpeg.metadata.rating {
            actualDifferences.insert(.decision)
        }
        if raw.metadata.starRating != jpeg.metadata.starRating {
            actualDifferences.insert(.stars)
        }
        if raw.metadata.colorLabel != jpeg.metadata.colorLabel {
            actualDifferences.insert(.color)
        }
        return !actualDifferences.isEmpty
            && actualDifferences == differingDimensions
    }

    static func make(
        id: String,
        sessionGeneration: UInt64,
        family: XMPSidecarFamilyPlan,
        selectedMediaPaths: Set<XMPExactFileSystemPath>
    ) -> XMPSameStemConflictDescriptor {
        let completeMembers = family.members.compactMap { member -> Member? in
            guard let fileID = member.sessionFileID,
                  let metadata = member.sessionMetadata,
                  let identity = member.scannedIdentity else { return nil }
            let ext = member.mediaPath.url.pathExtension.lowercased()
            let role: Role
            if FolderScanner.rawExtensions.contains(ext) {
                role = .raw
            } else if FolderScanner.isRAWCompanionExtension(ext) {
                role = .jpeg
            } else {
                role = .other
            }
            return Member(
                id: fileID,
                exactPath: member.mediaPath,
                role: role,
                metadata: metadata,
                scannedIdentity: identity,
                wasSelectedForExport: selectedMediaPaths.contains(
                    member.mediaPath
                )
            )
        }.sorted {
            $0.exactPath.bytes.lexicographicallyPrecedes($1.exactPath.bytes)
        }

        let eligibility: ResolutionEligibility
        if completeMembers.count != family.members.count {
            eligibility = .ineligible(.missingSessionIdentity)
        } else if completeMembers.count != 2 {
            eligibility = .ineligible(.ambiguousFamily)
        } else if completeMembers.count(where: { $0.role == .raw }) != 1
                    || completeMembers.count(where: { $0.role == .jpeg }) != 1 {
            eligibility = .ineligible(.unsupportedMembers)
        } else {
            eligibility = .eligible
        }

        var differing: Set<XMPMetadataDimension> = []
        if let first = completeMembers.first {
            if completeMembers.dropFirst().contains(where: {
                $0.metadata.rating != first.metadata.rating
            }) { differing.insert(.decision) }
            if completeMembers.dropFirst().contains(where: {
                $0.metadata.starRating != first.metadata.starRating
            }) { differing.insert(.stars) }
            if completeMembers.dropFirst().contains(where: {
                $0.metadata.colorLabel != first.metadata.colorLabel
            }) { differing.insert(.color) }
        }
        return XMPSameStemConflictDescriptor(
            id: id,
            sessionGeneration: sessionGeneration,
            members: completeMembers,
            differingDimensions: differing,
            resolutionEligibility: eligibility
        )
    }
}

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
            var info = Darwin.stat()
            guard member.path.withFileSystemRepresentation({ Darwin.lstat($0, &info) }) == 0,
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

struct XMPPublicationPlanEntry: Equatable, Sendable, Identifiable {
    let id: String
    let filenames: [String]
    var canonicalSidecar: XMPExactFileSystemPath?
    var metadata: XMPPublicationMetadata?
    var category: XMPPublicationCategory
    var message: String
    var fingerprint: XMPPreflightFingerprint?
    var changeCounts = XMPPublicationChangeCounts()
    let bestEffortFilenames: [String]
    let applicationPacketCount: Int
    let excludedACRCompanionCount: Int
    var sameStemConflict: XMPSameStemConflictDescriptor?
    var sourceValidation: XMPPublicationSourceValidation?
    /// A failed *create* carries a path too, so the path can't answer this.
    var canonicalSidecarExisted: Bool
}

struct XMPPublicationPlan: Equatable, Sendable {
    let id: UUID
    let profile: XMPApplicationProfile
    let selectedItemCount: Int
    let physicalFileCount: Int
    let entries: [XMPPublicationPlanEntry]

    var publishableCount: Int {
        entries.count(where: { $0.category.canPublish })
    }

    var existingRecognizedSidecarCount: Int {
        entries.count(where: \.canonicalSidecarExisted)
    }

    var bestEffortFilenames: [String] {
        Array(Set(entries.flatMap(\.bestEffortFilenames))).sorted()
    }

    var applicationPacketCount: Int {
        entries.reduce(0) { $0 + $1.applicationPacketCount }
    }

    var excludedACRCompanionCount: Int {
        entries.reduce(0) { $0 + $1.excludedACRCompanionCount }
    }

    var changeCounts: XMPPublicationChangeCounts {
        entries.reduce(XMPPublicationChangeCounts()) {
            $0 + $1.changeCounts
        }
    }

    func count(_ category: XMPPublicationCategory) -> Int {
        entries.count(where: { $0.category == category })
    }

    var resolvableSameStemConflicts: [XMPSameStemConflictDescriptor] {
        entries.compactMap(\.sameStemConflict).filter {
            $0.isStructurallyResolvable
        }
    }
}

struct XMPPublicationResult: Equatable, Sendable {
    let created: Int
    let updated: Int
    let alreadyCurrent: Int
    let skipped: Int
    let conflicts: Int
    let failed: Int
    let cancelled: Bool
    let details: [XMPPublicationPlanEntry]

    var completed: Int { created + updated + alreadyCurrent }
    var isClean: Bool {
        !cancelled && skipped == 0 && conflicts == 0 && failed == 0
    }
}

struct XMPPublicationInput: Sendable {
    let sourceFolder: URL?
    let sourceFolderIdentity: SessionPersistence.SourceFolderIdentity?
    let sessionGeneration: UInt64
    let selectedItemCount: Int
    let selectedPhysicalFileCount: Int
    let selectedMediaPaths: Set<XMPExactFileSystemPath>
    let members: [XMPStemFamilyMember]
    let profile: XMPApplicationProfile

    init(
        items: [PhotoItem],
        familyContextItems: [PhotoItem]? = nil,
        sessionGeneration: UInt64 = 0,
        sourceFolder: URL? = nil,
        sourceFolderIdentity: SessionPersistence.SourceFolderIdentity? = nil,
        profile: XMPApplicationProfile,
        visibleDecisionKeywords: Bool,
        allowExternalLabelReplacement: Bool = false
    ) throws {
        self.sessionGeneration = sessionGeneration
        self.sourceFolder = sourceFolder
        self.sourceFolderIdentity = sourceFolderIdentity
        if sourceFolder != nil && sourceFolderIdentity == nil {
            throw XMPPublicationSourceChanged()
        }
        selectedItemCount = items.count
        let selectedFiles = items.flatMap(\.individualFiles)
        selectedPhysicalFileCount = selectedFiles.count(where: {
            $0.mediaKind == .photo
        })
        selectedMediaPaths = try Set(selectedFiles.map {
            try XMPExactFileSystemPath(url: $0.url)
        })
        self.profile = profile
        // A sidecar describes every file with its stem, so take the whole
        // session; planning keeps the families that touch the selection.
        let context = familyContextItems ?? items
        members = try context.flatMap {
            try $0.xmpFamilyMembers(
                profile: profile,
                visibleDecisionKeywords: visibleDecisionKeywords,
                allowExternalLabelRemoval: allowExternalLabelReplacement
            )
        }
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
