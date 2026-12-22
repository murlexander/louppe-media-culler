import SwiftUI

/// Names the folders a review leaves out because macOS can't read their names
/// (`FolderScanner.Inventory.leftOutFolders`). It has no ✕: until the folder
/// is renamed, its photos are missing from the review, and someone could
/// format the card believing it was all shown.
struct LeftOutFoldersBanner: View {
    let folders: [String]

    var body: some View {
        StatusBanner(systemImage: "folder.badge.questionmark", emphasis: .warning,
                     voiceOverLabel: Self.voiceOverLabel(for: folders)) {
            Text(Self.message(for: folders))
        }
        .help(folders.map(Self.isolated).joined(separator: "\n"))
    }

    static func message(for folders: [String]) -> String {
        guard let first = folders.first else { return "" }
        guard folders.count > 1 else {
            return L10n.paragraph(L10n.text("“\(isolated(first))” isn’t shown because macOS can’t read its name. Rename it on the computer that made it, then rescan."))
        }
        return L10n.paragraph(L10n.plural(
            "“%@” and %lld more folders aren’t shown because macOS can’t read their names. Rename them on the computer that made them, then rescan.",
            folders.count - 1, arguments: [isolated(first)]))
    }

    /// The message, then every name when it doesn't already hold them all.
    static func voiceOverLabel(for folders: [String]) -> String {
        guard folders.count > 1 else { return message(for: folders) }
        return message(for: folders) + "\n" + folders.map(isolated).joined(separator: "\n")
    }

    /// A folder name keeps its own direction inside an Arabic sentence.
    private static func isolated(_ name: String) -> String { "\u{2068}\(name)\u{2069}" }
}
