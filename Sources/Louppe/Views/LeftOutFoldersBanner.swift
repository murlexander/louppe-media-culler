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
        .help(folders.map(LeftOutFolderText.name).joined(separator: "\n"))
    }

    static func message(for folders: [String], name: (String) -> String = LeftOutFolderText.shortName) -> String {
        guard let first = folders.first else { return "" }
        guard folders.count > 1 else {
            return L10n.paragraph(L10n.text("“\(name(first))” isn’t shown because macOS can’t read its name. Rename it on the computer that made it, then rescan."))
        }
        return L10n.paragraph(L10n.plural(
            "“%@” and %lld more folders aren’t shown because macOS can’t read their names. Rename them on the computer that made them, then rescan.",
            folders.count - 1, arguments: [name(first)]))
    }

    /// The message with the name in full, then every name when there are more.
    static func voiceOverLabel(for folders: [String]) -> String {
        let message = message(for: folders, name: LeftOutFolderText.name)
        guard folders.count > 1 else { return message }
        return message + "\n" + folders.map(LeftOutFolderText.name).joined(separator: "\n")
    }
}
