import XCTest
import CryptoKit
import AppKit
import SwiftUI
import ImageIO
#if !APP_STORE
import Sparkle
#endif
@testable import Louppe

final class LocalizationTests: XCTestCase {
    func testLaunchedMacOSLanguagePreference() {
        if let expected = ProcessInfo.processInfo.environment["LOUPPE_TEST_LANGUAGE"] {
            XCTAssertEqual(L10n.language, expected)
        } else {
            XCTAssertTrue(L10n.supportedLanguages.contains(L10n.language))
        }
    }

    func testPluralCountsUseAppLanguageRulesAndGroupedNumbers() {
        let counts = [0, 1, 2, 3, 11, 100, 17015]
        let arabicNumbers = counts.map { $0.formatted(.number.locale(Locale(identifier: "ar"))) }
        let expected: [String: [String]] = [
            "en": ["0 items", "1 item", "2 items", "3 items", "11 items", "100 items", "17,015 items"],
            "es": ["0 elementos", "1 elemento", "2 elementos", "3 elementos", "11 elementos", "100 elementos", "17.015 elementos"],
            "zh-Hans": ["0 项", "1 项", "2 项", "3 项", "11 项", "100 项", "17,015 项"],
            "hi": ["0 आइटम", "1 आइटम", "2 आइटम", "3 आइटम", "11 आइटम", "100 आइटम", "17,015 आइटम"],
            "pt": ["0 item", "1 item", "2 itens", "3 itens", "11 itens", "100 itens", "17.015 itens"],
            "ar": ["\(arabicNumbers[0]) عناصر", "عنصر واحد", "عنصران", "\(arabicNumbers[3]) عناصر",
                   "\(arabicNumbers[4]) عنصرًا", "\(arabicNumbers[5]) عنصر", "\(arabicNumbers[6]) عنصرًا"]
        ]
        for language in L10n.supportedLanguages {
            for (index, count) in counts.enumerated() {
                XCTAssertEqual(withoutDirectionIsolates(L10n.renderPlural("%lld items", counts: [count], language: language)),
                               expected[language]?[index], "\(language): \(count)")
            }
        }
        XCTAssertEqual(L10n.plural("%lld items", 17015),
                       L10n.renderPlural("%lld items", counts: [17015], language: L10n.language))
        XCTAssertEqual(L10n.number(17015), 17015.formatted(.number.locale(L10n.locale)))
    }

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

    func testPluralWholeSentenceKeepsLiteralArgumentsAndIndependentAgreement() {
        XCTAssertEqual(L10n.renderPlural("%lld items changed after this folder was scanned%@. ", counts: [1],
                                        arguments: [" (A {1} %lld.JPG)"], language: "en"),
                       "1 item has changed after this folder was scanned (A {1} %lld.JPG). ")
        XCTAssertEqual(L10n.renderPlural("%lld photos selected · %lld files", counts: [1, 17015], language: "en"),
                       "1 photo selected · 17,015 files")
        XCTAssertEqual(withoutDirectionIsolates(L10n.renderPlural("%lld photos selected · %lld files", counts: [2, 3], language: "ar")),
                       "المحدد: صورتان · \(3.formatted(.number.locale(Locale(identifier: "ar")))) ملفات")
        XCTAssertEqual(L10n.renderPlural(
            "%lld files (about %@) will be moved to the Trash. The matching %@ files will stay in the folder.",
            counts: [1], arguments: ["5 MB", "RAW"], language: "en"),
            "1 file (about 5 MB) will be moved to the Trash. The matching RAW file will stay in the folder.")
        XCTAssertEqual(L10n.renderPlural("%lld stars", counts: [2], language: "ar"), "نجمتان")
        XCTAssertEqual(L10n.renderPlural("Set %lld Stars", counts: [2], language: "ar"), "تعيين نجمتين")
    }

    func testFileOperationMessagesKeepIndependentAgreementAndLiteralNames() {
        let name = "A {1} %lld #@count1@ مرحبًا.JPG"
        for (items, files, expected) in [(1, 2, "1 item · 2 media files"),
                                          (2, 1, "2 items · 1 media file"),
                                          (17015, 1, "17,015 items · 1 media file")] {
            XCTAssertEqual(L10n.renderPlural("%lld items · %lld media files", counts: [items, files], language: "en"), expected)
        }
        // Export results lead with the count, like "%lld files renamed".
        for (files, folders, expected) in [(1, 2, "1 file copied to 2 folders"),
                                            (2, 1, "2 files copied to 1 folder"),
                                            (17015, 3, "17,015 files copied to 3 folders")] {
            XCTAssertEqual(L10n.renderPlural("%lld files copied to %lld folders",
                                            counts: [files, folders], language: "en"), expected)
        }
        XCTAssertEqual(L10n.renderPlural("%lld files moved to %lld folders", counts: [2, 2], language: "en"),
                       "2 files moved to 2 folders")
        XCTAssertEqual(withoutDirectionIsolates(L10n.renderPlural("%lld files copied to %@", counts: [2],
                                        arguments: ["Disposable photos"], language: "en")), "2 files copied to Disposable photos")
        XCTAssertEqual(withoutDirectionIsolates(L10n.renderPlural("%lld files moved to %@", counts: [1],
                                        arguments: [name], language: "en")), "1 file moved to \(name)")
        // Each language keeps the folder name literal and agrees with each count.
        let folder = "Disposable photos"
        for (language, files, expected) in [
            ("es", 1, "1 archivo copiado en \(folder)"), ("es", 2, "2 archivos copiados en \(folder)"),
            ("pt", 2, "2 arquivos copiados para \(folder)"), ("zh-Hans", 2, "已将 2 个文件复制到 \(folder)"),
            ("hi", 1, "\(folder) में 1 फ़ाइल कॉपी हुई"), ("hi", 2, "\(folder) में 2 फ़ाइलें कॉपी हुईं"),
            ("ar", 1, "نُسخ ملف واحد إلى \(folder)"), ("ar", 2, "نُسخ ملفان إلى \(folder)"),
        ] {
            XCTAssertEqual(withoutDirectionIsolates(L10n.renderPlural("%lld files copied to %@", counts: [files],
                                            arguments: [folder], language: language)), expected, language)
        }
        for (language, expected) in [("es", "2 archivos trasladados a 3 carpetas"), ("pt", "2 arquivos movidos para 3 pastas"),
                                     ("zh-Hans", "已将 2 个文件移动到 3 个文件夹"), ("hi", "3 फ़ोल्डरों में 2 फ़ाइलें स्थानांतरित हुईं"),
                                     ("ar", "نُقل ملفان إلى 3 مجلدات")] {
            XCTAssertEqual(withoutDirectionIsolates(L10n.renderPlural("%lld files moved to %lld folders", counts: [2, 3],
                                            language: language)), expected, language)
        }
        XCTAssertEqual(withoutDirectionIsolates(L10n.renderPlural("Into %lld folders inside “%@”", counts: [17015],
                                        arguments: [name], language: "en")), "Into 17,015 folders inside “\(name)”")
        XCTAssertEqual(withoutDirectionIsolates(L10n.renderPlural("%lld items match more than one route: %@.", counts: [1],
                                        arguments: [name], language: "en")), "1 item matches more than one route: \(name).")
        let safety = "Recognized XMP sidecars and grouped RAW+JPEG files follow their media. Nothing is overwritten."
        for (items, folders, expected) in [(1, 2, "1 item will move out of 2 existing folders. "),
                                            (2, 1, "2 items will move out of 1 existing folder. ")] {
            XCTAssertEqual(L10n.renderPlural(
                "%lld items will move out of %lld existing folders. Recognized XMP sidecars and grouped RAW+JPEG files follow their media. Nothing is overwritten.",
                counts: [items, folders], language: "en"), expected + safety)
        }
        XCTAssertEqual(L10n.renderPlural(
            "%lld items will move out of %lld existing folders. Recognized XMP sidecars and grouped RAW+JPEG files follow their media. Nothing is overwritten.",
            counts: [1, 2], language: "hi"),
            "1 आइटम को 2 मौजूदा फ़ोल्डरों से बाहर ले जाया जाएगा। पहचानी गई XMP साइडकार और समूहित RAW+JPEG फ़ाइलें अपने मीडिया के साथ जाएँगी। कुछ भी अधिलेखित नहीं होगा।")
        let key = "%lld existing · %lld to create · %lld to update · %lld application packets copied unchanged"
        XCTAssertEqual(L10n.renderPlural(key, counts: [1, 17015, 0, 2], language: "en"),
                       "1 existing · 17,015 to create · 0 to update · 2 application packets copied unchanged")
        XCTAssertEqual(L10n.renderPlural(key, counts: [2, 0, 17015, 1], language: "es"),
                       "2 existentes · 0 por crear · 17.015 por actualizar · 1 paquete de aplicación copiado sin cambios")
    }

    func testFileAndSidecarProgressUseTotalForAgreementAndGroupedDone() {
        for count in [0, 1, 2, 3, 11, 100, 17015] {
            XCTAssertEqual(L10n.renderPlural("%@ of %lld files", counts: [count],
                                            arguments: ["17,015"], language: "en"),
                           "17,015 of \(count.formatted(.number.locale(Locale(identifier: "en")))) \(count == 1 ? "file" : "files")")
            XCTAssertEqual(L10n.renderPlural("%@ of %lld sidecar families", counts: [count],
                                            arguments: ["17,015"], language: "en"),
                           "17,015 of \(count.formatted(.number.locale(Locale(identifier: "en")))) sidecar \(count == 1 ? "family" : "families")")
        }
        // Hindi uses the singular category for zero; it must still display zero.
        XCTAssertEqual(L10n.renderPlural("%@ of %lld sidecar families", counts: [0], arguments: ["0"], language: "hi"),
                       "0 साइडकार समूह में से 0")
        XCTAssertEqual(withoutDirectionIsolates(L10n.renderPlural("%@ of %lld sidecar families", counts: [2],
                                                               arguments: ["٠"], language: "ar")),
                       "٠ من مجموعتي ملفات مصاحبة")
    }

    /// Clean count reports in the status panel: Metadata (XMP)'s counts and
    /// Add to Album's total agree with each count in every language and keep
    /// the album name literal.
    func testCountReportPluralsAgreeInEveryLanguage() {
        for (count, expected) in [(1, "1 created"), (3, "3 created"), (17015, "17,015 created")] {
            XCTAssertEqual(L10n.renderPlural("%lld created", counts: [count], language: "en"), expected)
        }
        XCTAssertEqual(L10n.renderPlural("%lld updated", counts: [2], language: "en"), "2 updated")
        XCTAssertEqual(L10n.renderPlural("%lld already current", counts: [1], language: "en"), "1 already current")
        let album = "Photos Library › Keepers"
        for (language, count, expected) in [
            ("en", 1, "1 item added to \(album)"), ("en", 12, "12 items added to \(album)"),
            ("es", 1, "1 elemento añadido a \(album)"), ("es", 2, "2 elementos añadidos a \(album)"),
            ("pt", 1, "1 item adicionado a \(album)"), ("pt", 2, "2 itens adicionados a \(album)"),
            ("zh-Hans", 2, "已将 2 个项目添加到 \(album)"),
            ("hi", 1, "\(album) में 1 आइटम जोड़ा गया"), ("hi", 2, "\(album) में 2 आइटम जोड़े गए"),
            ("ar", 1, "أُضيف عنصر واحد إلى \(album)"), ("ar", 2, "أُضيف عنصران إلى \(album)"),
        ] {
            XCTAssertEqual(withoutDirectionIsolates(L10n.renderPlural("%lld items added to %@", counts: [count],
                                            arguments: [album], language: language)), expected, language)
        }
        for language in L10n.supportedLanguages {
            for key in ["%lld created", "%lld updated", "%lld already current"] {
                let text = L10n.renderPlural(key, counts: [2], language: language)
                XCTAssertTrue(text.contains("2"), "\(language) \(key): \(text)")
                XCTAssertFalse(text.contains("%"), "\(language) \(key): \(text)")
                if language != "en" { XCTAssertNotEqual(text, L10n.renderPlural(key, counts: [2], language: "en"), language) }
            }
        }
    }

    func testFileOperationArabicDualAndSafetyWording() {
        XCTAssertEqual(L10n.renderPlural("Rename %lld files?", counts: [2], language: "ar"), "إعادة تسمية ملفين؟")
        XCTAssertEqual(L10n.renderPlural("%lld media files", counts: [2], language: "ar"), "ملفا وسائط")
        XCTAssertEqual(L10n.renderPlural("%lld folders", counts: [2], language: "ar"), "مجلدان")
        XCTAssertEqual(L10n.renderPlural("Resolve %lld filename conflicts before renaming.", counts: [2], language: "ar"),
                       "حلّ تعارضين في الأسماء قبل إعادة التسمية.")
        XCTAssertEqual(L10n.renderPlural(
            "%lld Lightroom .acr companions will stay untouched beside originals. Louppe never reads or changes Lightroom heavy-edit data.",
            counts: [2], language: "ar"),
            "سيبقى ملفا Lightroom .acr مرافقان دون تغيير بجانب الملفات الأصلية. لا يقرأ Louppe بيانات التحرير المتقدم في Lightroom ولا يغيّرها أبدًا.")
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

    private func withoutDirectionIsolates(_ value: String) -> String {
        // NSString inserts bidi isolation around substituted numbers on some
        // macOS versions. The catalog matrix above verifies those bytes too.
        value.replacingOccurrences(of: "\u{2068}", with: "")
            .replacingOccurrences(of: "\u{2069}", with: "")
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

    func testLanguagePreferencesAndRegionalVariants() {
        XCTAssertEqual(L10n.language(for: ["es-MX", "en-US"]), "es")
        XCTAssertEqual(L10n.language(for: ["zh-CN"]), "zh-Hans")
        XCTAssertEqual(L10n.language(for: ["zh-SG"]), "zh-Hans")
        XCTAssertEqual(L10n.language(for: ["zh-Hant", "pt-BR"]), "pt")
        XCTAssertEqual(L10n.language(for: ["zh-TW"]), "en")
        XCTAssertEqual(L10n.language(for: ["hi-IN"]), "hi")
        XCTAssertEqual(L10n.language(for: ["ar-SA"]), "ar")
        XCTAssertEqual(L10n.language(for: ["fr-FR", "es-ES"]), "es")
        XCTAssertEqual(L10n.language(for: ["en-GB", "ar"]), "en")
        XCTAssertEqual(L10n.language(for: ["de-DE"]), "en")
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

    func testArabicCountersAndPhotographicLabels() {
        let position: L10n.Message = "Item \(7) of \(16)"
        let showing: L10n.Message = "Showing \(7) of \(16)"
        XCTAssertEqual(L10n.render(position, language: "ar"), "العنصر 7 من 16")
        // Toolbar totals are whole clauses: label and count reorder together.
        XCTAssertEqual(L10n.render("  ·  \(18) Yes", language: "ar"), "  ·  نعم 18")
        XCTAssertEqual(L10n.render("  ·  \(4) No", language: "ar"), "  ·  لا 4")
        XCTAssertEqual(L10n.render("  ·  \(18) Yes", language: "zh-Hans"), "  ·  是 18")
        for message in [position, showing] {
            let value = L10n.render(message, language: "ar")
            XCTAssertFalse(value.contains("{"))
            XCTAssertFalse(value.contains("}"))
            XCTAssertTrue(value.contains("7"))
            XCTAssertTrue(value.contains("16"))
        }
        XCTAssertEqual(L10n.render("Exposure", language: "zh-Hans"), "曝光")
        XCTAssertEqual(L10n.render("Camera", language: "zh-Hans"), "相机")
        XCTAssertEqual(L10n.render("File size", language: "ar"), "حجم الملف")
        XCTAssertEqual(L10n.render("Focal length", language: "ar"), "البعد البؤري")
    }

    /// A letter from another non-Latin catalog's script (for example a
    /// Devanagari letter inside an Arabic word) is a typo nobody can see in
    /// review. Latin brand and unit tokens stay allowed everywhere.
    func testCatalogValuesNeverMixArabicDevanagariAndHanLetters() throws {
        let ranges: [(name: String, ranges: [ClosedRange<UInt32>])] = [
            ("ar", [0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF]),
            ("hi", [0x0900...0x097F, 0xA8E0...0xA8FF]),
            ("zh-Hans", [0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF]),
        ]
        func foreign(_ value: String, in language: String) -> String? {
            for script in ranges where script.name != language {
                if value.unicodeScalars.contains(where: { scalar in script.ranges.contains { $0.contains(scalar.value) } }) {
                    return script.name
                }
            }
            return nil
        }
        func strings(_ value: Any) -> [String] {
            if let text = value as? String { return [text] }
            if let dictionary = value as? [String: Any] { return dictionary.values.flatMap(strings) }
            return []
        }
        for language in L10n.supportedLanguages {
            for (key, value) in try catalog(language) {
                XCTAssertNil(foreign(value, in: language), "\(language) value for \(key): \(value)")
            }
            for (key, entry) in try pluralCatalog(language) {
                for value in strings(entry) {
                    XCTAssertNil(foreign(value, in: language), "\(language) plural \(key): \(value)")
                }
            }
        }
    }

    /// Item B: the decision label is Unmarked in every language, and the
    /// review-progress, completion, checkmark and Export-warning copy is gone.
    func testUnmarkedLabelAndRetiredProgressCopy() throws {
        let unmarked = ["en": "Unmarked", "es": "Sin marcar", "pt": "Sem marcação",
                        "zh-Hans": "未标记", "hi": "अचिह्नित", "ar": "بلا تحديد"]
        let retired = ["Undecided", "  ·  {0}/{1} reviewed", "Review complete: {0} Yes · {1} No", "All reviewed",
                       "Review progress and decision totals", "no decision", "Trash No + Undecided…",
                       "Mark or clear Yes", "Mark or clear No", "Decide Yes", "Decide No",
                       "Next Unfinished Folder", "No Date"]
        let retiredPlurals = ["%lld items still undecided in this scope — they won't be exported.",
                              "Trash %lld items marked No or Undecided?"]
        for language in L10n.supportedLanguages {
            let strings = try catalog(language)
            XCTAssertEqual(strings["Unmarked"], unmarked[language], language)
            let nextFolder = try XCTUnwrap(strings["Next Folder with Unmarked Items"], language)
            let term = try XCTUnwrap(unmarked[language])
            XCTAssertTrue(nextFolder.contains(term) || nextFolder.contains(term.lowercased(with: Locale(identifier: language))),
                          "\(language) uses the fixed Unmarked term: \(nextFolder)")
            for key in retired { XCTAssertNil(strings[key], "\(language): \(key)") }
            let path = try XCTUnwrap(L10n.resourceBundle.path(forResource: "Localizable", ofType: "stringsdict",
                                                              inDirectory: nil, forLocalization: language))
            let plurals = try XCTUnwrap(NSDictionary(contentsOfFile: path) as? [String: Any])
            for key in retiredPlurals { XCTAssertNil(plurals[key], "\(language): \(key)") }
            XCTAssertNotNil(plurals["Clear stars and color labels from %lld items. Yes and No decisions stay unchanged. Undo with ⌘Z."])
        }
        XCTAssertEqual(L10n.renderPlural("Clear stars and color labels from %lld items. Yes and No decisions stay unchanged. Undo with ⌘Z.",
                                         counts: [2], language: "ar"),
                       "مسح النجوم والتصنيفات اللونية من عنصرين. تبقى قرارات نعم ولا دون تغيير. تراجع باستخدام ⌘Z.")
    }

    func testUnchangedEnglishTextIsLimitedToBrandsUnitsAndSharedWords() throws {
        let technical: Set<String> = ["Adobe Bridge", "Adobe Lightroom Classic", "Capture One",
                                      // Printed Mac modifier names, also used by localized keyboards.
                                      "Command", "Shift",
                                      "{0} XMP", "{0} fps", "{0} dBFS", "{0} {1} RAW + JPEG",
                                      // Labels and values are already localized; only punctuation is shared.
                                      "{0}: {1}", "{0} · {1}"]
        let shared: [String: Set<String>] = [
            "es": ["Audio", "Color", "Color: {0}", "General", "Manual", "Mono", "No", "  ·  {0} No", "OK", "audio", "{0} s", "s"],
            "pt": ["1 item", "Codec", "Manual", "Mono", "OK", "Picture in Picture", "Volume", "item", "{0} s", "s"]
        ]
        for language in L10n.supportedLanguages where language != "en" {
            let allowed = technical.union(shared[language] ?? [])
            for (key, value) in try catalog(language) where key == value {
                XCTAssertTrue(allowed.contains(key), "Unexpected English fallback in \(language): \(key)")
            }
        }
    }

    func testArabicNumericRangesKeepTheirReadingOrder() {
        XCTAssertEqual(L10n.render("4–5 Stars", language: "ar"), "\u{2066}4–5\u{2069} نجوم")
        XCTAssertTrue(L10n.render("1/8000–60 seconds. Enter a fraction such as 1/30 or seconds such as 2.5. Press Return to apply.", language: "ar")
            .contains("\u{2066}1/8000–60\u{2069}"))
        XCTAssertTrue(L10n.render("sRGB luminance 0–5 / 250–255; rendered preview.", language: "ar")
            .contains("\u{2066}0–5 / 250–255\u{2069}"))
    }

    func testNumericLimitsAndTimeFormatsRemainIntact() throws {
        let contracts: [String: [String]] = [
            "1/8000–60 seconds. Enter a fraction such as 1/30 or seconds such as 2.5. Press Return to apply.": ["1/8000–60", "1/30", "2.5"],
            "0.1–100%. Press Return to apply.": ["0.1–100%"],
            "The XMP packet exceeds Louppe's 64 MiB safety limit.": ["64 MiB"],
            "This file is larger than the 1 MB text preview limit. Open it in another app to read it.": ["1 MB"],
            "Use m:ss or h:mm:ss": ["m:ss", "h:mm:ss"]
        ]
        for language in L10n.supportedLanguages {
            let values = try catalog(language)
            for (key, tokens) in contracts {
                let value = try XCTUnwrap(values[key])
                for token in tokens { XCTAssertTrue(value.contains(token), "\(language): \(key): \(token)") }
            }
            let iso = try XCTUnwrap(values["ISO 100–1,000,000. Press Return to apply."])
            XCTAssertTrue(iso.contains("100–1,000,000") || iso.contains("100–1.000.000"), language)
        }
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

    func testCatalogsKeepProductNamesAndSafetyTokens() throws {
        let tokens = ["RAW", "JPEG", "XMP", ".acr", "xmp:Label", "⌘Z", "ISO",
                      "Capture One", "Adobe Bridge", "Lightroom", "Core Image", "UTF-8", "APFS", "ExFAT"]
        for language in L10n.supportedLanguages {
            for (key, value) in try catalog(language) {
                for token in tokens {
                    let pattern = "(?<![A-Za-z])" + NSRegularExpression.escapedPattern(for: token) + "(?![A-Za-z])"
                    guard key.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil else { continue }
                    XCTAssertNotNil(value.range(of: pattern, options: [.regularExpression, .caseInsensitive]),
                                    "\(language): \(key): \(token)")
                }
            }
        }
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

    func testEachRequestedLanguageLoadsItsOwnBundledText() {
        let expected = ["es": "Copiar", "zh-Hans": "复制", "hi": "कॉपी करें", "pt": "Copiar", "ar": "نسخ"]
        for (language, copy) in expected {
            XCTAssertEqual(L10n.render("Copy", language: language), copy)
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

    @MainActor
    func testArabicMirrorsLeadingLayoutAndKeepsShortcutOrder() throws {
        let english = measuredLayout(language: "en")
        let arabic = measuredLayout(language: "ar")
        XCTAssertLessThan(english.first, english.second)
        XCTAssertGreaterThan(arabic.first, arabic.second)
        XCTAssertEqual(arabic.shortcutDirection, .leftToRight)
        XCTAssertEqual(english.shortcutDirection, .leftToRight)
    }

    @MainActor
    func testRenderedCountersUseGroupedAppLanguageNumbers() async throws {
        let items = (0..<17015).map { index in
            PhotoItem(primaryFile: PhotoFile(id: "\(index).JPG", url: URL(fileURLWithPath: "/tmp/\(index).JPG"),
                captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1, metadataIsLoaded: false))
        }
        let opening = OpeningSessionState(snapshot: .init(items: items), viewMode: .grid, sourceAccess: nil)
        let host = NSHostingView(rootView: VStack {
            FilterCountLabel(label: "Fixture", count: 17015)
            OpeningSessionStatus(state: opening, progress: .init(stage: .metadata, completed: 0, total: 17015))
        }.localizedInterface().environment(\.accessibilityEnabled, true))
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 340, height: 160),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        var visited: Set<ObjectIdentifier> = []
        var strings: [String] = []
        func walk(_ object: NSObject) {
            guard visited.insert(ObjectIdentifier(object)).inserted else { return }
            for name in ["accessibilityLabel", "accessibilityValue", "accessibilityValueDescription"] {
                let selector = NSSelectorFromString(name)
                if object.responds(to: selector),
                   let value = object.perform(selector)?.takeUnretainedValue() as? String { strings.append(value) }
            }
            let children = NSSelectorFromString("accessibilityChildren")
            if object.responds(to: children),
               let values = object.perform(children)?.takeUnretainedValue() as? [NSObject] { values.forEach(walk) }
            if let view = object as? NSView {
                view.subviews.forEach(walk)
                for child in NSAccessibility.unignoredChildren(from: [view]) {
                    if let child = child as? NSObject { walk(child) }
                }
            }
        }
        walk(host)
        let rendered = strings.joined(separator: " | ")
        if let directory = ProcessInfo.processInfo.environment["LOUPPE_COUNTER_SNAPSHOTS"] {
            let output = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let suite = "LouppeCounterCaptures.\(UUID())"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            for appearance in OffscreenCapture.Appearance.allCases {
                try await OffscreenCapture.capture(host.rootView, defaults: defaults, size: CGSize(width: 340, height: 160),
                    title: "App-language counts", appearance: appearance,
                    to: output.appendingPathComponent("counters-\(L10n.language)-\(appearance.rawValue).png"))
            }
        }
        XCTAssertTrue(rendered.contains(L10n.number(17015)), "Missing grouped Filter count: \(rendered)")
        XCTAssertTrue(rendered.contains("\(L10n.number(0)) / \(L10n.number(17015))"),
                      "Opening progress must use app-language digits: \(rendered)")
    }

    @MainActor
    func testRenderedOperationCountersUseAppLanguageInsteadOfMacLocale() async throws {
        let childKey = "LOUPPE_COUNTER_LOCALE_CHILD"
        if ProcessInfo.processInfo.environment[childKey] != "1" {
            // L10n follows launch-time preferences, independently of the Mac locale.
            let log = FileManager.default.temporaryDirectory.appendingPathComponent("LouppeCounterLocale-\(UUID()).log")
            FileManager.default.createFile(atPath: log.path, contents: nil)
            defer { try? FileManager.default.removeItem(at: log) }
            let output = try FileHandle(forWritingTo: log)
            defer { try? output.close() }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            process.arguments = ["xctest", "-AppleLanguages", "(es)", "-AppleLocale", "en_US",
                "-XCTest", "LouppeTests.LocalizationTests/testRenderedOperationCountersUseAppLanguageInsteadOfMacLocale",
                Bundle(for: Self.self).bundlePath]
            var environment = ProcessInfo.processInfo.environment
            environment[childKey] = "1"
            process.environment = environment
            process.standardOutput = output
            process.standardError = output
            try process.run()
            process.waitUntilExit()
            let diagnostics = try String(contentsOf: log, encoding: .utf8)
            XCTAssertEqual(process.terminationStatus, 0, diagnostics)
            return
        }
        XCTAssertEqual(L10n.language, "es")
        XCTAssertEqual(Locale.current.identifier, "en_US")
        XCTAssertEqual(L10n.number(17015), "17.015")

        let store = SessionStore(automaticallyRecoversInterruptedOperations: false)
        let report = PhotosOrganizationReport(disposition: .partial, requested: 17015, verified: 17016,
            alreadyPresent: 17017, missing: 17018, uncertain: 17019, unprocessed: 17020)
        let setup = PhotosOrganizationReviewModel(scopeCounts: [.selected: 17021], phase: .choosing)
        let result = PhotosOrganizationReviewModel(phase: .finished(report))
        func photosView(_ model: PhotosOrganizationReviewModel) -> PhotosOrganizationView {
            PhotosOrganizationView(model: model, onConfirm: { _ in }, onDismiss: {}, onReload: {})
        }
        // Mount the production count controls directly: offscreen ScrollViews
        // omit their body from the accessibility tree on some macOS versions.
        let views: [(String, AnyView, [Int])] = [
            ("Photos scope", AnyView(photosView(setup).setup), [17021]),
            ("Photos result", AnyView(photosView(result).result(report)), Array(17015...17020)),
            ("Export decisions", AnyView(ExportView(store: store).ratingToggle(.yes, count: 17015,
                label: "Yes", in: .constant([.yes]))), [17015]),
            ("Filter facet", AnyView(FilterCountLabel(label: "Fixture", count: 17015)), [17015])
        ]
        for (name, view, counts) in views {
            let host = NSHostingView(rootView: view.frame(width: 680, height: 900).localizedInterface().environment(\.accessibilityEnabled, true))
            let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 680, height: 900),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
            window.orderBack(nil)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            var visited: Set<ObjectIdentifier> = []
            var strings: [String] = []
            func walk(_ object: NSObject) {
                guard visited.insert(ObjectIdentifier(object)).inserted else { return }
                for name in ["accessibilityLabel", "accessibilityValue"] {
                    let selector = NSSelectorFromString(name)
                    if object.responds(to: selector),
                       let value = object.perform(selector)?.takeUnretainedValue() as? String { strings.append(value) }
                }
                for name in ["accessibilityChildren", "accessibilityContents", "accessibilityRows"] {
                    let children = NSSelectorFromString(name)
                    if object.responds(to: children),
                       let values = object.perform(children)?.takeUnretainedValue() as? [NSObject] { values.forEach(walk) }
                }
                if let view = object as? NSView {
                    view.subviews.forEach(walk)
                    for child in NSAccessibility.unignoredChildren(from: [view]) {
                        if let child = child as? NSObject { walk(child) }
                    }
                }
            }
            walk(host)
            let rendered = strings.joined(separator: " | ")
            for count in counts {
                XCTAssertTrue(rendered.contains(L10n.number(count)), "\(name): missing app-language count: \(rendered)")
                XCTAssertFalse(rendered.contains(count.formatted()), "\(name): found Mac-locale count: \(rendered)")
            }
        }
        let cell = ArchiveFoldersView.FolderCell()
        cell.configure(id: "fixture", name: "Fixture", count: 17015)
        XCTAssertEqual(cell.countField.stringValue, "17.015")
        let item = PhotoItem(primaryFile: PhotoFile(id: "fixture.JPG", url: URL(fileURLWithPath: "/tmp/fixture.JPG"),
            captureDate: nil, cameraModel: nil, lensModel: nil, fileSize: 1))
        let evidence = QualityCueEvidence(item: item, analysis: HistogramAnalysis(bins: [], sampleCount: 17020,
            shadowCount: 17015, highlightCount: 17016, width: 1024, height: 768), source: .renderedPreview)
        XCTAssertTrue(evidence.coverageDescription.contains("17.015/17.020; 17.016/17.020"))
    }

    @MainActor
    func testLocalizedPresentationFixtures() throws {
        guard let directory = ProcessInfo.processInfo.environment["LOUPPE_LOCALIZATION_SNAPSHOTS"] else { return }
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent("LouppeLocalizedUI-\(UUID())")
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let suite = "LouppeLocalizedUI.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let photo = fixture.appendingPathComponent("Example {1}.JPG")
        let context = try XCTUnwrap(CGContext(data: nil, width: 240, height: 160, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(photo as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Example", kCGImagePropertyTIFFModel: "QA Camera"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifFNumber: 2.8, kCGImagePropertyExifExposureTime: 0.008,
                                           kCGImagePropertyExifISOSpeedRatings: [400], kCGImagePropertyExifFocalLength: 50,
                                           kCGImagePropertyExifDateTimeOriginal: "2026:10:14 10:00:00"]
        ] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let store = SessionStore(automaticallyRecoversInterruptedOperations: false)
        store.items = [PhotoItem(primaryFile: PhotoFile(
            id: "Example {1}.JPG", url: photo,
            captureDate: nil, cameraModel: "Example Camera", lensModel: "50 mm", fileSize: 12000000,
            rating: .yes
        ))]
        store.phase = .ready
        store.rebuildDerivedDataForTesting()
        #if APP_STORE
        let settings = AnyView(LouppeSettingsView(store: store))
        #else
        let updater = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        let settings = AnyView(LouppeSettingsView(store: store, updates: CheckForUpdatesViewModel(updater: updater.updater)))
        #endif
        let scenes: [(String, AnyView, CGSize)] = [
            ("settings", settings, CGSize(width: 520, height: 600)),
            ("palette", AnyView(ActionPaletteView(store: store)), CGSize(width: 560, height: 480)),
            ("export", AnyView(ExportView(store: store)), CGSize(width: 640, height: 620)),
            ("filter", AnyView(FilterView(store: store)), CGSize(width: 340, height: 560)),
            ("info", AnyView(MetadataPanel(store: store, item: store.items[0])), CGSize(width: 300, height: 650)),
            ("help", AnyView(LouppeHelpView()), CGSize(width: 640, height: 600)),
            ("zoom", AnyView(PhotoZoomControl(store: store)), CGSize(width: 500, height: 80))
        ]
        for (name, view, size) in scenes {
            let host = NSHostingView(rootView: view.localizedInterface().defaultAppStorage(defaults).preferredColorScheme(.dark))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            // A native fixture window, with no production application identity.
            window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
            window.orderBack(nil)
            defer { window.close() }
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            XCTAssertGreaterThan(host.bounds.width, 0, name)
            XCTAssertLessThanOrEqual(host.bounds.width, size.width + 1, name)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            let destination = URL(fileURLWithPath: directory).appendingPathComponent(L10n.language)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            try png.write(to: destination.appendingPathComponent(name + ".png"))
        }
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

    @MainActor
    private func measuredLayout(language: String) -> (first: CGFloat, second: CGFloat, shortcutDirection: LayoutDirection) {
        let first = NSView(frame: .zero)
        let second = NSView(frame: .zero)
        var direction: LayoutDirection = .rightToLeft
        let content = HStack(spacing: 20) {
            LayoutProbe(view: first).frame(width: 40, height: 20)
            LayoutProbe(view: second).frame(width: 40, height: 20)
            DirectionProbe { direction = $0 }
                .environment(\.layoutDirection, .leftToRight)
                .frame(width: 40, height: 20)
        }.localizedInterface(language: language)
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(x: 0, y: 0, width: 200, height: 60)
        host.layoutSubtreeIfNeeded()
        return (first.convert(first.bounds, to: host).midX, second.convert(second.bounds, to: host).midX, direction)
    }
}

private struct LayoutProbe: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private struct DirectionProbe: NSViewRepresentable {
    @Environment(\.layoutDirection) private var direction
    let record: (LayoutDirection) -> Void
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ nsView: NSView, context: Context) { record(direction) }
}
