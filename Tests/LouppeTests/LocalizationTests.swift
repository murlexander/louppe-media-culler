import XCTest
import CryptoKit
import AppKit
import SwiftUI
@testable import Louppe

final class LocalizationTests: XCTestCase {
    func testEveryPackagedPluralEntryUsesItsLanguageBundleAndAllIntegerForms() throws {
        let counts = [0, 1, 2, 3, 11, 100, 101, 1000, 1001, 17015, 1000000]
        let english = try pluralCatalog("en")
        XCTAssertGreaterThanOrEqual(english.count, 104)
        for language in L10n.supportedLanguages {
            let catalog = try pluralCatalog(language)
            XCTAssertEqual(Set(catalog.keys), Set(english.keys), language)
            for (key, entry) in catalog {
                let format = try XCTUnwrap(entry["NSStringLocalizedFormatKey"] as? String)
                // Also proves SwiftPM packaged stringsdict and Bundle returns
                // the plural-aware format instead of its English lookup key.
                XCTAssertEqual(L10n.pluralFormat(forKey: key, language: language), format, "\(language): \(key)")
                let names = entry.keys.filter { $0 != "NSStringLocalizedFormatKey" }.sorted()
                for name in names {
                    let rule = try XCTUnwrap(entry[name] as? [String: String])
                    XCTAssertEqual(rule["NSStringFormatSpecTypeKey"], "NSStringPluralRuleType")
                    XCTAssertEqual(rule["NSStringFormatValueTypeKey"], "lld")
                    let required = language == "ar" ? ["zero", "one", "two", "few", "many", "other"]
                        : language == "zh-Hans" ? ["other"]
                        : ["es", "pt"].contains(language) ? ["one", "many", "other"] : ["one", "other"]
                    for category in required { XCTAssertNotNil(rule[category], "\(language): \(key): \(category)") }
                }
                for offset in counts.indices {
                    // Vary each count independently, including the four-count routing summary.
                    let selected = names.indices.map { counts[(offset + 2 * $0) % counts.count] }
                    var expected = format
                    let locale = Locale(identifier: language)
                    var values: [any CVarArg] = []
                    for (index, name) in names.enumerated() {
                        let n = selected[index]
                        let rule = try XCTUnwrap(entry[name] as? [String: String])
                        let category = pluralCategory(n, language: language)
                        let phrase = try XCTUnwrap(rule[category] ?? rule["other"])
                        expected = expected.replacingOccurrences(of: "%\(2 * index + 1)$#@\(name)@", with: phrase)
                        values += [Int64(n), n.formatted(.number.locale(locale))]
                    }
                    let arguments = ["A {1} %lld #@count1@ مرحبًا.JPG", "RAW", "EXTRA"]
                    values += arguments.map { $0 as any CVarArg }
                    expected = String(format: expected, locale: locale, arguments: values)
                    XCTAssertEqual(L10n.renderPlural(key, counts: selected, arguments: arguments, language: language),
                                   expected, "\(language): \(key): \(selected)")
                    let rendered = L10n.renderPlural(key, counts: selected, arguments: arguments, language: language)
                    for token in ["XMP", "RAW", "JPEG", ".acr", "Lightroom", "⌘Z"] where key.contains(token) {
                        XCTAssertTrue(rendered.contains(token), "\(language): \(key): \(selected): lost \(token)")
                    }
                }
            }
        }
    }

    func testPluralFormatsKeepArgumentPositionsTypesAndTranslatedText() throws {
        let english = try pluralCatalog("en")
        let expression = try NSRegularExpression(pattern: #"%([1-9][0-9]*)\$(#@([A-Za-z0-9]+)@|lld|d|@)|%%"#)
        func signature(_ format: String) throws -> [Int: String] {
            var result: [Int: String] = [:]
            let matches = expression.matches(in: format, range: NSRange(format.startIndex..., in: format))
            let remainder = expression.stringByReplacingMatches(in: format,
                range: NSRange(format.startIndex..., in: format), withTemplate: "")
            XCTAssertFalse(remainder.contains("%"), "Unrecognized printf argument: \(format)")
            for match in matches where match.range(at: 1).location != NSNotFound {
                let slot = Int(format[try XCTUnwrap(Range(match.range(at: 1), in: format))])!
                let type = String(format[try XCTUnwrap(Range(match.range(at: 2), in: format))])
                if let previous = result[slot] { XCTAssertEqual(previous, type, format) }
                result[slot] = type
            }
            return result
        }
        for language in L10n.supportedLanguages {
            for (key, entry) in try pluralCatalog(language) {
                let baseline = try XCTUnwrap(english[key])
                let format = try XCTUnwrap(entry["NSStringLocalizedFormatKey"] as? String)
                XCTAssertEqual(try signature(format), try signature(XCTUnwrap(baseline["NSStringLocalizedFormatKey"] as? String)),
                               "\(language): \(key)")
                let countSlots = 2 * (entry.count - 1)
                for (name, value) in entry where name != "NSStringLocalizedFormatKey" {
                    let rule = try XCTUnwrap(value as? [String: String])
                    let englishRule = try XCTUnwrap(baseline[name] as? [String: String])
                    let expected = try signature(XCTUnwrap(englishRule["other"]))
                    for (category, phrase) in rule where !category.hasPrefix("NSString") {
                        let actual = try signature(phrase)
                        // Arabic singular/dual forms can spell out the count;
                        // filename/error arguments must remain in every form.
                        XCTAssertEqual(actual.filter { $0.key > countSlots }, expected.filter { $0.key > countSlots },
                                       "\(language): \(key): \(category)")
                        for (slot, type) in actual {
                            XCTAssertEqual(type, expected[slot], "\(language): \(key): \(category): slot \(slot)")
                        }
                        if language != "en", [englishRule["one"], englishRule["other"]].contains(phrase) {
                            // Portuguese 'item' is shared with English. Apple Photos is a brand.
                            XCTAssertTrue(language == "pt" && ["%2$@ item", "Apple Photos · %2$@ item"].contains(phrase),
                                          "Unexpected English plural in \(language): \(key): \(phrase)")
                        }
                    }
                }
            }
        }
    }

    func testMissingPluralKeyKeepsCountsAndLiteralArguments() {
        // Future call sites can precede their catalogs; interleaved raw/display
        // arguments must never be consumed as the wrong printf type.
        XCTAssertEqual(L10n.renderPlural("%lld uncatalogued items · %lld files", counts: [3, 17015], language: "en"),
                       "3 uncatalogued items · 17,015 files")
        XCTAssertEqual(L10n.renderPlural("%lld uncatalogued items in %@", counts: [17015],
                                        arguments: ["A {1} %lld.JPG"], language: "en"),
                       "17,015 uncatalogued items in A {1} %lld.JPG")
        XCTAssertEqual(L10n.renderPlural("%@ of %lld uncatalogued items (100%%)", counts: [17015],
                                        arguments: ["3"], language: "en"), "3 of 17,015 uncatalogued items (100%)")
        XCTAssertEqual(L10n.renderPlural("%lld items", counts: [17015], language: "xx"), "17,015 items")
    }

    func testSourcePluralKeysHaveCatalogEntries() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: root.appendingPathComponent("Sources/Louppe"), includingPropertiesForKeys: nil))
        let expression = try NSRegularExpression(pattern: #"L10n\.plural\(\s*"([^"]+)""#)
        let catalog = try pluralCatalog("en")
        for case let file as URL in files where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            for match in expression.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                let range = try XCTUnwrap(Range(match.range(at: 1), in: source))
                XCTAssertNotNil(catalog[String(source[range])], "\(file.lastPathComponent): \(source[range])")
            }
        }
    }

    private func pluralCategory(_ count: Int, language: String) -> String {
        if language == "zh-Hans" { return "other" }
        if language == "ar" {
            if count == 0 { return "zero" }
            if count == 1 { return "one" }
            if count == 2 { return "two" }
            if (3...10).contains(count % 100) { return "few" }
            if (11...99).contains(count % 100) { return "many" }
            return "other"
        }
        if ["es", "pt"].contains(language), count != 0, count % 1_000_000 == 0 { return "many" }
        if (language == "hi" || language == "pt"), count == 0 { return "one" }
        return count == 1 ? "one" : "other"
    }

    private func pluralCatalog(_ language: String) throws -> [String: [String: Any]] {
        let path = try XCTUnwrap(L10n.resourceBundle.path(forResource: "Localizable", ofType: "stringsdict",
                                                       inDirectory: nil, forLocalization: language))
        return try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: URL(fileURLWithPath: path)), format: nil) as? [String: [String: Any]])
    }

    func testCompleteCatalogsPreserveSafetyArgumentsAndFormats() throws {
        let english = try catalog("en")
        XCTAssertGreaterThan(english.count, 1000)
        for language in L10n.supportedLanguages {
            let translated = try catalog(language)
            XCTAssertEqual(Set(translated.keys), Set(english.keys), language)
            for (key, value) in translated {
                XCTAssertFalse(value.isEmpty, "\(language): \(key)")
                XCTAssertTrue(L10n.isValidTemplate(value, for: key), "\(language): \(key): \(value)")
                XCTAssertEqual(L10n.placeholders(in: key), L10n.placeholders(in: value), "\(language): \(key)")
                if key.contains("⌘Z") { XCTAssertTrue(value.contains("⌘Z"), "\(language): \(key)") }
                if key.contains(".acr") { XCTAssertTrue(value.contains(".acr"), "\(language): \(key)") }
                if key.contains("xmp:Label") { XCTAssertTrue(value.contains("xmp:Label"), "\(language): \(key)") }
                for token in ["%.1f", "%.0f", "%.2f"] where key.contains(token) {
                    XCTAssertTrue(value.contains(token), "\(language): \(key)")
                }
            }
        }
    }

    func testEveryCatalogMessageRendersWithoutTemplateDebris() throws {
        for language in L10n.supportedLanguages {
            for (key, value) in try catalog(language) {
                let slots = L10n.placeholders(in: key)
                let arguments = (0..<(slots.keys.max().map { $0 + 1 } ?? 0)).map { "VALUE-\($0)-END" }
                let message = L10n.Message(key: key, arguments: arguments)
                let rendered = L10n.render(message, language: language)
                XCTAssertFalse(rendered.contains("{"), "\(language): \(key): \(rendered)")
                XCTAssertFalse(rendered.contains("}"), "\(language): \(key): \(rendered)")
                // Assert the catalog itself was used, so fallback cannot hide defects.
                var expected = value
                for (index, argument) in arguments.enumerated() {
                    expected = expected.replacingOccurrences(of: "{\(index)}", with: argument)
                }
                XCTAssertEqual(rendered, expected, "\(language): \(key)")
                for (index, count) in slots {
                    XCTAssertEqual(rendered.components(separatedBy: arguments[index]).count - 1, count,
                                   "\(language): \(key): slot \(index)")
                }
            }
        }
    }

    func testDamagedTemplatesFallBackBeforeInsertingLiteralUserText() {
        let filename = "A {1} } \u{2067}ملف.JPG"
        let message: L10n.Message = "Item \(filename) of \(16)"
        let expected = "Item \(filename) of 16"
        for damaged in ["{0} } {1} {مراجعة }", "{0} {1}}", "{{0}} {1}",
                        "{0} {1} {oops}", "{0}", "{0} {1} {1}", "{0} {2}", ""] {
            XCTAssertFalse(L10n.isValidTemplate(damaged, for: message.key), damaged)
            XCTAssertEqual(L10n.render(message, translation: damaged), expected, damaged)
        }
        XCTAssertFalse(L10n.isValidTemplate("{999999999999999999999999999999}", for: "Fit"))
        XCTAssertFalse(L10n.isValidTemplate("Fit }", for: "Fit"))
        XCTAssertEqual(L10n.render(message, translation: "{1} من {0}"), "16 من \(filename)")
        XCTAssertEqual(L10n.render("Fit", translation: "Fit }"), "Fit")
    }

    func testSourceLiteralsHaveEnglishCatalogEntries() throws {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [repository.appendingPathComponent("Scripts/check_localization_sources.py").path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "A literal L10n call is missing from the English catalog")
    }

    func testNativeFinderServiceUsesCatalogLabelsWithoutChangingItsRoute() throws {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LouppeServices-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let plist = root.appendingPathComponent("Info.plist")
        let service: [String: Any] = [
            "NSMenuItem": ["default": "Open in Louppe"], "NSMessage": "openMediaFolder",
            "NSPortName": "Louppe", "NSSendFileTypes": ["public.folder"],
            "NSRequiredContext": ["NSApplicationIdentifier": "com.apple.finder"]
        ]
        try PropertyListSerialization.data(fromPropertyList: ["NSServices": [service]], format: .xml, options: 0).write(to: plist)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [repository.appendingPathComponent("Scripts/localize_services.sh").path,
                             plist.path, repository.appendingPathComponent("Sources/Louppe/Resources").path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let result = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any])
        let services = try XCTUnwrap(result["NSServices"] as? [[String: Any]])
        let localized = try XCTUnwrap(services.first)
        let labels = try XCTUnwrap(localized["NSMenuItem"] as? [String: String])
        for language in L10n.supportedLanguages {
            XCTAssertEqual(labels[language == "en" ? "default" : language], L10n.render("Open in Louppe", language: language))
        }
        for key in ["NSMessage", "NSPortName", "NSSendFileTypes", "NSRequiredContext"] {
            XCTAssertEqual(localized[key] as? NSObject, service[key] as? NSObject, key)
        }
    }

    func testInterpolationDoesNotTranslateOrReinterpretFilenames() {
        let filename = "No {1} — ملف.JPG"
        let size = "12 MB"
        let message: L10n.Message = "\(filename) (about \(size)) will be moved to the Trash. The matching \("RAW") files will stay in the folder."
        for language in L10n.supportedLanguages {
            let rendered = L10n.render(message, language: language)
            XCTAssertTrue(rendered.contains(filename), language)
            XCTAssertTrue(rendered.contains(size), language)
            XCTAssertTrue(rendered.contains("RAW"), language)
            XCTAssertFalse(rendered.contains("{0}"), language)
        }
    }

    func testEnglishFallbackForUnknownLanguageAndMissingKey() {
        let message: L10n.Message = "New untranslated warning for \("{0}.JPG")"
        XCTAssertEqual(L10n.render(message, language: "fr"), "New untranslated warning for {0}.JPG")
        XCTAssertEqual(L10n.render(message, language: "ar"), "New untranslated warning for {0}.JPG")
    }

    func testStoredMetadataAndFilenameRecipeWordsStayEnglish() {
        XCTAssertEqual(PhotoColorLabel.red.displayName, "Red")
        XCTAssertEqual(PhotoColorLabel.purple.rawValue, "purple")
        XCTAssertEqual(MediaKind.photo.label, "Photos")
        XCTAssertEqual(SessionConstants.sidecarName, ".louppe_session.json")
        XCTAssertEqual(Rating.yes.rawValue, "yes")
    }

    @MainActor
    func testFolderAndVideoFilterIdentitiesStayStable() {
        let store = SessionStore(automaticallyRecoversInterruptedOperations: false)
        store.items = [PhotoItem(primaryFile: PhotoFile(
            id: "root.JPG", url: URL(fileURLWithPath: "/tmp/root.JPG"),
            captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1,
            rating: .undecided
        ))]
        store.phase = .ready
        store.rebuildDerivedDataForTesting()
        XCTAssertEqual(store.availableSubfolders, ["None"])
        XCTAssertEqual(store.subfolderCounts["None"], 1)
        XCTAssertEqual(store.availableCameras, ["Unknown"])
        XCTAssertEqual(store.availableLenses, ["Unknown"])
        store.filter.excludedSubfolders = ["None"]
        XCTAssertTrue(store.visibleIndices.isEmpty)
    }

    // These contracts run again in isolated processes for every app language.
    // Expected backup names match the pre-localization on-disk protocol.
    func testBackupAndLockKeepExistingIdentityAndRecoverRatings() async throws {
        let root = try localizationFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let photos = root.appendingPathComponent("Photos")
        let backups = root.appendingPathComponent("Backups")
        let file = photos.appendingPathComponent("A.JPG")
        try Data("original".utf8).write(to: file)
        let identity = try SessionPersistence.SourceFolderIdentity.capture(at: photos)
        let volume = identity.volumeUUIDString.map { "uuid:\($0)" }
            ?? "legacy:\(identity.volumeRootPath):\(identity.systemNumber)"
        let input = "\(volume)|\(identity.fileNumber)|\(identity.birthTime.seconds)|\(identity.birthTime.nanoseconds)"
        let digest = SHA256.hash(data: Data(input.utf8))
            .map { String(format: "%02x", $0) }.joined()
        let backup = backups.appendingPathComponent("folder-\(digest).json")
        let lock = FileManager.default.temporaryDirectory
            .appendingPathComponent("Louppe/SessionLocks/folder-\(digest).lock")
        defer { try? FileManager.default.removeItem(at: lock) }
        let persistence = SessionPersistence(backupDirectory: backups)
        let session = SessionFile(
            version: SessionConstants.currentSchemaVersion,
            sourcePath: photos.path,
            scannedAt: Date(),
            entries: [SessionEntry(
                filename: "A.JPG", pairedFilename: nil, rating: "yes", ratedAt: nil,
                fileIdentity: try FileOperationJournal.captureIdentity(at: file)
            )],
            fileIDEncoding: .percentEncodedFileSystemPath
        )
        let saved = await persistence.save(session, for: photos, sequence: 1)
        XCTAssertEqual(saved, .savedToSidecar)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: lock.path))
        try FileManager.default.removeItem(at: SessionPersistence.sidecarURL(for: photos))
        let recovered = await SessionPersistence(backupDirectory: backups).read(for: photos)
        XCTAssertEqual(recovered.session?.entries.first?.rating, "yes")
        XCTAssertEqual(recovered.session?.entries.first?.filename, "A.JPG")
        XCTAssertEqual(try Data(contentsOf: file), Data("original".utf8))
    }

    func testExportGroupingRetainsXMPFamilyAndGeneratedPacket() async throws {
        let root = try localizationFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Photos/A.JPG")
        try Data("original".utf8).write(to: file)
        let photo = PhotoItem(primaryFile: PhotoFile(
            id: "A.JPG", url: file, captureDate: nil, cameraModel: nil,
            lensModel: nil, fileSize: 8,
            scannedIdentity: try FileOperationJournal.captureIdentity(at: file), rating: .yes
        ))
        let xmp = try await XMPExportPlanner.prepare(
            selected: [photo], familyContextItems: [photo], profile: .universal,
            visibleDecisionKeywords: false, allowExternalLabelReplacement: false
        )
        let family = try XCTUnwrap(xmp.families.first)
        XCTAssertNotNil(family.finalPacket)
        let destination = root.appendingPathComponent("Destination")
        let plan = try ExportWorker.makePlan(for: [photo], in: destination, xmpPlan: xmp)
        XCTAssertEqual(plan.items.count, 1)
        XCTAssertEqual(plan.items.first?.itemID, "xmp:\(family.id)")
        XCTAssertEqual(Set(plan.items.flatMap(\.files).map { $0.target.lastPathComponent }), ["A.JPG", "A.xmp"])
        let ordinary = try ExportWorker.makePlan(for: [photo], in: destination)
        XCTAssertEqual(ordinary.items.first?.itemID, "item:A.JPG")
        XCTAssertEqual(try Data(contentsOf: file), Data("original".utf8))
    }

    func testUndoJournalIdentityAndOriginalBytesRemainStable() throws {
        let root = try localizationFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let photos = root.appendingPathComponent("Photos")
        let file = photos.appendingPathComponent("A.JPG")
        try Data("original".utf8).write(to: file)
        let photo = PhotoItem(primaryFile: PhotoFile(
            id: "A.JPG", url: file, captureDate: nil, cameraModel: nil,
            lensModel: nil, fileSize: 8,
            scannedIdentity: try FileOperationJournal.captureIdentity(at: file), rating: .yes
        ))
        let plan = try SourceOrganizationPlanner.makePlan(
            sourceFolder: photos, selectedItems: [photo], familyContextItems: [photo],
            configuration: FileRenamingPlanner.sourceConfiguration(customBaseName: "Renamed"),
            knownOriginFolderPathBytesByFileID: [:]
        )
        XCTAssertTrue(plan.canExecute)
        let journals = root.appendingPathComponent("Journals")
        let result = SourceOrganizationWorker.organize(plan, journalDirectory: journals) { _, _ in }
        XCTAssertEqual(result.movedFiles, 1, result.failureMessage ?? "")
        let undo = try XCTUnwrap(result.undoRecord)
        XCTAssertEqual(undo.reversePlan.items.first?.itemID, "undo:\(try XCTUnwrap(plan.workerPlan.items.first?.itemID))")
        let restored = SourceOrganizationWorker.undo(undo, currentItems: [], journalDirectory: journals) { _, _ in }
        XCTAssertEqual(restored.movedFiles, 1)
        XCTAssertEqual(try Data(contentsOf: file), Data("original".utf8))
    }

    private func localizationFixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LouppeLocalization-\(UUID().uuidString)")
        for name in ["Photos", "Destination"] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(name), withIntermediateDirectories: true
            )
        }
        return root
    }

    private func catalog(_ language: String) throws -> [String: String] {
        let path = try XCTUnwrap(L10n.resourceBundle.path(forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: language))
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: URL(fileURLWithPath: path)), format: nil) as? [String: String])
    }
}
