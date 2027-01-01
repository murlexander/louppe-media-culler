import Darwin
import Foundation
import XCTest
@testable import Louppe

/// What a walk must find in folders whose contents each test lists itself:
/// saved decisions key on these IDs, URLs and identities, so any drift would
/// silently detach a photographer's ratings.
final class FolderScannerDiscoveryEquivalenceTests: XCTestCase {
    private typealias Discovery = (URL, RawJPEGPairingMode) throws -> FolderScanner.Inventory

    /// Both scanners, until the FileManager enumerator is deleted.
    private let scanners: [(name: String, discover: Discovery)] = [
        ("walk", { try FolderScanner.discoverInventory($0, pairingMode: $1) }),
        ("enumerator", { try FolderScanner.legacyEnumeratorInventoryForTesting($0, pairingMode: $1) }),
        ("enumerator, old pairing", {
            try FolderScanner.legacyEnumeratorInventoryForTesting($0, pairingMode: $1, usesLegacyPairing: true)
        }),
    ]
    private var roots: [URL] = []

    override func tearDownWithError() throws {
        for root in roots {
            // Restore permissions and flags so cleanup can remove everything.
            if let walker = FileManager.default.enumerator(atPath: root.path) {
                for case let relative as String in walker {
                    let path = root.appendingPathComponent(relative).path
                    chmod(path, 0o755)
                }
            }
            chmod(root.path, 0o755)
            try? FileManager.default.removeItem(at: root)
        }
        roots.removeAll()
    }

    // MARK: Names, identities and pairs

    func testAdversarialNamesHiddenEntriesLinksPackagesAndPairs() throws {
        let root = try makeRoot()
        let tree = try buildAdversarialTree(at: root)
        XCTAssertEqual(tree.pairs.count, 3)
        try assertFinds(tree, in: root)
    }

    /// Counters repeat across the sessions of an archive, so most stems are
    /// ambiguous and only some of its RAW files may pair.
    func testArchiveShapedFolderPairsOnlyUnambiguousNames() throws {
        let root = try makeRoot()
        let tree = try buildAdversarialTree(at: root) + buildArchiveShapedTree(at: root, sessions: 48)
        XCTAssertGreaterThan(tree.files.count, 1_000, "large enough for parallel construction")
        XCTAssertGreaterThan(tree.pairs.count, 20)
        try assertFinds(tree, in: root)
        // Projection between modes uses the same pairing.
        let separate = try FolderScanner.discoverInventory(root, pairingMode: .separate)
        let projected = try FolderScanner.projectPairingMode(.together, from: separate.items, root: root,
                                                             loadMissingMetadata: false)
        let reference = FolderScanner.sortItems(try FolderScanner.discoverInventory(root, pairingMode: .together).items)
        XCTAssertEqual(projected.items.map(\.id), reference.map(\.id))
        XCTAssertEqual(projected.items.map { $0.pairedFile?.id }, reference.map { $0.pairedFile?.id })
    }

    /// However the folder is spelled, its files have their physical URLs. Under
    /// any other spelling than the physical one, IDs hold accents decomposed.
    func testRootSpellingsFindTheSamePhysicalFiles() throws {
        let root = try makeRoot()
        let tree = try buildAdversarialTree(at: root)
        let physical = root.path
        let logical = physical.hasPrefix("/private/tmp/") ? String(physical.dropFirst("/private".count)) : physical
        let upper = (physical as NSString).deletingLastPathComponent + "/"
            + root.lastPathComponent.uppercased()
        for spelling in [
            URL(fileURLWithPath: physical, isDirectory: true),
            URL(fileURLWithPath: physical, isDirectory: false),
            URL(fileURLWithPath: logical, isDirectory: true),
            URL(fileURLWithPath: logical + "/./"),
            URL(fileURLWithPath: upper, isDirectory: true),
            URL(fileURLWithPath: physical + "/shoot/.."),
        ] {
            try assertFinds(tree, in: root, openedAs: spelling, context: spelling.absoluteString)
        }
    }

    func testRandomNanosecondTimestampsAndSizesMatchFoundationResourceValues() throws {
        let root = try makeRoot()
        var generator = SystemRandomNumberGenerator()
        // exFAT and FAT store dates from 1980 onward.
        let earliest = fixtureParent == "/private/tmp" ? -400_000_000 : 400_000_000
        for index in 0..<400 {
            let path = root.appendingPathComponent("T\(index).JPG").path
            try Data(repeating: 1, count: index % 13).write(to: URL(fileURLWithPath: path))
            var times = [
                timespec(tv_sec: Int.random(in: earliest...2_100_000_000, using: &generator),
                         tv_nsec: Int.random(in: 0..<1_000_000_000, using: &generator)),
                timespec(tv_sec: Int.random(in: earliest...2_100_000_000, using: &generator),
                         tv_nsec: Int.random(in: 0..<1_000_000_000, using: &generator)),
            ]
            XCTAssertEqual(utimensat(AT_FDCWD, path, &times, 0), 0)
            var request = attrlist()
            request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
            request.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
            var birth = timespec(tv_sec: Int.random(in: earliest...2_100_000_000, using: &generator),
                                 tv_nsec: Int.random(in: 0..<1_000_000_000, using: &generator))
            XCTAssertEqual(setattrlist(path, &request, &birth, MemoryLayout<timespec>.size, 0), 0)
        }
        try assertFinds(Tree(files: (0..<400).map { "T\($0).JPG" }), in: root)
    }

    func testDeepNestingAndManyFoldersKeepTheOrderOnDisk() throws {
        let root = try makeRoot()
        var tree = Tree()
        var deep = root
        for level in 0..<48 {
            deep.appendPathComponent("level \(level)", isDirectory: true)
            tree.files.append((0...level).map { "level%20\($0)/" }.joined() + "D\(level).NEF")
            try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
            try Data().write(to: deep.appendingPathComponent("D\(level).NEF"))
        }
        for folder in 0..<60 {
            let wide = root.appendingPathComponent("wide-\(folder)", isDirectory: true)
            try FileManager.default.createDirectory(at: wide.appendingPathComponent("empty"),
                                                    withIntermediateDirectories: true)
            tree.emptyFolders.append("wide-\(folder)/empty")
            for file in 0..<(folder % 7) {
                tree.files.append("wide-\(folder)/W\(folder)-\(file).JPG")
                try Data().write(to: wide.appendingPathComponent("W\(folder)-\(file).JPG"))
            }
        }
        for _ in 0..<5 { try assertFinds(tree, in: root) }
    }

    // MARK: Errors

    func testUnreadableSubfoldersAndRootsAreNamedInTheError() throws {
        let fm = FileManager.default
        for permissions: mode_t in [0o000, 0o100, 0o400] {
            let root = try makeRoot()
            try fm.createDirectory(at: root.appendingPathComponent("A/Locked"), withIntermediateDirectories: true)
            try Data().write(to: root.appendingPathComponent("A/Locked/x.jpg"))
            try Data().write(to: root.appendingPathComponent("A/ok.jpg"))
            XCTAssertEqual(chmod(root.appendingPathComponent("A/Locked").path, permissions), 0)
            try assertUnreadable(root, names: root.path + "/A/Locked", NSFileReadNoPermissionError, EACCES,
                                 otherwise: Tree(files: ["A/Locked/x.jpg", "A/ok.jpg"]),
                                 context: "subfolder \(String(permissions, radix: 8))")

            let lockedRoot = try makeRoot()
            try fm.createDirectory(at: lockedRoot.appendingPathComponent("A"), withIntermediateDirectories: true)
            try Data().write(to: lockedRoot.appendingPathComponent("A/x.jpg"))
            XCTAssertEqual(chmod(lockedRoot.path, permissions), 0)
            try assertUnreadable(lockedRoot, names: lockedRoot.path, NSFileReadNoPermissionError, EACCES,
                                 otherwise: Tree(files: ["A/x.jpg"]), context: "root \(String(permissions, radix: 8))")
        }
    }

    func testSymbolicLinkAndFileRootsAreNotFolders() throws {
        let target = try makeRoot()
        try Data().write(to: target.appendingPathComponent("A.JPG"))
        let holder = try makeRoot()
        let link = holder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let file = target.appendingPathComponent("A.JPG")
        for (root, context) in [(URL(fileURLWithPath: link.path, isDirectory: true), "link root"),
                                (URL(fileURLWithPath: link.path, isDirectory: false), "link root, no slash"),
                                (file, "file root")] {
            try assertUnreadable(root, names: root.path, NSFileReadUnknownError, ENOTDIR, context: context)
        }
    }

    func testMissingRootFailsBeforeTraversal() throws {
        let missing = try makeRoot().appendingPathComponent("missing", isDirectory: true)
        var expected: Error?
        XCTAssertThrowsError(try FileOperationJournal.captureIdentity(at: missing)) { expected = $0 }
        for scanner in scanners {
            XCTAssertThrowsError(try scanner.discover(missing, .separate), scanner.name) {
                XCTAssertEqual(String(reflecting: $0), expected.map(String.init(reflecting:)), scanner.name)
            }
        }
    }

    // MARK: Cancellation, progress, hooks

    func testCancellationDuringTheWalkStopsWithCancellationError() throws {
        let root = try makeRoot()
        for folder in 0..<40 {
            let url = root.appendingPathComponent("f\(folder)")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            for file in 0..<30 { try Data().write(to: url.appendingPathComponent("\(file).JPG")) }
        }
        let polls = DiscoveryPollCounter()
        XCTAssertThrowsError(try FolderScanner.discoverInventory(root, isCancelled: { polls.increment() > 2 })) {
            XCTAssertTrue($0 is CancellationError, String(describing: $0))
        }
        let flag = CancelFlag()
        XCTAssertThrowsError(try FolderScanner.discoverInventory(root, isCancelled: { flag.isSet },
            progress: { _ in flag.set() })) {
            XCTAssertTrue($0 is CancellationError, String(describing: $0))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(".louppe_session.json").path))
    }

    func testProgressIsCoalescedMonotonicAndFinalAndRecorderMatches() throws {
        let root = try makeRoot()
        for folder in 0..<12 {
            let url = root.appendingPathComponent("f\(folder)")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            for file in 0..<53 { try Data().write(to: url.appendingPathComponent("\(file).JPG")) }
        }
        var reported: [Int] = []
        let recorder = SessionOpeningRecorder()
        let inventory = try FolderScanner.discoverInventory(root, recorder: recorder, progress: { reported.append($0) })
        XCTAssertEqual(inventory.physicalFileCount, 636)
        XCTAssertEqual(reported.last, 636)
        XCTAssertEqual(reported, reported.sorted())
        XCTAssertTrue(reported.dropLast().allSatisfy { $0 % 25 == 0 && $0 > 0 }, "\(reported)")
    }

    func testHookSeesEveryIncludedFolderAndMediaFileInTheOrderOnDisk() throws {
        let root = try makeRoot()
        let tree = try buildAdversarialTree(at: root)
        var seen: [URL] = []
        _ = try FolderScanner.discoverInventory(root, beforeEnumeratingURLForTesting: { seen.append($0) })
        let ids = seen.map { url in
            let id = FolderScanner.relativeFileIdentity(of: url, under: root)
            return url.hasDirectoryPath ? String(id.dropLast()) : id
        }
        XCTAssertEqual(ids, try inOrderOnDisk(tree, in: root))
    }

    // MARK: App-managed cache folders

    func testCaptureOneCacheAndLightroomDataFoldersAreSkippedOnlyWithEvidence() throws {
        let root = try makeRoot()
        let fm = FileManager.default
        func file(_ path: String) throws {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path.utf8).write(to: url)
        }
        func folder(_ path: String) throws {
            try fm.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        // Capture One session: originals stay, the app's cache folder goes.
        try file("session/Capture/S1.NEF")
        try file("session/Capture/S1.JPG")
        try file("session/Capture/CaptureOne/Cache/Proxies/S1.NEF.cop")
        try file("session/Capture/CaptureOne/Cache/Thumbnails/P1.JPG")
        try file("session/Capture/CaptureOne/Settings153/S1.NEF.cos")
        try file("session/Capture/CaptureOne/.DS_Store")
        try file("session/Selects/S2.JPG")
        try file("session/Output/CaptureOne/Cache/P2.tif")
        try file("session/session.cosessiondb")
        // Case-insensitive name, Settings with digits only.
        try file("lower/captureone/Settings1680/P3.dng")
        // User folders that share the name are kept.
        try file("user1/CaptureOne/U1.JPG")
        try file("user1/CaptureOne/Cache/U2.JPG")
        try folder("user2/CaptureOne")
        try file("user3/CaptureOne/SettingsBackup/U3.JPG")
        try file("user4/CaptureOne/Cache.JPG")
        try file("user5/CaptureOne/notes.txt")
        try folder("user5/CaptureOne/Cache")
        // Lightroom Classic data folders, any case.
        try file("lr/Catalog Smart Previews.lrdata/A/B/L1.dng")
        try file("lr/Catalog Previews.LRDATA/L2.JPG")
        try file("lr/Catalog.lrcat")
        try file("lr/notes.lrdata.txt")

        let new = try FolderScanner.discoverInventory(root)
        let skipped = ["session/Capture/CaptureOne", "session/Output/CaptureOne", "lower/captureone",
                       "lr/Catalog%20Smart%20Previews.lrdata", "lr/Catalog%20Previews.LRDATA"]
        let ids = Set(new.items.flatMap(\.individualFiles).map(\.id))
        XCTAssertEqual(ids, ["session/Capture/S1.NEF", "session/Capture/S1.JPG", "session/Selects/S2.JPG",
                             "user1/CaptureOne/U1.JPG", "user1/CaptureOne/Cache/U2.JPG",
                             "user3/CaptureOne/SettingsBackup/U3.JPG", "user4/CaptureOne/Cache.JPG",
                             "user5/CaptureOne/notes.txt", "lr/notes.lrdata.txt"])
        let folders = Set(new.directories.map(\.id))
        XCTAssertTrue(folders.isDisjoint(with: skipped))
        XCTAssertTrue(folders.isSuperset(of: ["user2/CaptureOne", "user5/CaptureOne/Cache", "session/Output"]))
        try FolderScanner.validateDirectories(in: new)
    }

    func testAppManagedFolderRuleIsSmallAndExplicit() {
        let c1: [(name: String, isDirectory: Bool)] = [("Cache", true), ("Settings153", true)]
        XCTAssertTrue(FolderScanner.isAppManagedCacheFolder(name: "CaptureOne", visibleChildren: c1))
        XCTAssertTrue(FolderScanner.isAppManagedCacheFolder(name: "CAPTUREONE", visibleChildren: [("cache", true)]))
        XCTAssertTrue(FolderScanner.isAppManagedCacheFolder(name: "x.lrdata", visibleChildren: nil))
        XCTAssertFalse(FolderScanner.isAppManagedCacheFolder(name: "CaptureOne", visibleChildren: nil))
        XCTAssertFalse(FolderScanner.isAppManagedCacheFolder(name: "CaptureOne", visibleChildren: []))
        XCTAssertFalse(FolderScanner.isAppManagedCacheFolder(name: "CaptureOne", visibleChildren: c1 + [("A.JPG", false)]))
        XCTAssertFalse(FolderScanner.isAppManagedCacheFolder(name: "CaptureOne", visibleChildren: [("Settings", true)]))
        XCTAssertFalse(FolderScanner.isAppManagedCacheFolder(name: "CaptureOne", visibleChildren: [("Settings15a", true)]))
        XCTAssertFalse(FolderScanner.isAppManagedCacheFolder(name: "CaptureOne", visibleChildren: [("Cache", false)]))
        XCTAssertFalse(FolderScanner.isAppManagedCacheFolder(name: "Capture One", visibleChildren: c1))
        XCTAssertFalse(FolderScanner.isAppManagedCacheFolder(name: "Cache", visibleChildren: c1))
        XCTAssertFalse(FolderScanner.isAppManagedCacheFolder(name: "lrdata", visibleChildren: nil))
    }

    // MARK: Fixture

    /// LOUPPE_DISCOVERY_FIXTURE_PARENT runs the same fixtures on another
    /// disposable volume, such as an FSKit exFAT disk image.
    private var fixtureParent: String {
        ProcessInfo.processInfo.environment["LOUPPE_DISCOVERY_FIXTURE_PARENT"] ?? "/private/tmp"
    }

    /// Links and FIFOs are required on the default APFS fixture only.
    private func requireOnDefaultVolume(_ status: Int32, _ label: String,
                                        file: StaticString = #filePath, line: UInt = #line) {
        if fixtureParent == "/private/tmp" { XCTAssertEqual(status, 0, label, file: file, line: line) }
    }

    private func makeRoot() throws -> URL {
        let root = URL(fileURLWithPath: fixtureParent, isDirectory: true)
            .appendingPathComponent("LouppeDiscovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        roots.append(root)
        return root
    }

    /// What a walk must find: files and folders by ID, in any order.
    private struct Tree {
        var files: [String] = []
        /// Every other folder is the parent of a file.
        var emptyFolders: [String] = []
        /// The files that belong together, as `RAW|companion`.
        var pairs: Set<String> = []

        var folders: Set<String> {
            var all = Set(emptyFolders)
            for id in files + emptyFolders {
                var parts = id.split(separator: "/").dropLast()
                while !parts.isEmpty {
                    all.insert(parts.joined(separator: "/"))
                    parts.removeLast()
                }
            }
            return all
        }

        func respelled(_ respell: (String) -> String) -> Tree {
            Tree(files: files.map(respell), emptyFolders: emptyFolders.map(respell), pairs: Set(pairs.map(respell)))
        }

        static func + (one: Tree, other: Tree) -> Tree {
            Tree(files: one.files + other.files, emptyFolders: one.emptyFolders + other.emptyFolders,
                 pairs: one.pairs.union(other.pairs))
        }
    }

    private func buildAdversarialTree(at root: URL) throws -> Tree {
        let fm = FileManager.default
        func path(_ relative: String) -> String { root.path + "/" + relative }
        func file(_ relative: String, _ bytes: Int = 3) throws {
            let url = URL(fileURLWithPath: path(relative))
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 7, count: bytes).write(to: url)
        }
        func folder(_ relative: String) throws {
            try fm.createDirectory(atPath: path(relative), withIntermediateDirectories: true)
        }
        func finderFlags(_ relative: String, _ flags: UInt16) {
            var info = [UInt8](repeating: 0, count: 32)
            info[8] = UInt8(flags >> 8)
            info[9] = UInt8(flags & 0xff)
            XCTAssertEqual(setxattr(path(relative), "com.apple.FinderInfo", &info, 32, 0, 0), 0, relative)
        }
        // Names. APFS keeps one normalization per folder, so each spelling
        // lives in its own folder; each must keep its exact bytes.
        // Foundation path APIs decompose names, so composed (NFC) names are
        // created with their exact bytes.
        func rawFile(_ relative: String) throws {
            try folder((relative as NSString).deletingLastPathComponent)
            let descriptor = open(path(relative), O_CREAT | O_WRONLY | O_EXCL, 0o644)
            XCTAssertGreaterThanOrEqual(descriptor, 0, relative)
            close(descriptor)
        }
        func rawFolder(_ relative: String) {
            XCTAssertEqual(mkdir(path(relative), 0o755), 0, relative)
        }
        try rawFile("nfc/Caf\u{00E9}.jpg")
        try file("nfd/Cafe\u{0301}.jpg")
        rawFolder("Dir\u{00E9}")
        try rawFile("Dir\u{00E9}/in.jpg")
        try file("Dire\u{0301}x/in.JPG")
        rawFolder("semi;colon dir")
        try rawFile("semi;colon dir/in;side.NEF")
        try file("case/IMG_1.JPG")
        try file("case2/img_1.jpg")
        try file("a b.JPG")
        try file("100% #1?&.nef")
        try file("semi;colon+plus=eq,comma.JPG")
        try file("\u{1F600}.jpg")
        try file("UPPER.JPEG")
        try file("mixed.JpG")
        try file("multi.dot.name.NEF")
        try file("trail.")
        try file("noext")
        try file("x.xmp")
        try file("x.cof")
        try file("notes.txt")
        try file("data.json")
        try file("clip.MOV")
        try file("voice.m4a")
        // Hidden: leading dot, UF_HIDDEN, and the Finder invisible bit.
        try file(".dot.jpg")
        try file(".dotdir/d.jpg")
        try file("uf-hidden.jpg")
        try file("uf-hidden-dir/u.jpg")
        XCTAssertEqual(chflags(path("uf-hidden.jpg"), UInt32(UF_HIDDEN)), 0)
        XCTAssertEqual(chflags(path("uf-hidden-dir"), UInt32(UF_HIDDEN)), 0)
        try file("invisible.jpg")
        try file("invisible-dir/v.jpg")
        finderFlags("invisible.jpg", 0x4000)
        finderFlags("invisible-dir", 0x4000)
        // Links: files, folders, loops, dangling and hard links.
        try file("shoot/A.NEF", 11)
        try file("shoot/A.JPG", 5)
        try file("shoot/nested/B.NEF")
        requireOnDefaultVolume(symlink("shoot/A.JPG", path("link-file.jpg")), "link-file")
        requireOnDefaultVolume(symlink("shoot", path("link-dir")), "link-dir")
        requireOnDefaultVolume(symlink("..", path("shoot/loop")), "loop")
        requireOnDefaultVolume(symlink("missing", path("dangling.jpg")), "dangling")
        requireOnDefaultVolume(link(path("shoot/A.NEF"), path("hardlink.NEF")), "hard link")
        requireOnDefaultVolume(mkfifo(path("fifo.jpg"), 0o644), "fifo")
        // Packages by extension and by the Finder bundle bit; folders that
        // merely look like packages or media.
        try file("Foo.app/x.jpg")
        try file("Bundle.bundle/y.jpg")
        try file("bundlebit/z.jpg")
        finderFlags("bundlebit", 0x2000)
        try file("noext-app/Contents/Info.plist")
        try file("noext-app/Contents/MacOS/q.jpg")
        try file("folder.JPG/inner/C.jpg")
        try file("trailing./t.jpg")
        try folder("empty")
        try folder("empty-parent/empty-child")
        try file("deep/1/2/3/4/5/6/7/8/9/10/D.NEF")
        // RAW+JPEG: same folder, across folders, and ambiguous groups.
        try file("raw/X.NEF")
        try file("jpg/X.JPG")
        try file("amb/Y.NEF")
        try file("amb/Y.JPG")
        try file("amb2/Y.JPG")
        try file("pair/P.RAF")
        try file("pair/P.jpg")

        // FSKit exFAT lists composed names decomposed; APFS keeps both.
        let composed = fixtureParent == "/private/tmp" ? "%C3%A9" : "e%CC%81"
        var tree = Tree(files: [
            "nfc/Caf\(composed).jpg", "nfd/Cafe%CC%81.jpg", "Dir\(composed)/in.jpg", "Dire%CC%81x/in.JPG",
            "semi%3Bcolon%20dir/in%3Bside.NEF", "case/IMG_1.JPG", "case2/img_1.jpg", "a%20b.JPG",
            "100%25%20%231%3F&.nef", "semi%3Bcolon+plus=eq,comma.JPG", "%F0%9F%98%80.jpg", "UPPER.JPEG",
            "mixed.JpG", "multi.dot.name.NEF", "notes.txt", "data.json", "clip.MOV", "voice.m4a",
            "shoot/A.NEF", "shoot/A.JPG", "shoot/nested/B.NEF", "noext-app/Contents/MacOS/q.jpg",
            "folder.JPG/inner/C.jpg", "trailing./t.jpg", "deep/1/2/3/4/5/6/7/8/9/10/D.NEF",
            "raw/X.NEF", "jpg/X.JPG", "amb/Y.NEF", "amb/Y.JPG", "amb2/Y.JPG", "pair/P.RAF", "pair/P.jpg",
        ], emptyFolders: ["empty", "empty-parent/empty-child"], pairs: [
            "shoot/A.NEF|shoot/A.JPG", "raw/X.NEF|jpg/X.JPG", "pair/P.RAF|pair/P.jpg",
        ])
        if fixtureParent == "/private/tmp" { tree.files.append("hardlink.NEF") }
        return tree
    }

    /// Archive-like sessions: NEF and RAF with JXL conversions sharing stems,
    /// TIFF/PNG edits, videos and audio named like photos, RAW+JPEG pairs,
    /// camera counters repeating across folders, and ambiguous and
    /// case-varied stems. (App cache folders are covered separately.)
    private func buildArchiveShapedTree(at root: URL, sessions: Int) throws -> Tree {
        let fm = FileManager.default
        let ignoresCase = try !namesAreCaseSensitive(in: root)
        var tree = Tree()
        func file(_ relative: String) throws {
            tree.files.append(relative.replacingOccurrences(of: " ", with: "%20"))
            let url = root.appendingPathComponent(relative)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(relative.utf8.prefix(7)).write(to: url)
        }
        for session in 0..<sessions {
            let folder = "archive/\(2023 + session % 4)/\(2023 + session % 4).\(String(format: "%02d", session % 12 + 1)).\(session)"
            for shot in 0..<14 {
                // Counters repeat across sessions, so stems recur globally.
                let nikon = String(format: "DSC_%04d", (session * 7 + shot) % 60)
                let fuji = String(format: "XT5%05d", session * 14 + shot)
                switch session % 4 {
                case 0:
                    try file("\(folder)/\(nikon).NEF")
                    try file("\(folder)/\(nikon).jxl")
                case 1:
                    try file("\(folder)/\(fuji).RAF")
                    try file("\(folder)/Output/\(fuji).jxl")
                case 2:
                    try file("\(folder)/\(nikon).\(shot % 2 == 0 ? "NEF" : "nef")")
                    if shot < 4 { try file("\(folder)/\(nikon).\(shot % 2 == 0 ? "JPG" : "Jpeg")") }
                    if shot == 5 { try file("\(folder)/\(nikon).MOV") }
                    if shot == 6 { try file("\(folder)/\(nikon).wav") }
                    if shot == 7 { try file("\(folder)/\(nikon).tif") }
                default:
                    try file("\(folder)/\(fuji).RAF")
                    // Exact-case pairs, plus pairs only a case-insensitive volume forms.
                    if shot < 6 {
                        let jpeg = "\(folder)/\(shot < 3 ? fuji : fuji.lowercased()).jpg"
                        try file(jpeg)
                        if shot < 3 || ignoresCase { tree.pairs.insert("\(folder)/\(fuji).RAF|\(jpeg)") }
                    }
                    if shot == 8 { try file("\(folder)/Edit \(fuji).png") }
                    if shot == 9 { try file("\(folder)/\(fuji).txt") }
                }
            }
        }
        // Ambiguous: two RAWs for one JPEG, and one RAW for two JPEGs.
        try file("archive/amb/AMB_1.NEF")
        try file("archive/amb/AMB_1.RAF")
        try file("archive/amb/AMB_1.JPG")
        try file("archive/amb2/AMB_2.NEF")
        try file("archive/amb2/AMB_2.JPG")
        try file("archive/amb3/AMB_2.jpeg")
        // RAW companion tiers: JPEG first, then HEIF, then JPEG XL beside the RAW.
        try file("archive/tier/TIER_1.3FR")
        try file("archive/tier/TIER_1.JPG")
        try file("archive/tier/TIER_1.HEIC")
        try file("archive/tier/TIER_2.CR3")
        try file("archive/tier/TIER_2.hif")
        try file("archive/tier/TIER_2.HEIF")
        try file("archive/tier/TIER_2.jxl")
        try file("archive/tier/TIER_3.NEF")
        try file("archive/phone/TIER_3.HEIC")
        try file("archive/tier/TIER_4.ARW")
        try file("archive/tier/TIER_4.heic")
        tree.pairs.insert("archive/tier/TIER_1.3FR|archive/tier/TIER_1.JPG")
        tree.pairs.insert("archive/tier/TIER_4.ARW|archive/tier/TIER_4.heic")
        return tree
    }

    // MARK: Assertions

    /// Both pairing modes must find exactly `tree`. `root` is the folder's
    /// physical path; `spelling` is how it was opened.
    private func assertFinds(_ physical: Tree, in root: URL, openedAs spelling: URL? = nil, context: String = "",
                             file: StaticString = #filePath, line: UInt = #line) throws {
        let opened = spelling ?? root
        let respell: (String) -> String = opened.path == root.path
            ? { $0 } : { $0.replacingOccurrences(of: "%C3%A9", with: "e%CC%81") }
        let tree = physical.respelled(respell)
        let spelledOnDisk = Dictionary(uniqueKeysWithValues: zip(tree.files, physical.files))
        let onDisk = try inOrderOnDisk(tree, in: root)
        let folders = tree.folders
        let directories = try [ArchiveFolderIndex.Directory(
            id: "", parentID: nil, name: opened.lastPathComponent,
            identity: FileOperationJournal.captureIdentity(at: root)
        )] + onDisk.filter(folders.contains).map { id in
            let parts = id.split(separator: "/")
            return ArchiveFolderIndex.Directory(
                id: id, parentID: parts.dropLast().joined(separator: "/"), name: decoded(String(parts.last!)),
                identity: try FileOperationJournal.captureIdentity(at: physicalURL(id, in: root)))
        }
        let ignoresCase = try !namesAreCaseSensitive(in: root)
        for scanner in scanners {
            for mode in [RawJPEGPairingMode.separate, .together] {
                let label = "\(scanner.name) \(mode) \(context)"
                let inventory = try scanner.discover(opened, mode)
                XCTAssertEqual(inventory.root, opened, label, file: file, line: line)
                XCTAssertEqual(inventory.directories, directories, label, file: file, line: line)
                let found = inventory.items.flatMap(\.individualFiles)
                XCTAssertEqual(found.map(\.id).sorted(), tree.files.sorted(), label, file: file, line: line)
                for photo in found {
                    try assertFacts(photo, named: spelledOnDisk[photo.id] ?? photo.id, in: root, context: label, file: file, line: line)
                }

                let items = expectedItems(physical, pairs: mode == .together, ignoresCase: ignoresCase).map(respell)
                XCTAssertEqual(inventory.items.map { [$0.id, $0.pairedFile?.id].compactMap(\.self).joined(separator: "|") },
                               items, label, file: file, line: line)
                let pairs = expectedItems(physical, pairs: true, ignoresCase: ignoresCase).filter(physical.pairs.contains).map(respell)
                XCTAssertEqual(inventory.rawJPEGFileIDs.map { "\($0.raw)|\($0.jpeg)" }, pairs, label, file: file, line: line)
            }
        }
    }

    /// Items come by name without its extension, as bytes. Within one name
    /// videos, sounds and texts come first, then the pair, then the rest by path.
    private func expectedItems(_ tree: Tree, pairs: Bool, ignoresCase: Bool) -> [String] {
        var items = tree.files.map { (id: $0, rank: kind(of: $0) == .photo ? 2 : 0) }
        if pairs {
            let paired = Set(tree.pairs.flatMap { $0.split(separator: "|").map(String.init) })
            items.removeAll { paired.contains($0.id) }
            items += tree.pairs.map { ($0, 1) }
        }
        func stem(_ id: String) -> [UInt8] {
            let name = Array(decoded(String(id.split(separator: "|")[0].split(separator: "/").last!)).utf8)
            return name[..<name.lastIndex(of: 46)!].map { ignoresCase && (65...90).contains($0) ? $0 + 32 : $0 }
        }
        return items.map { (stem($0.id), $0.rank, $0.id) }.sorted {
            if $0.0 != $1.0 { return $0.0.lexicographicallyPrecedes($1.0) }
            return ($0.1, $0.2) < ($1.1, $1.2)
        }.map(\.2)
    }

    private func assertFacts(_ photo: PhotoFile, named name: String, in root: URL, context: String,
                             file: StaticString, line: UInt) throws {
        let label = "\(photo.id) \(context)"
        let parts = decoded(photo.id).split(separator: "/").map(String.init)
        XCTAssertEqual(photo.url.absoluteString, "file://\(root.path)/\(name)", label, file: file, line: line)
        XCTAssertNil(photo.url.baseURL, label, file: file, line: line)
        XCTAssertEqual(photo.legacyPersistenceID, parts.joined(separator: "/"), label, file: file, line: line)
        XCTAssertEqual(photo.displayName, parts.last, label, file: file, line: line)
        XCTAssertEqual(photo.subfolder, parts.count > 1 ? parts.dropLast().joined(separator: "/") : nil,
                       label, file: file, line: line)
        XCTAssertEqual(photo.mediaKind, kind(of: photo.id), label, file: file, line: line)
        XCTAssertFalse(photo.metadataIsLoaded, label, file: file, line: line)
        let onDisk = physicalURL(photo.id, in: root)
        XCTAssertEqual(photo.scannedIdentity, try FileOperationJournal.captureIdentity(at: onDisk), label, file: file, line: line)
        let values = try onDisk.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey])
        XCTAssertEqual(photo.fileSize, values.fileSize.map(Int64.init), label, file: file, line: line)
        XCTAssertEqual(photo.modificationDate?.timeIntervalSinceReferenceDate.bitPattern,
                       values.contentModificationDate?.timeIntervalSinceReferenceDate.bitPattern, label, file: file, line: line)
        let created = try XCTUnwrap(values.creationDate, label, file: file, line: line)
        XCTAssertEqual(photo.captureDate?.timeIntervalSinceReferenceDate.bitPattern,
                       created.timeIntervalSinceReferenceDate.bitPattern, label, file: file, line: line)
        XCTAssertEqual(photo.captureDateEvidence, CaptureDateEvidence(date: created, source: .fileCreation),
                       label, file: file, line: line)
    }

    /// Where permissions don't count, as on exFAT, the walk finds `otherwise`.
    private func assertUnreadable(_ root: URL, names path: String, _ code: Int, _ posix: Int32,
                                  otherwise tree: Tree? = nil, context: String,
                                  file: StaticString = #filePath, line: UInt = #line) throws {
        if fixtureParent != "/private/tmp", let tree, (try? FolderScanner.discoverInventory(root)) != nil {
            return try assertFinds(tree, in: root, context: context, file: file, line: line)
        }
        for scanner in scanners {
            let label = "\(scanner.name) \(context)"
            var thrown: Error?
            XCTAssertThrowsError(try scanner.discover(root, .separate), label, file: file, line: line) { thrown = $0 }
            guard case .unreadableFolder(let url, let cause as NSError) = thrown as? FolderScanner.ScanError else {
                XCTFail("\(label): \(String(describing: thrown))", file: file, line: line)
                continue
            }
            XCTAssertEqual(url.path, path, label, file: file, line: line)
            XCTAssertEqual(cause.domain, NSCocoaErrorDomain, label, file: file, line: line)
            XCTAssertEqual(cause.code, code, label, file: file, line: line)
            XCTAssertEqual((cause.userInfo[NSUnderlyingErrorKey] as? NSError)?.code, Int(posix), label, file: file, line: line)
            XCTAssertEqual(cause.userInfo[NSFilePathErrorKey] as? String, path, label, file: file, line: line)
            XCTAssertEqual(thrown?.localizedDescription.contains(path), true, label, file: file, line: line)
        }
    }

    private func decoded(_ id: String) -> String { id.removingPercentEncoding! }

    private func physicalURL(_ id: String, in root: URL) -> URL {
        URL(fileURLWithPath: root.path + "/" + decoded(id))
    }

    private func namesAreCaseSensitive(in root: URL) throws -> Bool {
        try root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames != false
    }

    private func kind(of id: String) -> MediaKind {
        switch (id as NSString).pathExtension.lowercased() {
        case "mov": .video
        case "m4a", "wav": .audio
        case "txt", "json": .text
        default: .photo
        }
    }

    /// The tree's folders and files as `readdir` lists them, each folder
    /// before its contents.
    private func inOrderOnDisk(_ tree: Tree, in root: URL) throws -> [String] {
        let ids = Dictionary(uniqueKeysWithValues: (tree.files + tree.folders).map { (decoded($0), $0) })
        func list(_ folder: String) throws -> [String] {
            let stream = try XCTUnwrap(opendir(root.path + "/" + folder), folder)
            defer { closedir(stream) }
            var found: [String] = []
            while let entry = readdir(stream) {
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
                }
                let path = folder + name
                guard name != ".", name != "..", let id = ids[path] else { continue }
                found.append(id)
                if tree.folders.contains(id) { found += try list(path + "/") }
            }
            return found
        }
        let found = try list("")
        XCTAssertEqual(found.count, ids.count, "the fixture was not created as listed")
        return found
    }
}

private final class DiscoveryPollCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}
