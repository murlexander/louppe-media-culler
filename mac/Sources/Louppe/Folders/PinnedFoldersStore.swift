import AppKit
import Combine

/// Child views observe this owner directly; SessionStore need not forward its
/// publications. Inject a worker or storageDirectory for isolated session tests.
@MainActor
final class PinnedFoldersStore: ObservableObject {
    @Published private(set) var folders: [PinnedFolder] = []
    @Published private(set) var statusMessage: String?
    @Published private(set) var isWorking = false
    /// The pin whose folder hasn't answered yet. Only its row waits: opening
    /// another folder, locating or unpinning takes over from it.
    @Published private(set) var openingPinID: UUID?
    private var openingRequest: UUID?
    /// True while the first check may still be quick. Welcome keeps room for
    /// unchecked pins but doesn't show them yet, so a pin on a drive that isn't
    /// connected doesn't look ready for an instant at launch.
    @Published private(set) var awaitsFirstCheck = true
    private let persistence: PinnedFoldersPersistence
    private var revision: UInt64 = 0
    private var activeRequests = 0
    private var observations: [AnyCancellable] = []
    private var scheduledRefresh: Task<Void, Never>?
    /// A failed request's message. A refresh already running when it appeared
    /// keeps it, and so does the check a failed open asks for.
    private var requestFailure: String?
    /// Mount, unmount and rename events, after the pin list refresh is scheduled.
    let volumeEvents = PassthroughSubject<PinnedFolderVolumeEvent, Never>()

    static var defaultStorageDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.alexandermarkin.louppe", isDirectory: true)
    }

    init(storageDirectory: URL? = nil,
         persistence: PinnedFoldersPersistence? = nil,
         observesSystemChanges: Bool = true) {
        let directory = storageDirectory ?? Self.defaultStorageDirectory
        // Only the app's own pin document protects the shared metadata cache.
        let protects = directory.standardizedFileURL.path == Self.defaultStorageDirectory.standardizedFileURL.path
        self.persistence = persistence ?? PinnedFoldersPersistence(storageDirectory: directory,
            archiveMetadataProtection: protects ? ArchiveMetadataIndex.defaultDirectory : nil)
        if observesSystemChanges {
            let workspace = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                         NSWorkspace.didRenameVolumeNotification] {
                observations.append(workspace.publisher(for: name).sink { [weak self] notification in
                    let event = PinnedFolderVolumeEvent(notification)
                    Task { @MainActor [weak self] in
                        self?.scheduleRefresh()
                        if let event { self?.volumeEvents.send(event) }
                    }
                })
            }
            observations.append(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
                .sink { [weak self] _ in Task { @MainActor [weak self] in self?.scheduleRefresh() } })
            Task { [weak self] in await self?.publishStoredFolders() }
            scheduleRefresh()
        }
    }

    /// A folder opened right after launch must know it is pinned, even while
    /// the first check waits for a server that doesn't answer.
    private func publishStoredFolders() async {
        if awaitsFirstCheck {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                self?.endFirstCheckWait()
            }
        }
        guard revision == 0 else { return }
        apply(await persistence.storedFolders())
    }

    private func endFirstCheckWait() {
        if awaitsFirstCheck { awaitsFirstCheck = false }
    }

    private func scheduleRefresh() {
        scheduledRefresh?.cancel()
        scheduledRefresh = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            await self?.refresh()
        }
    }

    func refresh() async {
        requestFailure = nil
        await checkPins()
    }

    /// Shows what each pin's check found as soon as it ends.
    private func checkPins() async {
        await publishStoredFolders()
        apply(await persistence.refresh { [weak self] in await self?.apply($0) })
        endFirstCheckWait()
    }

    private func report(_ message: String) {
        requestFailure = message
        statusMessage = message
    }

    #if LOUPPE_TEST_SEAMS
    /// Stands in for the workspace observers above.
    func noteVolumeEventForTesting(_ event: PinnedFolderVolumeEvent) { volumeEvents.send(event) }
    #endif

    /// Silent: no status message, no working state and no published snapshot.
    func preparationAccess(id: UUID) async -> PinnedFolderPreparationAccess? {
        try? await persistence.accessForPreparation(id: id)
    }

    @discardableResult
    func pinSelectedFolder(url: URL) async -> UUID? {
        beginRequest()
        defer { endRequest() }
        do {
            let (id, snapshot) = try await persistence.pinSelectedFolder(url: url)
            apply(snapshot)
            return id
        } catch { report(error.localizedDescription); return nil }
    }

    @discardableResult
    func pin(url: URL, expectedIdentity: PinnedFolderIdentity) async -> UUID? {
        beginRequest()
        defer { endRequest() }
        do {
            let (id, snapshot) = try await persistence.pin(url: url, expectedIdentity: expectedIdentity)
            apply(snapshot)
            return id
        } catch { report(error.localizedDescription); return nil }
    }

    @discardableResult
    func unpin(id: UUID) async -> Bool {
        if openingPinID == id { endOpening() }
        beginRequest()
        defer { endRequest() }
        do { apply(try await persistence.unpin(id: id)); return true }
        catch { report(error.localizedDescription); return false }
    }

    func prepareOpen(id: UUID, reconnectingWith url: URL? = nil) async -> PinnedFolderOpenRequest? {
        let opening = UUID()
        openingRequest = opening
        openingPinID = id
        beginRequest()
        defer {
            endRequest()
            if openingRequest == opening { endOpening() }
        }
        do {
            let (request, snapshot) = try await persistence.prepareOpen(id: id, reconnectingWith: url)
            apply(snapshot)
            return openingRequest == opening ? request : nil
        } catch {
            guard openingRequest == opening else { return nil }
            report(error.localizedDescription)
            Task { await checkPins() }
            return nil
        }
    }

    @discardableResult
    func savePosition(_ position: PinnedFolderPosition, for identity: PinnedFolderIdentity) async -> Bool {
        do { _ = try await persistence.savePosition(position, for: identity); return true }
        catch { report(error.localizedDescription); return false }
    }

    /// Silent: no status message or published snapshot; never on the main actor.
    nonisolated func nestedSessionGrants() async -> [NestedSessionGrant] {
        await persistence.nestedSessionGrants()
    }

    func position(for identity: PinnedFolderIdentity) async -> PinnedFolderPosition? {
        do { return try await persistence.position(for: identity) }
        catch { report(error.localizedDescription); return nil }
    }

    private func apply(_ snapshot: PinnedFoldersPersistence.Snapshot) {
        guard snapshot.revision >= revision else { return }
        revision = snapshot.revision
        // Most checks change nothing, and each one publishes.
        if folders != snapshot.folders { folders = snapshot.folders }
        let message = snapshot.message ?? requestFailure
        if statusMessage != message { statusMessage = message }
    }

    func reportPositionFailure() { report(PinnedFolderError.invalidPosition.localizedDescription) }

    private func beginRequest() {
        activeRequests += 1
        isWorking = true
        statusMessage = nil
        requestFailure = nil
    }
    private func endOpening() {
        openingRequest = nil
        openingPinID = nil
    }
    private func endRequest() { activeRequests -= 1; isWorking = activeRequests > 0 }
}
