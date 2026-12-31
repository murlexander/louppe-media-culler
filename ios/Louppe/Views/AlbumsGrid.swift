import SwiftUI

/// Every album, or those of one folder, as Photos arranges them. A folder opens on a screen of its own.
struct AlbumsScreen: View {
    @Environment(LouppeModel.self) private var model
    @Environment(\.dynamicTypeSize) private var textSize
    let folder: String?
    let open: (Source, Page) -> Void
    let enter: (String) -> Void
    @State private var width: CGFloat = 0

    var body: some View {
        let one = folder.map { id in model.shelves?.lazy.compactMap { $0.folder(id) }.first }
        let shelves = folder == nil ? model.shelves ?? [] : [one ?? nil].compactMap { $0 }
        ScrollView {
            AlbumsGrid(columns: HomeCount.columns(in: width, atLeast: AlbumsGrid.least(textSize), spacing: 12), shelves: shelves, hasTitles: folder == nil, enter: enter) { open($0, folder.map(Page.folder) ?? .albums) }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .scenePadding(.horizontal).padding(.vertical, 12)
        }
        .overlay { if shelves.isEmpty { if model.shelves == nil { ProgressView() } else { ContentUnavailableView("No Albums", systemImage: "rectangle.stack") } } }
        .navigationTitle(folder == nil ? "Albums" : shelves.first?.title ?? "")
        .navigationBarTitleDisplayMode(folder == nil ? .large : .inline)
    }
}

/// Albums and folders with their covers.
struct AlbumsGrid: View {
    @Environment(LouppeModel.self) private var model
    let columns: Int
    let shelves: [PhotoLibrary.Shelf]
    var hasTitles = false
    /// Shapes for albums that Photos has not named yet.
    var awaited = 0
    /// The places that are kept, filled or not.
    var room = 0
    /// Into a folder, by the keyboard. A tap follows its link.
    var enter: (String) -> Void = { _ in }
    let open: (Source) -> Void
    @State private var opening = AlbumOpening()

    /// Large text needs the width for the names.
    static func least(_ size: DynamicTypeSize) -> CGFloat { size.isAccessibilitySize ? 280 : 104 }

    var body: some View {
        let filled = hasTitles ? 0 : shelves.reduce(0) { $0 + $1.entries.count }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: columns), alignment: .leading, spacing: 12) {
            ForEach(shelves) { shelf in
                Section {
                    ForEach(shelf.entries) { entry in
                        switch entry {
                        case .album(let album): Button { opening.show(album, in: model, then: open) } label: { AlbumCard(album: album, isOpening: opening.slow == album.id) }.buttonStyle(ReadsAhead { opening.touch(album, in: model) })
                            .reached { opening.show(album, in: model, then: open) }
                        case .folder(let folder): NavigationLink(value: Page.folder(folder.id)) { AlbumFolderCard(folder: folder) }.buttonStyle(.plain)
                            .reached { enter(folder.id) }
                        }
                    }
                    // A place without an album is as large as one, so a row is as tall with it as without. Outside the section it
                    // would begin a row of its own.
                    if shelf.id == shelves.last?.id {
                        ForEach(filled..<max(filled, filled + awaited, room), id: \.self) { place in
                            AlbumPlace { if place < filled + awaited { Color(uiColor: .secondarySystemFill) } } words: {
                                if place < filled + awaited { VStack(alignment: .leading, spacing: 8) { HomeBar(width: 64, height: 11); HomeBar(width: 28, height: 9) }.padding(.top, 3) }
                            }
                            .accessibilityHidden(true)
                        }
                    }
                } header: {
                    if hasTitles { Text(shelf.title).font(.title3.bold()).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8).accessibilityAddTraits(.isHeader) }
                }
            }
        }

        // Gone elsewhere, he doesn't want it to open later.
        .onDisappear { opening.cancel() }
    }
}

/// The album whose photos are being listed. That takes a moment when it holds tens of thousands.
@MainActor @Observable final class AlbumOpening {
    private(set) var id: String?
    /// The same album once that takes long enough to be shown. Most open before the eye could take in a wheel.
    private(set) var slow: String?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var early: (id: String, at: ContinuousClock.Instant, list: Task<Source, Never>)?

    /// A finger is down on it. Until the tap ends, a good part of the list is there.
    func touch(_ album: PhotoLibrary.Album, in model: LouppeModel) {
        guard id == nil else { return }
        early?.list.cancel()
        early = (album.id, .now, Task {
            let source = await model.source(for: album)
            await ImageLoader.shared.expect(source.photos)
            return source
        })
    }

    func show(_ album: PhotoLibrary.Album, in model: LouppeModel, then open: @escaping (Source) -> Void) {
        guard id == nil else { return }
        id = album.id
        // One from a finger that then scrolled may be out of date.
        let early = early.flatMap { $0.id == album.id && .now - $0.at < .seconds(2) ? $0.list : nil }
        self.early = nil
        work = Task {
            let wait = Task { try? await Task.sleep(for: .milliseconds(200)); if !Task.isCancelled { slow = album.id } }
            let source = if let early { await early.value } else { await model.source(for: album) }
            wait.cancel()
            (id, slow) = (nil, nil)
            if !Task.isCancelled { open(source) }
        }
    }

    func cancel() { work?.cancel() }
}

/// A folder of albums, with the covers of the first four in it.
private struct AlbumFolderCard: View {
    let folder: PhotoLibrary.Shelf

    var body: some View {
        let albums = folder.albums, count = albums.count == 1 ? "1 album" : "\(albums.count) albums", covers = Array(albums.compactMap(\.cover).prefix(4))
        VStack(alignment: .leading, spacing: 6) {
            Color(uiColor: .secondarySystemFill).aspectRatio(1, contentMode: .fit)
                .overlay {
                    Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                        ForEach(0..<2) { row in
                            GridRow { ForEach(0..<2) { column in cover(row * 2 + column, of: covers) } }
                        }
                    }
                    .padding(8)
                }
                .clipShape(.rect(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(count).font(.footnote).foregroundStyle(Color.quiet).monospacedDigit()
            }
        }
        .contentShape(.rect)
        .pointed(.rect(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(folder.title), folder, \(count)")
        .accessibilityIdentifier("folder")
    }

    @ViewBuilder private func cover(_ index: Int, of covers: [String]) -> some View {
        if covers.indices.contains(index) { LibraryImage(id: covers[index], size: .tile(200)).clipShape(.rect(cornerRadius: 6, style: .continuous)) } else { Color.clear }
    }
}

/// The room of an album: a square, and under it two lines of name and one of numbers, whatever it holds. So every
/// row is as tall as the next, and a longer name moves nothing.
struct AlbumPlace<Picture: View, Words: View>: View {
    @ViewBuilder let picture: Picture
    @ViewBuilder let words: Words

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear.aspectRatio(1, contentMode: .fit).overlay { picture }.clipShape(.rect(cornerRadius: 12, style: .continuous))
            // Never seen. It only measures the lines, with the 2 points between them.
            Text("\(Text("A\nA\n").font(.subheadline.weight(.semibold)))\(Text("A").font(.footnote))").padding(.bottom, 2).hidden()
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .topLeading) { words }
        }
    }
}

private struct AlbumCard: View {
    @Environment(LouppeModel.self) private var model
    let album: PhotoLibrary.Album
    let isOpening: Bool

    /// What the number of photos marked Yes depends on.
    private struct Count: Equatable { let album: PhotoLibrary.Album; let revision: Int; let picks: [String] }

    var body: some View {
        let picks = model.albumPicks[album.id] ?? 0
        AlbumPlace {
            Color.clear
                .overlay { if let cover = album.cover { LibraryImage(id: cover, size: .tile(ImageLoader.quickSide), cover: .album) } }
                .overlay { if isOpening { ProgressView().padding(12).background(.regularMaterial, in: .circle) } }
                .moves(with: isOpening)
        } words: {
            VStack(alignment: .leading, spacing: 2) {
                Text(album.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                HStack(spacing: 8) {
                    Text("\(album.count)").foregroundStyle(Color.quiet).lineLimit(1)
                    if picks > 0 { Text("\(picks) Yes").foregroundStyle(Color.yes).lineLimit(1).contentTransition(.numericText()) }
                }
                .font(.footnote).monospacedDigit().moves(with: picks)
            }
        }
        .contentShape(.rect)
        .pointed(.rect(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(album.title), \(album.words)" + (picks > 0 ? ", \(picks) marked Yes" : ""))
        .accessibilityIdentifier("album")
        .task(id: Count(album: album, revision: model.revision, picks: model.decisions.order)) { await model.countPicks(in: album) }
    }
}
