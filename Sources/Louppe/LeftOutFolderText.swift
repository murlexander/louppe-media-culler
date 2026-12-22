import Foundation

/// Text about folders a scan leaves out because macOS can't read their names
/// (`FolderScanner.Inventory.leftOutFolders`).
enum LeftOutFolderText {
    /// Longest name shown in the banner; its help and VoiceOver give it in full.
    static let maximumVisibleNameLength = 40
    private static let maximumListedNames = 5

    /// Why saved decisions block an opening, and which folders to rename. Names
    /// are in full: this is the only place that shows them.
    static func savedDecisionsMessage(for folders: [String]) -> String {
        var names = folders.prefix(maximumListedNames).map { L10n.paragraph(name($0)) }
        if folders.count > names.count { names.append("…") }
        return L10n.text("Some saved decisions are for files that weren’t found. They may be in a folder macOS can’t open because it can’t read the name. Rename that folder on the computer that made it, then open this folder again. Nothing was changed.\n\nFolders left out:\n\(names.joined(separator: "\n"))")
    }

    /// The name on one line, with its own direction inside an Arabic sentence.
    static func name(_ folder: String) -> String { isolated(sanitized(folder)) }

    static func shortName(_ folder: String) -> String {
        let name = sanitized(folder)
        guard name.count > maximumVisibleNameLength else { return isolated(name) }
        let kept = maximumVisibleNameLength - 1
        return isolated(name.prefix(kept - kept / 2) + "…" + name.suffix(kept / 2))
    }

    /// Another computer wrote these names: a line break or a direction mark in
    /// one could rearrange the sentence around it.
    private static func sanitized(_ folder: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in folder.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: result.append("\u{FFFD}")
            default: result.append(scalar.properties.isBidiControl ? "\u{FFFD}" : scalar)
            }
        }
        return String(result)
    }

    private static func isolated(_ name: some StringProtocol) -> String { "\u{2068}\(name)\u{2069}" }
}
