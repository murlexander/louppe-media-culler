import Foundation
import XCTest

/// Rules for everyone who changes the app, people and agents alike.
final class SourceConventionsTests: XCTestCase {
    private struct Rule {
        let advice: String, pattern: String
        /// The one file that may break the rule.
        var exception: String?
    }

    func testAppSourcesFollowTheRules() throws {
        let rules = [
            Rule(advice: "Use native automatic pickers in grouped Forms, or a borderless button Menu elsewhere.",
                 pattern: #"\.pickerStyle\s*\(\s*\.menu\s*\)|\.menuStyle\s*\(\s*\.(?:borderedButton|borderlessButton)\s*\)|\b(?:BorderedButtonMenuStyle|BorderlessButtonMenuStyle)\b"#),
            Rule(advice: "Use Color.louppeAccent, or louppeFilledAccent under native white text.", pattern: #"\baccentColor\b"#),
            Rule(advice: "Use semantic system colors or named colors from Palette.swift.",
                 pattern: ##"\bColor\s*(?:\.\s*init\s*)?\(\s*(?:red\s*:|\.sRGB(?:Linear)?\b|hue\s*:)|\bNSColor\s*(?:\.\s*init\s*)?\(\s*(?:red|srgbRed|calibratedRed|deviceRed)\s*:|#colorLiteral\b|\b(?:Color|NSColor)\s*(?:\.\s*init\s*)?\(\s*(?:hex\w*\s*:|"#[0-9A-Fa-f]{3,8}")"##,
                 exception: "Palette.swift"),
            Rule(advice: "Use L10n.plural for count agreement.", pattern: #"(?:==\s*1|==\s*\.one)\s*\?\s*L10n\.text\s*\(\s*""#),
        ]
        for file in try swiftFiles(in: "Sources") {
            let source = try String(contentsOf: file, encoding: .utf8)
            for rule in rules where rule.exception != file.lastPathComponent {
                XCTAssertNil(source.range(of: rule.pattern, options: .regularExpression), "\(relativePath(file)): \(rule.advice)")
            }
        }
    }

    func testBareEnglishCountsAreLocalized() throws {
        // Capture the optional L10n call with the whole literal, rather than matching its inner quote again.
        let expression = try NSRegularExpression(pattern:
            #"(?:(L10n\s*\.\s*(?:text|label|plural)\s*\(\s*))?"(?:1 [A-Za-z]+(?: [^"\\\n]*)?|(?:[0-9]+|\\\([^"\\\n]*\)) (?:items?|files?|folders?|media files?|stars?))""#)
        for file in try swiftFiles(in: "Sources/Louppe") {
            // This exact persisted folder-name recipe is not presentation text.
            let source = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(
                of: #"return rating == .one ? "1 Star" : "\(rating.count) Stars""#, with: "")
            let bare = expression.matches(in: source, range: NSRange(source.startIndex..., in: source))
                .filter { $0.range(at: 1).location == NSNotFound }
            XCTAssertEqual(bare.count, 0, "\(relativePath(file)): use L10n.text or L10n.plural for counts.")
        }
    }

    func testPopoversUseTheSharedSurface() throws {
        // Popover content applies louppePopoverSurface() last, so nothing outside
        // it keeps the material from filling the arrow. Sort and Filter get it
        // from CompactToolbarPopover. Only the language rule may follow it.
        let expression = try NSRegularExpression(
            pattern: #"\.popover\s*\([^{]*\{(.*?)\n\s*\}"#, options: .dotMatchesLineSeparators)
        let ending = #"(?:\.louppePopoverSurface\(\)|(?:SortView|FilterView)\(store: store\))\s*(?:\.localizedInterface\(\)\s*)?$"#
        let sessionToolbar = ["SessionView.swift", "SessionToolbar.swift", "SessionToolbarItems.swift", "SessionStatus.swift"]
        var popovers = 0, toolbarPopovers = 0
        for file in try swiftFiles(in: "Sources/Louppe") {
            let source = try String(contentsOf: file, encoding: .utf8)
            for match in expression.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                popovers += 1
                let content = String(source[try XCTUnwrap(Range(match.range(at: 1), in: source))])
                    .replacingOccurrences(of: #"(?m)^\s*//.*$"#, with: "", options: .regularExpression)
                XCTAssertNotNil(content.range(of: ending, options: .regularExpression),
                                "\(relativePath(file)): popover content must end with louppePopoverSurface(): \(content)")
                XCTAssertFalse(content.contains("appBackground"), relativePath(file))
                // Without this inside the content, Arabic toolbar popovers lay out left to right.
                if sessionToolbar.contains(file.lastPathComponent) {
                    toolbarPopovers += 1
                    XCTAssertTrue(content.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(".localizedInterface()"), content)
                }
            }
        }
        XCTAssertGreaterThanOrEqual(popovers, 3)
        XCTAssertEqual(toolbarPopovers, 3, "Filter, Sort and the review tips")
        let scaffold = try appSource("CompactToolbarPopover.swift")
        XCTAssertNotNil(scaffold.range(of: #"\.louppePopoverSurface\(\)\s*\}\s*\}\s*$"#, options: .regularExpression),
                        "CompactToolbarPopover must end its body with louppePopoverSurface()")
    }

    func testWindowRaisingTestsRequireForegroundGate() throws {
        let pattern = #"\b(?:makeKeyAndOrderFront|orderFrontRegardless)\s*\(|\bNSApp\s*\.\s*activate\s*\(|\bNSApplication\s*\.\s*shared\s*\.\s*activate\s*\(|\bactivate\s*\(\s*ignoringOtherApps\s*:|\bsetActivationPolicy\s*\(\s*\.regular|\bLouppeApplicationDelegate\s*\("#
        let raising = try NSRegularExpression(pattern: pattern)
        for file in try swiftFiles(in: "Tests") {
            guard !["ForegroundUI.swift", "SourceConventionsTests.swift"].contains(file.lastPathComponent) else { continue }
            let source = try String(contentsOf: file, encoding: .utf8)
            guard raising.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)) != nil else { continue }
            XCTAssertTrue(source.contains("requireForegroundUI("),
                "\(relativePath(file)): window-raising tests must call requireForegroundUI() before every raising path, including paths through shared helpers.")
        }
    }

    private func swiftFiles(in directory: String) throws -> [URL] {
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(
            at: repositoryRoot.appendingPathComponent(directory),
            includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]))
        let files = try enumerator.compactMap { entry -> URL? in
            guard let url = entry as? URL, url.pathExtension == "swift",
                  try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return nil }
            return url
        }.sorted { $0.path < $1.path }
        XCTAssertFalse(files.isEmpty, "no Swift files in \(directory)")
        return files
    }

    private func relativePath(_ file: URL) -> String {
        String(file.path.dropFirst(repositoryRoot.path.count + 1))
    }
}
