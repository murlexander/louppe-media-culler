import AppKit
import XCTest
@testable import Louppe

/// Names macOS lists but can't open, on a real FAT image: a Windows program
/// can store a name with an unpaired UTF-16 surrogate.
@MainActor
final class UndecodableFolderNameTests: XCTestCase {
    // MARK: XMP matching beside such an entry

    /// Organize, Rename, Export XMP and recovery all match packets by listing
    /// a folder; one undecodable name in it used to fail every one of them.
    func testXMPMatchingAndRenamePlansWorkBesideUndecodableNames() async throws {
        let (images, card) = try fatCard(named: "XMP") { card in
            try FileManager.default.createDirectory(at: card.appendingPathComponent("Trip#photos"),
                                                    withIntermediateDirectories: false)
            for name in ["A.NEF", "B.NEF", "Lost#photo.NEF"] {
                try Data(name.utf8).write(to: card.appendingPathComponent(name))
            }
            try Data("edits".utf8).write(to: card.appendingPathComponent("A.xmp"))
        }
        defer { images.cleanUp() }
        XCTAssertEqual(try undecodableNames(in: card), 2, "fixture: a folder and a file")
        let a = card.appendingPathComponent("A.NEF"), b = card.appendingPathComponent("B.NEF")
        let metadata = XMPPublicationMetadata(decision: .yes, stars: .five, colorLabel: .red, profile: .universal)
        let members = try [a, b].map {
            try XMPStemFamilyMember(mediaURL: $0, metadata: metadata,
                                    scannedIdentity: FileOperationJournal.captureIdentity(at: $0))
        }
        let families = try XMPSidecarResolver.resolve(members: members)
        XCTAssertEqual(families.map(\.disposition), [.publish, .publish])
        XCTAssertNoThrow(try XMPFamilyMembership(members: [members[0]]).validate())
        // Recovery asks this before it may remove a packet.
        XCTAssertTrue(try XMPFamilyMembership.hasPossibleOwners(packet: .init(url: card.appendingPathComponent("A.xmp"))))
        XCTAssertFalse(try XMPFamilyMembership.hasPossibleOwners(packet: .init(url: card.appendingPathComponent("C.xmp"))))

        let items = try [a, b].map { url in
            PhotoItem(primaryFile: PhotoFile(id: url.lastPathComponent, url: url, captureDate: nil, cameraModel: "Sony",
                                             lensModel: nil, fileSize: 5,
                                             scannedIdentity: try FileOperationJournal.captureIdentity(at: url)))
        }
        let plan = try SourceOrganizationPlanner.makePlan(
            sourceFolder: card, selectedItems: items, familyContextItems: items,
            configuration: FileRenamingPlanner.sourceConfiguration(metadata: FileRenamingConfiguration(
                parts: [FileRenamingPart(kind: .camera, isEnabled: true)])),
            knownOriginFolderPathBytesByFileID: [:])
        XCTAssertTrue(plan.canExecute, plan.collisions.map(\.message).joined(separator: "\n"))
        XCTAssertEqual(plan.movingFileCount, 3, "both photos and the packet")
    }

    // MARK: Leaving the folder out

    /// One such folder used to fail the whole card.
    func testRestOfARealCardOpensAndNamesTheLeftOutFolders() async throws {
        let jpeg = try jpeg()
        let (images, card) = try fatCard(named: "OPEN") { card in
            for path in ["ROOT.JPG", "Day 1/IN.JPG", "Day 1/Old#ones/A.JPG", "Trip#photos/B.JPG"] {
                let file = card.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try jpeg.write(to: file)
            }
        }
        defer { images.cleanUp() }
        let store = SessionStore(persistence: SessionPersistence(
            backupDirectory: images.base.appendingPathComponent("Backup")))
        try await open(store, card, expectedItems: 2)
        XCTAssertEqual(Set(store.items.map(\.primaryFile.id)), ["ROOT.JPG", "Day%201/IN.JPG"])
        XCTAssertEqual(store.leftOutFolders, ["Day 1/Old\(unreadable)ones", "Trip\(unreadable)photos"])
        XCTAssertNil(store.scanError)
        store.closeSession()
        try await wait("closed session") { if case .welcome = store.phase { return true } else { return false } }
        XCTAssertEqual(store.leftOutFolders, [], "the notice belongs to the open review")
    }

    func testRescanAfterTheRenameClearsTheNotice() async throws {
        let fixture = try makeFixture()
        FolderScanner.extraEntriesForTesting.set([(Self.tripName, Int32(DT_DIR))], in: fixture.photos)
        let store = makeStore(fixture)
        try await open(store, fixture.photos, expectedItems: 1)
        XCTAssertEqual(store.leftOutFolders, ["Trip\(unreadable)photos"])

        FolderScanner.extraEntriesForTesting.removeAll()
        try addPhoto("Trip photos/IN.JPG", to: fixture)
        store.rescan()
        try await wait("rescanned session") { isReady(store, items: 2) }
        XCTAssertEqual(store.leftOutFolders, [])
        await finish(store)
    }

    /// Decisions made while the folder had a readable name stay saved while
    /// it is left out, with no missing-file prompt, and apply again after.
    func testSavedDecisionsInsideSurviveWhileTheFolderIsLeftOut() async throws {
        let fixture = try makeFixture()
        try addPhoto("Trip/IN.JPG", to: fixture)
        let trip = fixture.photos.appendingPathComponent("Trip")
        let held = fixture.root.appendingPathComponent("Held")
        let first = makeStore(fixture)
        try await open(first, fixture.photos, expectedItems: 2)
        first.rate(.yes, at: try index(first, id: "Trip/IN.JPG"))
        await finish(first)

        try FileManager.default.moveItem(at: trip, to: held)
        FolderScanner.extraEntriesForTesting.set([(Self.tripName, Int32(DT_DIR))], in: fixture.photos)
        let second = makeStore(fixture)
        try await open(second, fixture.photos, expectedItems: 1)
        XCTAssertEqual(second.leftOutFolders.count, 1)
        XCTAssertFalse(second.showsSessionRecoveryNotice)
        XCTAssertFalse(second.isLegacySessionMigrationConfirmationPresented)
        second.rate(.no, at: 0)
        await finish(second)
        XCTAssertEqual(try savedRatings(fixture), ["ROOT.JPG=no", "Trip/IN.JPG=yes"])

        FolderScanner.extraEntriesForTesting.removeAll()
        try FileManager.default.moveItem(at: held, to: trip)
        let third = makeStore(fixture)
        try await open(third, fixture.photos, expectedItems: 2)
        XCTAssertEqual(third.items[try index(third, id: "Trip/IN.JPG")].rating, .yes)
        XCTAssertEqual(third.items[try index(third, id: "ROOT.JPG")].rating, .no)
        await finish(third)
    }

    /// Older sessions match by filename only and can't keep a decision for a
    /// file that isn't there, so nothing may upgrade one while its files may be
    /// inside a left-out folder.
    func testOlderDecisionsInsideCanNotBeForgottenWhileTheFolderIsLeftOut() async throws {
        let fixture = try makeFixture()
        try addPhoto("Trip/IN.JPG", to: fixture)
        let saved = try await saveOlderSession(["ROOT.JPG": .yes, "Trip/IN.JPG": .no], in: fixture)
        let trip = fixture.photos.appendingPathComponent("Trip")
        let held = fixture.root.appendingPathComponent("Held")
        try FileManager.default.moveItem(at: trip, to: held)
        FolderScanner.extraEntriesForTesting.set([(Self.tripName, Int32(DT_DIR))], in: fixture.photos)

        let store = makeStore(fixture)
        store.openFolder(fixture.photos)
        try await wait("the prompt") { isReady(store, items: 1) && store.isLegacySessionMigrationConfirmationPresented }
        XCTAssertEqual(store.legacySessionMigrationMissingFileCount, 1)
        XCTAssertTrue(store.leftOutFoldersBlockLegacySessionMigration)
        store.confirmLegacySessionMigration()
        XCTAssertTrue(store.isLegacySessionMigrationConfirmationPresented, "only Close Folder answers it")
        await finish(store)
        XCTAssertEqual(try savedBytes(fixture), saved)
        store.closeLegacySessionWithoutMigrating()
        guard case .welcome = store.phase else { return XCTFail("Close Folder leaves the session") }
        await finish(store)
        XCTAssertEqual(try savedBytes(fixture), saved)

        FolderScanner.extraEntriesForTesting.removeAll()
        try FileManager.default.moveItem(at: held, to: trip)
        let after = makeStore(fixture)
        try await open(after, fixture.photos, expectedItems: 2)
        XCTAssertFalse(after.isLegacySessionMigrationConfirmationPresented)
        XCTAssertEqual(after.items[try index(after, id: "Trip/IN.JPG")].rating, .no)
        XCTAssertEqual(after.items[try index(after, id: "ROOT.JPG")].rating, .yes)
        await finish(after)
    }

    /// The alert itself, hosted offscreen: its only button is Close Folder.
    func testTheOlderDecisionsAlertOffersOnlyCloseFolder() async throws {
        let fixture = try makeFixture()
        let saved = try await saveOlderSession(["ROOT.JPG": .yes, "Trip/IN.JPG": .no], in: fixture)
        FolderScanner.extraEntriesForTesting.set([(Self.tripName, Int32(DT_DIR))], in: fixture.photos)
        let store = makeStore(fixture)
        let window = try await OffscreenRoot.mount(store)
        defer { OffscreenRoot.unmount(window) }
        store.openFolder(fixture.photos)
        try await wait("the alert") { window.attachedSheet != nil }
        let alert = try XCTUnwrap(window.attachedSheet)
        try await OffscreenRoot.settle(alert)

        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let views = descendants(try XCTUnwrap(alert.contentView)).filter { !$0.isHiddenOrHasHiddenAncestor }
        let buttons = views.compactMap { $0 as? NSButton }.filter { !$0.title.isEmpty }
        XCTAssertEqual(buttons.map(\.title), [L10n.text("Close Folder")])
        let message = LeftOutFolderText.savedDecisionsMessage(for: ["Trip\(unreadable)photos"])
        XCTAssertTrue(views.contains { ($0 as? NSTextField)?.stringValue == message })

        try XCTUnwrap(buttons.first).performClick(nil)
        try await wait("Welcome") { if case .welcome = store.phase { true } else { false } }
        await finish(store)
        XCTAssertEqual(try savedBytes(fixture), saved)
    }

    /// With every saved file present there is nothing to lose.
    func testOlderDecisionsUpgradeWhenOnlyUnsavedFilesMayBeInside() async throws {
        let fixture = try makeFixture()
        _ = try await saveOlderSession(["ROOT.JPG": .yes], in: fixture)
        FolderScanner.extraEntriesForTesting.set([(Self.tripName, Int32(DT_DIR))], in: fixture.photos)
        let store = makeStore(fixture)
        try await open(store, fixture.photos, expectedItems: 1)
        XCTAssertFalse(store.isLegacySessionMigrationConfirmationPresented)
        XCTAssertEqual(store.items[0].rating, .yes)
        XCTAssertEqual(store.leftOutFolders.count, 1)
        await finish(store)
        XCTAssertEqual(try savedRatings(fixture), ["ROOT.JPG=yes"])
    }

    /// Open as New Session replaces every saved decision. It isn't offered, and
    /// an offer made before the folder was left out no longer works.
    func testSavedDecisionsCanNotBeReplacedWhileAFolderIsLeftOut() async throws {
        for offeredBefore in [false, true] {
            let fixture = try makeFixture()
            let saved = try await saveOlderSession(["Trip/IN.JPG": .no], in: fixture, recordedIn: "/Volumes/Old card")
            func leaveOut() {
                FolderScanner.extraEntriesForTesting.set([(Self.tripName, Int32(DT_DIR))], in: fixture.photos)
            }
            if !offeredBefore { leaveOut() }
            let store = makeStore(fixture)
            store.openFolder(fixture.photos)
            try await wait("Open Anyway") { store.canOpenMismatchedSessionAnyway }
            store.openMismatchedSessionAnyway()
            if offeredBefore {
                try await wait("Open as New Session") { store.canOpenIdentityConflictAsNewSession }
                leaveOut()
                store.openIdentityConflictAsNewSession()
            }
            let message = LeftOutFolderText.savedDecisionsMessage(for: ["Trip\(unreadable)photos"])
            try await wait("the explanation") { store.scanError == message }
            XCTAssertFalse(store.canOpenIdentityConflictAsNewSession)
            XCTAssertFalse(store.canOpenMismatchedSessionAnyway)
            store.openIdentityConflictAsNewSession()
            guard case .welcome = store.phase else { return XCTFail("nothing may open") }
            await finish(store)
            XCTAssertEqual(try savedBytes(fixture), saved, "offered before: \(offeredBefore)")
            FolderScanner.extraEntriesForTesting.removeAll()
        }
    }

    func testDiscoveryLeavesOutByNameAndKeepsTheParent() throws {
        let fixture = try makeFixture()
        // Only such a folder beside `Cache` still keeps `CaptureOne` visible.
        try FileManager.default.createDirectory(at: fixture.photos.appendingPathComponent("CaptureOne/Cache"),
                                                withIntermediateDirectories: true)
        FolderScanner.extraEntriesForTesting.set([(Self.tripName, Int32(DT_DIR))],
                                                 in: fixture.photos.appendingPathComponent("CaptureOne"))
        FolderScanner.extraEntriesForTesting.set([
            (Array("Z".utf8) + Self.surrogate, Int32(DT_DIR)),
            (Array("A".utf8) + Self.surrogate, Int32(DT_UNKNOWN)),
            (Array("Catalog".utf8) + Self.surrogate + Array(".lrdata".utf8), Int32(DT_DIR)),
            (Array("File".utf8) + Self.surrogate + Array(".JPG".utf8), Int32(DT_REG)),
            (Array("Link".utf8) + Self.surrogate, Int32(DT_LNK)),
            (Array(".Hidden".utf8) + Self.surrogate, Int32(DT_DIR)),
        ], in: fixture.photos)
        let inventory = try FolderScanner.discoverInventory(fixture.photos)
        XCTAssertEqual(inventory.items.map(\.primaryFile.id), ["ROOT.JPG"])
        XCTAssertEqual(inventory.leftOutFolders,
                       ["A\(unreadable)", "CaptureOne/Trip\(unreadable)photos", "Z\(unreadable)"])
        XCTAssertEqual(Set(inventory.directories.map(\.id)), ["", "CaptureOne", "CaptureOne/Cache"])
    }

    /// The exception is the name alone; every other unreadable folder still
    /// stops the scan, and a folder holding nothing else still says why.
    func testOtherUnreadableFoldersStillFailTheScan() throws {
        let fixture = try makeFixture()
        let locked = fixture.photos.appendingPathComponent("Locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: false)
        FolderScanner.extraEntriesForTesting.set([(Self.tripName, Int32(DT_DIR))], in: fixture.photos)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        assertUnreadable(fixture.photos, named: "Locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)

        FolderScanner.extraEntriesForTesting.set([(Self.tripName, Int32(DT_DIR)), (Array("Gone".utf8), Int32(DT_DIR))],
                                                 in: fixture.photos)
        assertUnreadable(fixture.photos, named: "Gone")

        FolderScanner.extraEntriesForTesting.set([(Self.tripName, Int32(DT_DIR))], in: fixture.photos)
        try FileManager.default.removeItem(at: fixture.photos.appendingPathComponent("ROOT.JPG"))
        assertUnreadable(fixture.photos, named: "Trip\(unreadable)photos")
    }

    // MARK: Notice

    func testNoticeNamesTheFirstFolderAndCountsTheRest() {
        func plain(_ text: String) -> String {
            text.filter { !["\u{2068}", "\u{2069}", "\u{200F}"].contains($0) }
        }
        XCTAssertEqual(plain(LeftOutFoldersBanner.message(for: ["Trip"])),
            "“Trip” isn’t shown because macOS can’t read its name. Rename it on the computer that made it, then rescan.")
        XCTAssertEqual(plain(LeftOutFoldersBanner.message(for: ["Trip", "B"])),
            "“Trip” and 1 more folder aren’t shown because macOS can’t read their names. Rename them on the computer that made them, then rescan.")
        XCTAssertEqual(plain(LeftOutFoldersBanner.message(for: ["Trip", "B", "C"])),
            "“Trip” and 2 more folders aren’t shown because macOS can’t read their names. Rename them on the computer that made them, then rescan.")
        let spoken = plain(LeftOutFoldersBanner.voiceOverLabel(for: ["Trip", "B", "C"]))
        XCTAssertTrue(spoken.hasSuffix("\nTrip\nB\nC"), spoken)
        // A Latin folder name must not set an Arabic sentence's direction.
        XCTAssertTrue(LeftOutFoldersBanner.message(for: ["Trip"]).contains("“\u{2068}Trip\u{2069}”"))

        let single = L10n.Message("“\("Trip")” isn’t shown because macOS can’t read its name. Rename it on the computer that made it, then rescan.")
        for language in L10n.supportedLanguages where language != "en" {
            let one = L10n.render(single, language: language)
            XCTAssertTrue(one.contains("Trip") && !one.contains("shown"), "\(language): \(one)")
            for count in [1, 2, 3, 11, 100] {
                let more = L10n.renderPlural("“%@” and %lld more folders aren’t shown because macOS can’t read their names. Rename them on the computer that made them, then rescan.",
                                             counts: [count], arguments: ["Trip"], language: language)
                XCTAssertTrue(more.contains("Trip") && !more.contains("shown") && !more.contains("%"), "\(language): \(more)")
            }
        }
    }

    /// Names come from another computer, so they can hold anything.
    func testNamesStayOnOneLineAndTheBannerOnTwo() {
        let hostile = "Trip\n\u{7}\u{202E}gpj.\u{2067}\u{2028}\u{200F}x"
        XCTAssertEqual(LeftOutFolderText.name(hostile), "\u{2068}Trip\u{FFFD}\u{FFFD}\u{FFFD}gpj.\u{FFFD}\u{FFFD}\u{FFFD}x\u{2069}")
        XCTAssertEqual(LeftOutFolderText.shortName("Résumé 旅行 👨‍👩‍👧"), "\u{2068}Résumé 旅行 👨‍👩‍👧\u{2069}")
        let long = "DCIM/Wedding photographs from the second day in Copenhagen/Evening reception"
        XCTAssertEqual(LeftOutFolderText.shortName(long), "\u{2068}DCIM/Wedding photogr…n/Evening reception\u{2069}")
        XCTAssertEqual(LeftOutFolderText.name(long), "\u{2068}\(long)\u{2069}")

        XCTAssertFalse(LeftOutFoldersBanner.message(for: [long]).contains(long))
        XCTAssertTrue(LeftOutFoldersBanner.voiceOverLabel(for: [long]).contains(long))
        XCTAssertFalse(LeftOutFoldersBanner.voiceOverLabel(for: [hostile, long]).contains("\u{202E}"))
        let message = LeftOutFolderText.savedDecisionsMessage(for: [hostile, long] + (0..<9).map { "Folder \($0)" })
        XCTAssertTrue(message.contains(long), "the only place that names it: \(message)")
        XCTAssertFalse(message.contains("\u{202E}") || message.contains("Folder 5"), message)
        XCTAssertTrue(message.hasSuffix("\n…"), message)

        // 700 pt less the strip's margins, symbol and spacing.
        let font = NSFont.preferredFont(forTextStyle: .callout)
        func lines(_ text: String) -> Int {
            let height = (text as NSString).boundingRect(with: CGSize(width: 640, height: 10_000),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]).height
            return Int((height / NSLayoutManager().defaultLineHeight(for: font)).rounded())
        }
        let name = LeftOutFolderText.shortName(long)
        for language in L10n.supportedLanguages {
            let one = L10n.render("“\(name)” isn’t shown because macOS can’t read its name. Rename it on the computer that made it, then rescan.", language: language)
            let more = L10n.renderPlural("“%@” and %lld more folders aren’t shown because macOS can’t read their names. Rename them on the computer that made them, then rescan.",
                                         counts: [12], arguments: [name], language: language)
            XCTAssertLessThanOrEqual(lines(one), 2, "\(language): \(one)")
            XCTAssertLessThanOrEqual(lines(more), 2, "\(language): \(more)")
        }
    }

    // MARK: Fixtures

    /// A filename-only (schema 2) session in the sidecar and the backup.
    private func saveOlderSession(_ ratings: [String: Rating], in fixture: Fixture,
                                  recordedIn path: String? = nil) async throws -> [Data] {
        let session = SessionFile(version: 2, sourcePath: fixture.photos.path, scannedAt: Date(timeIntervalSince1970: 1),
            entries: ratings.sorted { $0.key < $1.key }.map {
                SessionEntry(filename: $0.key, pairedFilename: nil, rating: $0.value.rawValue, ratedAt: nil)
            })
        let result = await SessionPersistence(backupDirectory: fixture.backup).save(session, for: fixture.photos, sequence: 1)
        XCTAssertEqual(result, .savedToSidecar)
        if let path {
            let sidecar = fixture.photos.appendingPathComponent(SessionConstants.sidecarName)
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: sidecar)) as? [String: Any])
            object["sourcePath"] = path
            try JSONSerialization.data(withJSONObject: object).write(to: sidecar)
            for file in try FileManager.default.contentsOfDirectory(at: fixture.backup, includingPropertiesForKeys: nil) {
                try FileManager.default.removeItem(at: file)
            }
        }
        return try savedBytes(fixture)
    }

    /// The sidecar's bytes, then every backup's.
    private func savedBytes(_ fixture: Fixture) throws -> [Data] {
        let backups = try FileManager.default.contentsOfDirectory(at: fixture.backup, includingPropertiesForKeys: nil)
            .sorted { $0.path < $1.path }
        return try ([fixture.photos.appendingPathComponent(SessionConstants.sidecarName)] + backups).map { try Data(contentsOf: $0) }
    }

    private struct Fixture {
        let root: URL
        let photos: URL
        let backup: URL
    }

    private struct TimedOut: Error { let waitingFor: String }

    /// Three CESU-8 bytes, as macOS lists an unpaired surrogate.
    private static let surrogate: [UInt8] = [0xED, 0xA0, 0x80]
    private static let tripName = Array("Trip".utf8) + surrogate + Array("photos".utf8)
    /// How those bytes are displayed.
    private let unreadable = "\u{FFFD}\u{FFFD}\u{FFFD}"

    private func makeFixture() throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Louppe-Undecodable-\(UUID())")
        let fixture = Fixture(root: root, photos: root.appendingPathComponent("Photos"),
                              backup: root.appendingPathComponent("Backup"))
        try FileManager.default.createDirectory(at: fixture.photos, withIntermediateDirectories: true)
        try addPhoto("ROOT.JPG", to: fixture)
        addTeardownBlock {
            FolderScanner.extraEntriesForTesting.removeAll()
            try? FileManager.default.removeItem(at: root)
        }
        return fixture
    }

    private func addPhoto(_ path: String, to fixture: Fixture) throws {
        let file = fixture.photos.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try jpeg().write(to: file)
    }

    private func jpeg() throws -> Data { try ArchiveMetadataFixture.jpeg(camera: "Undecodable") }

    private func makeStore(_ fixture: Fixture) -> SessionStore {
        SessionStore(persistence: SessionPersistence(backupDirectory: fixture.backup),
                     saveTrailingDelay: 0.05, saveMaximumDelay: 0.25)
    }

    private func isReady(_ store: SessionStore, items: Int) -> Bool {
        guard case .ready = store.phase else { return false }
        return !store.isSessionTransitioning && store.items.count == items
    }

    private func open(_ store: SessionStore, _ folder: URL, expectedItems: Int) async throws {
        store.openFolder(folder)
        try await wait("ready session with \(expectedItems) items") { isReady(store, items: expectedItems) }
        let idle = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(idle)
    }

    private func finish(_ store: SessionStore) async {
        let result = await store.saveSessionForTermination()
        XCTAssertTrue(result == nil || result == .savedToSidecar, "\(String(describing: result))")
        let idle = await store.waitForPersistenceIdleForTesting()
        XCTAssertTrue(idle)
    }

    private func index(_ store: SessionStore, id: String) throws -> Int {
        try XCTUnwrap(store.items.firstIndex { $0.primaryFile.id == id }, "missing \(id)")
    }

    private func savedRatings(_ fixture: Fixture) throws -> [String] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let session = try decoder.decode(SessionFile.self, from: Data(
            contentsOf: fixture.photos.appendingPathComponent(SessionConstants.sidecarName)))
        return session.entries.map { "\($0.filename)=\($0.rating)" }.sorted()
    }

    private func wait(_ description: String, until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !predicate() {
            guard ContinuousClock.now < deadline else { throw TimedOut(waitingFor: description) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func assertUnreadable(_ folder: URL, named name: String, line: UInt = #line) {
        XCTAssertThrowsError(try FolderScanner.discoverInventory(folder), line: line) { error in
            guard case .unreadableFolder(let url, _)? = error as? FolderScanner.ScanError else {
                return XCTFail("\(error)", line: line)
            }
            let path = FolderScanner.displayPathIfNotUnicode(url) ?? url.path
            XCTAssertTrue(path.hasSuffix("/" + name), path, line: line)
        }
    }

    private func fatCard(named name: String, populate: (URL) throws -> Void) throws -> (DisposableImages, URL) {
        let images = try DisposableImages(named: "Undecodable\(name)")
        do {
            return (images, try images.attachFATWithUnpairedSurrogates(name: "LOUPPE\(name)", populate: populate))
        } catch let error as NSError where error.domain == "DisposableImages" {
            images.cleanUp()
            throw XCTSkip("hdiutil unavailable: \(error.localizedDescription)")
        } catch {
            images.cleanUp()
            throw error
        }
    }

    /// Visible directory entries whose name isn't UTF-8.
    private func undecodableNames(in folder: URL) throws -> Int {
        let stream = try XCTUnwrap(opendir(folder.path))
        defer { closedir(stream) }
        var count = 0
        while let entry = readdir(stream) {
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { Array($0.prefix(length)) }
            if name.first != UInt8(ascii: "."), String(bytes: name, encoding: .utf8) == nil { count += 1 }
        }
        return count
    }
}
