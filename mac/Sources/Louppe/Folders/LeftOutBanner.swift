import SwiftUI

/// Names the folders and media files a review leaves out because macOS can't
/// read their names (`FolderScanner.Inventory.leftOut`). It has no ✕: until
/// they are renamed, photos are missing from the review, and someone could
/// format the card believing it was all shown.
struct LeftOutBanner: View {
    let items: LeftOutItems

    var body: some View {
        StatusBanner(systemImage: items.folders.isEmpty ? "doc.questionmark" : "folder.badge.questionmark",
                     emphasis: .warning, voiceOverLabel: Self.voiceOverLabel(for: items)) {
            Text(Self.message(for: items))
        }
        .help(Self.names(of: items))
    }

    /// Names the first item, a folder if there is one, and counts the rest.
    static func message(for items: LeftOutItems, name: (String) -> String = LeftOutText.shortName) -> String {
        guard let path = items.folders.first.first ?? items.files.first.first else { return "" }
        let first = name(path)
        let others = items.count - 1
        let text = if items.files.isEmpty {
            others == 0
                ? L10n.text("“\(first)” isn’t shown because macOS can’t read its name. Rename it on the computer that made it, then rescan.")
                : L10n.plural("“%@” and %lld more folders aren’t shown because macOS can’t read their names. Rename them on the computer that made them, then rescan.", others, arguments: [first])
        } else if items.folders.isEmpty {
            others == 0
                ? L10n.text("The file “\(first)” isn’t shown because macOS can’t read its name. Rename it on the computer that made it, then rescan.")
                : L10n.plural("“%@” and %lld more files aren’t shown because macOS can’t read their names. Rename them on the computer that made them, then rescan.", others, arguments: [first])
        } else {
            L10n.plural("“%@” and %lld more items aren’t shown because macOS can’t read their names. Rename them on the computer that made them, then rescan.", others, arguments: [first])
        }
        return L10n.paragraph(text)
    }

    /// The message with the name in full, then the names when there are more.
    static func voiceOverLabel(for items: LeftOutItems) -> String {
        let message = message(for: items, name: LeftOutText.name)
        return items.count > 1 ? message + "\n" + names(of: items) : message
    }

    /// One name a line, folders first, then how many aren't listed.
    static func names(of items: LeftOutItems) -> String {
        let listed = items.folders.first + items.files.first
        var lines = listed.map(LeftOutText.name)
        if items.count > listed.count { lines.append(L10n.plural("…and %lld more", items.count - listed.count)) }
        return lines.joined(separator: "\n")
    }
}
