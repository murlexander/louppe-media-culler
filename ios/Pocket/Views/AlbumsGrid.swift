import SwiftUI

/// The albums of Photos with their covers. A few of them stand in one row after another, and all of them
/// in groups: his own, his folders by name, shared ones and media types.
struct AlbumsGrid: View {
    @Environment(PocketModel.self) private var model
    @Environment(\.dynamicTypeSize) private var textSize
    let showsAll: Bool
    let open: (Source) -> Void
    /// The album whose photos are being listed. That takes a moment when it holds tens of thousands.
    @State private var opening: String?

    var body: some View {
        if let shelves = model.shelves {
            // Large text needs the width for the names.
            let width: CGFloat = textSize.isAccessibilitySize ? 280 : 104
            LazyVGrid(columns: [GridItem(.adaptive(minimum: width), spacing: 12, alignment: .top)], alignment: .leading, spacing: 16) {
                if showsAll, model.recentAlbums.count > HomeCount.albums {
                    ForEach(shelves) { shelf in
                        Section {
                            cards(shelf.albums)
                        } header: {
                            Text(shelf.title).font(.headline).foregroundStyle(Color.quiet).frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
                        }
                    }
                } else {
                    cards(Array(model.recentAlbums.prefix(HomeCount.albums)))
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, minHeight: 200)
        }
    }

    private func cards(_ albums: [PhotoLibrary.Album]) -> some View {
        ForEach(albums) { album in
            Button { show(album) } label: { AlbumCard(album: album, isOpening: opening == album.id) }.buttonStyle(.plain)
        }
    }

    private func show(_ album: PhotoLibrary.Album) {
        guard opening == nil else { return }
        opening = album.id
        Task {
            open(await model.source(for: album))
            opening = nil
        }
    }
}

private struct AlbumCard: View {
    @Environment(PocketModel.self) private var model
    let album: PhotoLibrary.Album
    let isOpening: Bool

    /// What the number of photos marked Yes depends on.
    private struct Count: Equatable { let album: PhotoLibrary.Album; let revision: Int; let picks: [String] }

    var body: some View {
        let picks = model.albumPicks[album.id] ?? 0
        VStack(alignment: .leading, spacing: 6) {
            Color.clear.aspectRatio(1, contentMode: .fit)
                .overlay { if let cover = album.cover { LibraryImage(id: cover, size: .tile(400)) } }
                .overlay { if isOpening { ProgressView().padding(12).background(.regularMaterial, in: .circle) } }
                .clipShape(.rect(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(album.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                HStack(spacing: 8) {
                    Text("\(album.count)").foregroundStyle(Color.quiet)
                    if picks > 0 { Text("\(picks) Yes").foregroundStyle(Color.yes) }
                }
                .font(.footnote).monospacedDigit()
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(album.title), \(album.count == 1 ? "1 picture" : "\(album.count) pictures")" + (picks > 0 ? ", \(picks) marked Yes" : ""))
        .accessibilityIdentifier("album")
        .task(id: Count(album: album, revision: model.revision, picks: model.decisions.order)) { await model.countPicks(in: album) }
    }
}
