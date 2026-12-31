import Foundation
import os

/// Presentation only. English keys never replace stored identifiers, XMP values,
/// filename recipes, or keyboard equivalents. Each message is translated as a
/// whole; numbered interpolation slots let translators reorder its arguments.
enum L10n {
    static let supportedLanguages = ["en", "es", "zh-Hans", "hi", "pt", "ar"]
    static let language = language(for: Locale.preferredLanguages)
    static let locale = Locale(identifier: language)
    static var isRightToLeft: Bool { language == "ar" }

    static func language(for preferences: [String]) -> String {
        for preference in preferences {
            let tag = preference.replacingOccurrences(of: "_", with: "-").lowercased()
            let base = tag.split(separator: "-").first.map(String.init) ?? tag
            if base == "zh" {
                // Do not present Simplified Chinese as a Traditional translation.
                if tag.contains("hant") || tag.contains("-tw") || tag.contains("-hk") || tag.contains("-mo") { continue }
                return "zh-Hans"
            }
            if ["en", "es", "hi", "pt", "ar"].contains(base) { return base }
        }
        return "en"
    }

    #if LOUPPE_TESTING
    // The standalone regression harnesses intentionally have no SwiftPM bundle.
    static let resourceBundle = Bundle.main
    #else
    static let resourceBundle: Bundle = {
        // A packaged app owns its resource bundle in Contents/Resources; look
        // there first. Bundle.module serves XCTest and unpackaged products.
        if let resources = Bundle.main.resourceURL,
           let bundled = Bundle(url: resources.appendingPathComponent("Louppe_Louppe.bundle")) {
            return bundled
        }
        return Bundle.module
    }()
    #endif

    private static let languageBundles: [String: Bundle] = {
        Dictionary(uniqueKeysWithValues: supportedLanguages.compactMap { language in
            guard let root = resourceBundle.resourceURL,
                  let bundle = Bundle(url: root.appendingPathComponent(language + ".lproj")) else { return nil }
            return (language, bundle)
        })
    }()

    static func text(_ message: Message) -> String {
        render(message, language: language)
    }

    /// The raw count selects a stringsdict rule; its separate display argument
    /// uses grouping in the app language. Additional arguments are literal text.
    static func plural(_ key: StaticString, _ count: Int, arguments: [String] = []) -> String {
        renderPlural(String(describing: key), counts: [count], arguments: arguments, language: language)
    }

    /// Multiple counts keep agreement for each noun inside one translated message.
    static func plural(_ key: StaticString, counts: [Int], arguments: [String] = []) -> String {
        renderPlural(String(describing: key), counts: counts, arguments: arguments, language: language)
    }

    /// A translated sentence shown as its own paragraph. An Arabic sentence
    /// that starts with a Latin name ("Louppe مجاني…") would take
    /// left-to-right order from that first word; a leading right-to-left
    /// mark keeps it in the interface direction on every macOS version.
    /// Never for filenames, paths or single labels.
    static func paragraph(_ text: String) -> String {
        isRightToLeft ? "\u{200F}" + text : text
    }

    static func number(_ value: Int) -> String {
        value.formatted(.number.locale(locale))
    }

    static func pluralFormat(forKey key: String, language: String) -> String {
        if let format = languageBundles[language]?.localizedString(forKey: key, value: nil, table: "Localizable"),
           format != key {
            return format
        }
        return languageBundles["en"]?.localizedString(forKey: key, value: key, table: "Localizable") ?? key
    }

    static func renderPlural(
        _ key: String, counts: [Int], arguments: [String] = [], language: String
    ) -> String {
        let locale = Locale(identifier: supportedLanguages.contains(language) ? language : "en")
        let values: [any CVarArg] = counts.flatMap { count -> [any CVarArg] in
            [Int64(count), count.formatted(.number.locale(locale))]
        } + arguments.map { $0 as any CVarArg }
        let format = pluralFormat(forKey: key, language: language)
        if format == key {
            // A missing English entry still has the source key's %lld/%@
            // contract, not the catalog's interleaved raw/display arguments.
            // Insert literals once so filenames containing formats stay intact.
            let expression = try! NSRegularExpression(pattern: "%%|%lld|%@")
            var result = ""
            var cursor = key.startIndex
            var countIndex = 0
            var argumentIndex = 0
            for match in expression.matches(in: key, range: NSRange(key.startIndex..., in: key)) {
                guard let range = Range(match.range, in: key) else { continue }
                result += key[cursor..<range.lowerBound]
                switch key[range] {
                case "%lld" where counts.indices.contains(countIndex):
                    result += counts[countIndex].formatted(.number.locale(locale))
                    countIndex += 1
                case "%@" where arguments.indices.contains(argumentIndex):
                    result += arguments[argumentIndex]
                    argumentIndex += 1
                case "%%": result += "%"
                default: result += key[range]
                }
                cursor = range.upperBound
            }
            return result + key[cursor...]
        }
        return String(format: format, locale: locale, arguments: values)
    }

    /// For explicitly identified display labels whose English spelling also
    /// belongs to a persisted enum or metadata field. Never pass filenames here.
    static func label(_ english: String) -> String {
        render(Message(stringLiteral: english), language: language)
    }

    static func render(_ message: Message, language: String) -> String {
        substitute(message.arguments, into: template(forKey: message.key, language: language))
    }

    /// Validated templates by language and key. The language bundles are
    /// loaded once per process and never change, so neither do these.
    /// Keys are source strings, not interpolated values; the cap only guards
    /// against a caller passing unbounded text.
    private struct TemplateKey: Hashable { let language: String; let key: String }
    private static let validatedTemplates = OSAllocatedUnfairLock(initialState: [TemplateKey: String]())
    private static let validatedTemplateLimit = 8_192

    private static func template(forKey key: String, language: String) -> String {
        let cacheKey = TemplateKey(language: language, key: key)
        if let cached = validatedTemplates.withLock({ $0[cacheKey] }) { return cached }
        let translated = languageBundles[language]?.localizedString(
            forKey: key, value: key, table: "Localizable"
        ) ?? key
        let template = isValidTemplate(translated, for: key) ? translated : key
        validatedTemplates.withLock {
            if $0.count < validatedTemplateLimit { $0[cacheKey] = template }
        }
        return template
    }

    /// Also used by regression tests to exercise damaged catalog entries.
    static func render(_ message: Message, translation: String) -> String {
        // Count matching slots AND reject stray braces: the old count-only check
        // accepted Arabic counters such as "{0} } {1} {مراجعة }".
        // Validate before substitution; braces in user filenames are literal data.
        substitute(message.arguments, into: isValidTemplate(translation, for: message.key) ? translation : message.key)
    }

    private static func substitute(_ arguments: [String], into template: String) -> String {
        guard !arguments.isEmpty else { return template }
        // Scan the template once. Never interpret braces inside inserted filenames
        // or error descriptions as another slot; these values remain byte-for-byte.
        var output = ""
        var rest = template[...]
        while let open = rest.utf8.firstIndex(of: UInt8(ascii: "{")) {
            let slot = rest.index(after: open)
            if let end = rest[slot...].utf8.firstIndex(of: UInt8(ascii: "}")),
               let index = Int(rest[slot..<end]),
               arguments.indices.contains(index) {
                output += rest[..<open]
                output += arguments[index]
                rest = rest[rest.index(after: end)...]
            } else {
                output += rest[...open]
                rest = rest[slot...]
            }
        }
        return output + rest
    }

    private static let placeholderExpression = try! NSRegularExpression(pattern: #"\{([0-9]+)\}"#)

    static func isValidTemplate(_ translation: String, for key: String) -> Bool {
        guard !translation.isEmpty, placeholders(in: translation) == placeholders(in: key) else { return false }
        let range = NSRange(translation.startIndex..., in: translation)
        let matches = placeholderExpression.matches(in: translation, range: range)
        guard matches.count == placeholders(in: translation).values.reduce(0, +) else { return false }
        let literal = placeholderExpression.stringByReplacingMatches(
            in: translation, range: NSRange(translation.startIndex..., in: translation), withTemplate: ""
        )
        return !literal.contains("{") && !literal.contains("}")
    }

    static func placeholders(in value: String) -> [Int: Int] {
        let expression = placeholderExpression
        var result: [Int: Int] = [:]
        for match in expression.matches(in: value, range: NSRange(value.startIndex..., in: value)) {
            if let range = Range(match.range(at: 1), in: value), let slot = Int(value[range]) {
                result[slot, default: 0] += 1
            }
        }
        return result
    }

    struct Message: ExpressibleByStringLiteral, ExpressibleByStringInterpolation {
        let key: String
        let arguments: [String]

        init(key: String, arguments: [String]) {
            self.key = key
            self.arguments = arguments
        }

        init(stringLiteral value: String) {
            key = value
            arguments = []
        }

        init(stringInterpolation: StringInterpolation) {
            key = stringInterpolation.key
            arguments = stringInterpolation.arguments
        }

        struct StringInterpolation: StringInterpolationProtocol {
            var key = ""
            var arguments: [String] = []

            init(literalCapacity: Int, interpolationCount: Int) {
                key.reserveCapacity(literalCapacity)
                arguments.reserveCapacity(interpolationCount)
            }

            mutating func appendLiteral(_ literal: String) { key += literal }

            mutating func appendInterpolation<T>(_ value: T) {
                key += "{\(arguments.count)}"
                arguments.append(String(describing: value))
            }
        }
    }
}
