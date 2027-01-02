import Foundation

struct ActionPaletteAction: Identifiable {
    let id: String
    let category: String
    let title: String
    let detail: String
    let symbol: String
    var shortcut: String? = nil
    let keywords: [String]
    let isEnabled: Bool
    /// Why it is off, when there is more to say than "not available".
    var unavailableReason: String? = nil
    let perform: @MainActor () -> Void
}

/// Titles and intentional aliases outrank incidental words in descriptions.
enum ActionPaletteSearch {
    static func results(
        for query: String,
        in actions: [ActionPaletteAction]
    ) -> [ActionPaletteAction] {
        let words = tokens(query)
        guard !words.isEmpty else { return actions }
        return actions.enumerated().compactMap { index, action -> (Int, Int, ActionPaletteAction)? in
            guard let score = score(action, words: words) else { return nil }
            return (score, index, action)
        }
        .sorted { left, right in
            left.0 == right.0 ? left.1 < right.1 : left.0 > right.0
        }
        .map { $0.2 }
    }

    private static func score(_ action: ActionPaletteAction, words: [String]) -> Int? {
        let title = tokens(action.title)
        let aliases = action.keywords.map(tokens)
        let detail = tokens(action.detail)
        let category = tokens(action.category)
        let sources = [title] + aliases + [detail, category]
        guard words.allSatisfy({ word in
            sources.contains { source in source.contains { $0.hasPrefix(word) } }
        }) else { return nil }

        if title == words { return 1_000 }
        if aliases.contains(words) { return 900 }
        if containsSequence(title, words) { return 800 }
        if aliases.contains(where: { containsSequence($0, words) }) { return 700 }
        if words.allSatisfy({ word in title.contains { $0.hasPrefix(word) } }) { return 600 }
        if aliases.contains(where: { alias in
            words.allSatisfy { word in alias.contains { $0.hasPrefix(word) } }
        }) { return 500 }
        if words.allSatisfy({ word in
            ([title] + aliases).contains { $0.contains { $0.hasPrefix(word) } }
        }) { return 400 }
        if words.allSatisfy({ word in detail.contains { $0.hasPrefix(word) } }) { return 200 }
        if words.allSatisfy({ word in category.contains { $0.hasPrefix(word) } }) { return 100 }
        return 50
    }

    private static func containsSequence(_ haystack: [String], _ needle: [String]) -> Bool {
        guard !needle.isEmpty, needle.count <= haystack.count else { return false }
        return (0...(haystack.count - needle.count)).contains { offset in
            zip(needle, haystack[offset..<(offset + needle.count)])
                .allSatisfy { pair in pair.1.hasPrefix(pair.0) }
        }
    }

    private static func tokens(_ value: String) -> [String] {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }
}
