import SwiftUI
import AppKit

/// SessionView's main content while a large folder opens: the Ready layout
/// (Browser, fitted photo or Grid) over the immutable opening inventory.
/// It holds no store reference; SessionView passes in the view preferences.
/// Ratings, file work and Ready-only media pipelines wait for publication.
struct OpeningSessionContent: View {
    @ObservedObject var state: OpeningSessionState
    /// Ready's leading pane: the Browser in Gallery, or Folders for a scope.
    let showsBrowser: Bool
    let gridThumbnailSize: CGFloat
    var foldersPaneWidth: CGFloat = ArchiveFolderPaneWidth.standard

    var body: some View {
        HStack(spacing: 0) {
            // Ready shows a remembered folder in the Folders pane, or in the
            // breadcrumb when the pane is hidden. Both keep Ready's geometry
            // here, disabled: choosing another folder waits for Ready.
            if let scope = state.scope, let path = state.scopePath {
                if showsBrowser {
                    OpeningFoldersPane(scope: scope, path: path, width: foldersPaneWidth)
                    Divider()
                }
            } else if state.viewMode.hasBrowser, showsBrowser {
                OpeningCollection(state: state, surface: .browser, thumbnailSize: gridThumbnailSize)
                    .frame(width: BrowserView.width)
                Divider()
            }
            VStack(spacing: 0) {
                if let scope = state.scope, !showsBrowser {
                    OpeningScopeBreadcrumb(scope: scope)
                    Divider()
                }
                Group {
                    if state.viewMode == .grid {
                        OpeningCollection(state: state, surface: .grid, thumbnailSize: gridThumbnailSize)
                    } else if state.viewMode == .map {
                        MapOpeningPlaceholder()
                    } else if let item = state.currentItem {
                        OpeningPhotoView(item: item, sourceAccess: state.sourceAccess, fitted: true)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(item.displayName)
                            .accessibilityAddTraits(.isImage)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            }
        }
        .background(Color.appBackground)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("openingSession")
    }
}

/// `ArchiveLeadingPaneView`'s Folders pane at Ready's width, disabled. Ready's
/// outline needs the full folder index, so until then the same outline shows
/// only the path to the opening's folder.
struct OpeningFoldersPane: View {
    let scope: OpeningArchiveScope
    let path: ArchiveFolderIndex
    let width: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            ArchiveNavigationHeader {
                HStack(spacing: 6) {
                    ArchivePaneSwitcher(selection: .constant(.folders))
                    Spacer(minLength: 0)
                    ArchiveExpandAllControl(collapses: false, isEnabled: false) {}
                }
            }
            .disabled(true)
            Divider()
            ArchiveFoldersView(index: path, selectedFolderID: scope.folderID,
                               expandedFolderIDs: [], includesDescendants: scope.includesDescendants,
                               onSelect: { _ in }, onExpansionChange: { _ in },
                               onIncludesDescendantsChange: { _ in }, showsPathOnly: true)
                .allowsHitTesting(false)
                .disabled(true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L10n.text("Folders"))
                .accessibilityValue(scope.helpText)
        }
        .frame(width: width)
        .background(Color.appBackground)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("openingFoldersPane")
    }
}

/// `ArchiveBreadcrumbView`'s layout over the opening scope, in the native
/// disabled style: All Media and the folder menu work from Ready on.
struct OpeningScopeBreadcrumb: View {
    let scope: OpeningArchiveScope

    var body: some View {
        ArchiveNavigationHeader {
            HStack(spacing: 6) {
                Button {} label: { Text(L10n.text("All Media")).font(.callout) }
                    .buttonStyle(.plain)
                Image(systemName: "chevron.forward")
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                Menu {} label: {
                    Text(verbatim: scope.folderName)
                        .font(.callout)
                        .lineLimit(1)
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .tint(Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
            }
            .font(.caption)
            .lineLimit(1)
            .padding(.horizontal, 4)
            .help(scope.helpText)
            .disabled(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("openingScopeBreadcrumb")
    }
}

/// Ready's centered toolbar status, showing opening progress and why marking
/// is off instead. The count covers the whole archive, never only the shown
/// folder or the cached files.
struct OpeningSessionStatus: View {
    let state: OpeningSessionState
    let progress: SessionOpeningProgress?
    var isNarrow = false
    /// With the spinner this leaves a 900-point window about 120 points for
    /// the folder's name (see `FolderToolbarItem`).
    static let narrowWidth: CGFloat = 156

    var body: some View {
        let title = L10n.text(state.isCached || state.scope != nil ? "Checking folder…" : "Loading photo details…")
        let count = progress?.archiveCount
        let detail = L10n.text("You can start marking when this finishes")
        SessionPrincipalStatus(
            title: Text(verbatim: [title, count].compactMap { $0 }.joined(separator: " ")).monospacedDigit(),
            // When both don't fit, the count gives way, never the words.
            shortTitle: Text(verbatim: title),
            detail: Text(verbatim: detail),
            shortDetail: Text(L10n.text("Marking starts after this")),
            maxTextWidth: isNarrow ? Self.narrowWidth : nil
        ) {
            SessionActivityIndicator(isActive: true, label: title)
        }
        .help(detail)
        // The count is the element's value, read when VoiceOver lands on it;
        // the label stays the same while it ticks.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(detail)")
        .accessibilityValue(count ?? "")
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// Shared layout for the toolbar's opening and Ready status.
struct SessionPrincipalStatus<Activity: View>: View {
    let title: Text
    var shortTitle: Text? = nil
    let detail: Text?
    var shortDetail: Text? = nil
    var maxTextWidth: CGFloat? = nil
    var showsDisclosure = false
    @ViewBuilder var activity: () -> Activity

    var body: some View {
        HStack(spacing: 8) {
            VStack(spacing: 2) {
                fitting(title, or: shortTitle)
                    .font(.subheadline)
                    .lineLimit(1)
                    // The longest translated first line needs 171 points.
                    .minimumScaleFactor(maxTextWidth == nil ? 1 : 0.9)
                if let detail {
                    fitting(detail, or: shortDetail)
                        .font(.caption)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: maxTextWidth)
            .foregroundStyle(.secondary)
            activity()
            if showsDisclosure {
                Image(systemName: "chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Ready's text has no shorter form; measuring it to choose costs a layout per step.
    @ViewBuilder
    private func fitting(_ text: Text, or short: Text?) -> some View {
        if let short {
            ViewThatFits(in: .horizontal) {
                text
                short
            }
        } else {
            text
        }
    }
}

/// The same fixed toolbar spinner used by photo loading and review work.
struct SessionActivityIndicator: View {
    let isActive: Bool
    let label: String

    var body: some View {
        ProgressView()
            .controlSize(.small)
            .opacity(isActive ? 1 : 0)
            .accessibilityLabel(label)
            .accessibilityHidden(!isActive)
    }
}

struct OpeningSessionInfo: View {
    @ObservedObject var state: OpeningSessionState

    var body: some View {
        if let item = state.currentItem {
            OpeningDetails(item: item, isReady: state.metadataIsReady(for: item.id))
        }
    }
}

/// MetadataPanel's layout over scan-time fields only. MetadataPanel itself
/// is not mounted: its tasks start detail, histogram and audio reads.
/// Contents stay greyed (secondary/tertiary text) until Ready.
private struct OpeningDetails: View {
    let item: PhotoItem
    let isReady: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if !isReady {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(L10n.text("Loading photo details…"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text(item.displayName)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Divider()
                    ForEach(MetadataExtractor.openingFields(for: item).filter { $0.label != "Filename" }) { field in
                        LabeledReadout(label: L10n.label(field.label), labelStyle: .tertiary) {
                            Text(verbatim: field.value)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                // Plain Text ignores `.disabled`; one step down the system
                // hierarchy (primary→secondary→tertiary) greys it until Ready.
                .disabled(true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.appBackground)
        .accessibilityIdentifier("openingDetails")
    }
}

private struct OpeningCollection: View {
    @ObservedObject var state: OpeningSessionState
    let surface: OpeningViewportSurface
    let thumbnailSize: CGFloat
    @State private var controller = ReviewCollectionController()

    var body: some View {
        GeometryReader { geometry in
            OpeningCollectionContent(state: state, surface: surface, thumbnailSize: thumbnailSize,
                                     controller: controller)
            .equatable()
            .onAppear {
                // Read before the callbacks: mounting records its own viewport.
                let start = state.startingViewport(for: surface)
                controller.onViewportChange = { receipt in
                    state.recordViewport(OpeningViewportReceipt(surface: surface,
                        physicalFileID: receipt.physicalFileID, topOffset: Double(receipt.topOffset)), userInitiated: false)
                }
                controller.onUserViewportChange = { receipt in
                    state.recordViewport(OpeningViewportReceipt(surface: surface,
                        physicalFileID: receipt.physicalFileID, topOffset: Double(receipt.topOffset)))
                }
                // As in Ready's Grid and Browser: restoring doesn't follow, but
                // the current tile still needs tracking for later resizes.
                controller.currentID = state.currentItem?.id
                if let start {
                    controller.restoreViewport(ReviewCollectionViewportReceipt(
                        physicalFileID: start.physicalFileID, topOffset: CGFloat(start.topOffset)))
                } else if let id = state.currentItem?.id {
                    controller.follow(id: id)
                }
                updateColumns(width: geometry.size.width)
            }
            .onChange(of: geometry.size.width) { _, width in updateColumns(width: width) }
            .onChange(of: thumbnailSize) { _, _ in updateColumns(width: geometry.size.width) }
            .onChange(of: state.currentItem?.id) { controller.currentID = state.currentItem?.id }
            .onChange(of: state.keyboardNavigationGeneration) {
                if let id = state.currentItem?.id { controller.follow(id: id) }
            }
        }
    }

    private func updateColumns(width: CGFloat) {
        guard surface == .grid else { return }
        state.setGridColumnCount(ReviewCollectionMetrics.gridColumnCount(
            paneWidth: width, thumbnailSize: thumbnailSize
        ))
    }
}

private struct OpeningCollectionContent: View, Equatable {
    let state: OpeningSessionState
    let surface: OpeningViewportSurface
    let thumbnailSize: CGFloat
    let controller: ReviewCollectionController

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.state === rhs.state && lhs.surface == rhs.surface && lhs.thumbnailSize == rhs.thumbnailSize
    }

    var body: some View {
        let entries = state.items.enumerated().map { index, item in
            ReviewCollectionEntry(id: item.id, index: index, physicalFileIDs: item.physicalFileIDs)
        }
        let projection = ReviewCollectionProjection(sections: [ReviewCollectionSection(id: "opening", title: nil, entries: entries)])
        ReviewCollection(projection: projection,
                         style: surface == .browser ? .browser : .grid(thumbnailSize: thumbnailSize),
                         controller: controller) { entry in
            if state.items.indices.contains(entry.index) {
                // Its photo view keeps one photo's pixels, so it starts anew for the next.
                AnyView(OpeningCell(state: state, item: state.items[entry.index], surface: surface).id(entry.id))
            } else {
                AnyView(EmptyView())
            }
        }
    }
}

private struct OpeningCell: View {
    @ObservedObject var state: OpeningSessionState
    let item: PhotoItem
    let surface: OpeningViewportSurface

    var body: some View {
        let isSelected = state.selectedIDs.contains(item.id)
        VStack(spacing: ReviewCollectionMetrics.captionSpacing) {
            OpeningPhotoView(item: item, sourceAccess: state.sourceAccess, fitted: false,
                             isCurrent: state.currentItem?.id == item.id, isSelected: isSelected,
                             mediaAlignment: surface == .grid ? .bottom : .center,
                             showsRatingBadge: state.showsSavedMarks)
                .openingTileFrame(surface)
            if surface == .grid { ReviewGridCaption(title: item.displayName) }
        }
        .overlay {
            GridImmediateClickSurface(
                onSingleClick: { modifiers in
                    state.select(item.id, extending: modifiers.contains(.shift), toggling: modifiers.contains(.command))
                },
                onDoubleClick: showInGallery
            )
            .accessibilityHidden(true)
        }
        .mediaTileAccessibility(
            item: item,
            areMarksKnown: state.showsSavedMarks,
            isCurrent: state.currentItem?.id == item.id,
            isSelected: isSelected,
            showActionTitle: surface == .grid ? L10n.text("Make Current") : L10n.text("Show in Gallery"),
            isStillListed: { true }, // Every action below goes by the item's ID.
            show: { state.select(item.id) },
            open: showInGallery,
            canRate: false,
            rate: { _ in },
            setStars: { _ in },
            setColor: { _ in },
            toggleSelection: { state.select(item.id, toggling: true) }
        )
    }

    private func showInGallery() {
        state.select(item.id)
        state.viewMode = .gallery
    }
}

private extension View {
    /// Ready's slot: Grid's square, Browser's shorter 102 × 80 frame, so
    /// previews keep their size when Ready takes over.
    @ViewBuilder
    func openingTileFrame(_ surface: OpeningViewportSurface) -> some View {
        if surface == .grid {
            frame(maxWidth: .infinity).aspectRatio(1, contentMode: .fit)
        } else {
            frame(width: ReviewCollectionMetrics.browserTileWidth, height: ReviewCollectionMetrics.browserTileHeight)
        }
    }
}

/// Independent thumbnail and Fit requests use bounded existing queues. No
/// dimensions, RAW recipe, 100% tiles, playback or text I/O starts here.
private struct OpeningPhotoView: View {
    let item: PhotoItem
    let sourceAccess: MediaReadAccess?
    let fitted: Bool
    var isCurrent = false
    var isSelected = false
    let mediaAlignment: TileMediaAlignment
    let showsRatingBadge: Bool
    @State private var thumbnail: ThumbnailImageState
    @State private var full: ThumbnailImageState
    /// The photo whose decode ended; Gallery reuses this view for the next one.
    @State private var finishedRevision: PhotoContentRevision?

    init(item: PhotoItem, sourceAccess: MediaReadAccess?, fitted: Bool,
         isCurrent: Bool = false, isSelected: Bool = false,
         mediaAlignment: TileMediaAlignment = .center, showsRatingBadge: Bool = false) {
        self.item = item
        self.sourceAccess = sourceAccess
        self.fitted = fitted
        self.isCurrent = isCurrent
        self.isSelected = isSelected
        self.mediaAlignment = mediaAlignment
        self.showsRatingBadge = showsRatingBadge
        _thumbnail = State(initialValue: .init(revision: item.contentRevision,
                                               image: ImagePipeline.shared.cachedThumbnail(for: item)))
        _full = State(initialValue: .init(revision: item.contentRevision,
                                          image: fitted ? ImagePipeline.shared.cachedFullImage(for: item) : nil))
    }

    private var canDecode: Bool { item.mediaKind == .photo && item.isSupported }
    private var image: NSImage? {
        if fitted, full.revision == item.contentRevision, let image = full.image { return image }
        return thumbnail.revision == item.contentRevision ? thumbnail.image : nil
    }

    private var media: some View {
        ZStack {
            if !fitted, image == nil {
                RoundedRectangle(cornerRadius: ReviewTileMetrics.mediaCornerRadius)
                    .fill(Color(nsColor: .quaternaryLabelColor))
            } else {
                Color.appBackground
            }
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                VStack(spacing: 7) {
                    Image(systemName: item.mediaKind == .photo ? "photo" : "doc")
                        .font(.title2).foregroundStyle(.secondary)
                    if fitted {
                        Text(L10n.text(canDecode && finishedRevision == item.contentRevision ? "Preview unavailable" : "Loading photo details…"))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: fitted ? 0 : ReviewTileMetrics.mediaCornerRadius))
    }

    var body: some View {
        Group {
            if fitted {
                media
            } else {
                // Ready's tile placement and outline: around the fitted media.
                TilePhotoLayout(imageSize: TileMediaGeometry.imageSize(for: item, loadedImage: image),
                                alignment: mediaAlignment) {
                    media
                        .reviewTileSelectionOutline(isCurrent: isCurrent, isSelected: isSelected)
                        .overlay(alignment: .topTrailing) {
                            if showsRatingBadge {
                                // Informational saved decision, never an interactive control.
                                RatingBadge(rating: item.rating, isMixed: item.hasMixedRatings,
                                            size: TileBadgeLayout.height)
                                    .padding(TileBadgeLayout.inset)
                            }
                        }
                }
            }
        }
        .background {
            #if LOUPPE_TEST_SEAMS
            let _ = TileEvidence.note(item.contentRevision, hasImage: image != nil)
            if TileEvidence.mountsMarkers {
                ThumbnailRenderMarker(ThumbnailRender(revision: item.contentRevision, hasImage: image != nil))
            }
            #endif
        }
        .task(id: item.contentRevision) {
            let revision = item.contentRevision
            guard canDecode else { return }
            let image = await ImagePipeline.shared.thumbnail(for: item, sourceAccess: sourceAccess)
            guard !Task.isCancelled else { return }
            _ = thumbnail.prepare(revision: revision, cached: nil, hasVisualPreview: true)
            thumbnail.accept(image, revision: revision)
            if !fitted { finishedRevision = revision }
        }
        .task(id: item.contentRevision) {
            let revision = item.contentRevision
            guard fitted, canDecode else { return }
            let image = await ImagePipeline.shared.fullImage(for: item, sourceAccess: sourceAccess)
            guard !Task.isCancelled else { return }
            _ = full.prepare(revision: revision, cached: nil, hasVisualPreview: true)
            full.accept(image, revision: revision)
            finishedRevision = revision
        }
    }
}
