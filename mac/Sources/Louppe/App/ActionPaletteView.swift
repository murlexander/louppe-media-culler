import SwiftUI

/// A searchable, keyboard-first route to Louppe's less-frequent actions.
/// Fast culling deliberately stays on its one-key shortcuts; this panel makes
/// newer metadata, folder, and presentation tools easy to discover without
/// crowding the review surface.
struct ActionPaletteView: View {
    @ObservedObject var store: SessionStore
    @AppStorage(ReviewShortcutPreferences.preferenceKey) private var shortcutSettings = ""
    @AppStorage(CommandShortcutPreferences.preferenceKey) private var commandShortcutSettings = ""

    private func shortcut(_ action: ReviewShortcutAction) -> String {
        let context = ReviewShortcutContext(viewMode: store.viewMode, mediaKind: store.currentItem?.mediaKind,
                                            isPlayable: store.currentItemPlaysInView)
        return ReviewShortcutPreferences.decode(shortcutSettings)
            .compactHints(for: action, context: context)
            .joined(separator: " / ")
    }

    private func commandShortcut(_ action: CommandShortcutAction) -> String {
        CommandShortcutPreferences.decode(commandShortcutSettings).hint(for: action)
    }

    private func shortcut(_ action: ReviewShortcutAction, command: CommandShortcutAction) -> String {
        [shortcut(action), commandShortcut(command)].filter { !$0.isEmpty }.joined(separator: " / ")
    }

    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var editorCatalog = PhotoEditorCatalog.shared
    @State private var query = ""
    @State private var selectedActionID: String?
    @State private var selectionRevealGeneration = 0
    @State private var isSearchFocusRequested = false

    var body: some View {
        VStack(spacing: 0) {
            searchField
            Divider()
            actionList
            Divider()
            footer
        }
        .frame(width: 560, height: 480)
        .background(Color.appBackground)
        .onAppear {
            editorCatalog.refreshIfStale()
            chooseFirstEnabledAction()
            isSearchFocusRequested = true
        }
        .onChange(of: query) {
            chooseFirstEnabledAction()
            revealKeyboardSelection()
        }
    }

    private var searchField: some View {
        NativeSearchField(
            text: $query,
            placeholder: L10n.text("Search actions"),
            accessibilityLabel: L10n.text("Search actions"),
            accessibilityIdentifier: "louppe.actionSearch",
            clearAccessibilityLabel: L10n.text("Clear action search"),
            focusRequested: $isSearchFocusRequested,
            onMove: { moveSelection(by: $0) },
            onSubmit: { runSelectedAction() },
            onCancel: { store.dismissActionPalette() }
        )
        .padding(.horizontal, 18)
        .frame(height: 56)
    }

    private var actionList: some View {
        let visibleActions = filteredActions
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(visibleActions.enumerated()), id: \.element.id) {
                        index, action in
                        if query.isEmpty && (index == 0
                            || visibleActions[index - 1].category != action.category) {
                            Text(action.category)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityAddTraits(.isHeader)
                                .padding(.top, index == 0 ? 10 : 16)
                                .padding(.horizontal, 18)
                        }
                        actionRow(action)
                            .id(action.id)
                    }
                    if visibleActions.isEmpty {
                        ContentUnavailableView(
                            L10n.text("No matching actions"),
                            systemImage: "magnifyingglass",
                            description: Text(L10n.text("Try a different search term."))
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 64)
                    }
                }
                .padding(.bottom, 10)
            }
            .accessibilityLabel(L10n.text("Command Palette actions"))
            .onChange(of: selectionRevealGeneration) {
                guard let selectedActionID else { return }
                proxy.scrollTo(selectedActionID, anchor: .center)
            }
        }
    }

    private func actionRow(_ action: ActionPaletteAction) -> some View {
        let isHighlighted = selectedActionID == action.id
        // Keyboard focus stays in the search field, so the highlighted row
        // looks focused, as in Spotlight: Louppe's filled purple with white
        // ink, whatever the system accent. An inactive window shows the
        // unemphasized selection like any native list.
        let emphasized = isHighlighted && appearsActive
        // Every line on the fill uses full white: translucent captions and
        // hints fall below 4.5:1 against it.
        let ink = Color(nsColor: .alternateSelectedControlTextColor)
        let primary = emphasized ? AnyShapeStyle(ink) : AnyShapeStyle(.primary)
        let secondary = emphasized ? AnyShapeStyle(ink) : AnyShapeStyle(.secondary)
        return Button {
            run(action)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: action.symbol)
                    .frame(width: 20)
                    .foregroundStyle(secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(action.title)
                        .foregroundStyle(primary)
                    Text(action.isEnabled ? action.detail : unavailableReason(for: action))
                        .font(.caption)
                        .foregroundStyle(secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if let shortcut = action.shortcut, !shortcut.isEmpty {
                    ShortcutHint(keys: shortcut, textStyle: .caption)
                        .foregroundStyle(secondary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .background {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(emphasized
                            ? Color.louppeFilledAccent : Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
                        .overlay {
                            // The filled purple sits near the dark palette's own
                            // tone; the lighter adaptive accent keeps the row's
                            // edge above 3:1 there.
                            if emphasized && colorScheme == .dark {
                                RoundedRectangle(cornerRadius: 7)
                                    .strokeBorder(Color.louppeAccent, lineWidth: 1)
                            }
                        }
                        .padding(.horizontal, 8)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(!action.isEnabled)
        .opacity(action.isEnabled ? 1 : 0.42)
        .onHover { isHovering in
            if isHovering, action.isEnabled {
                selectedActionID = action.id
            }
        }
        .accessibilityLabel(action.title)
        .accessibilityAddTraits(selectedActionID == action.id ? .isSelected : [])
        .accessibilityHint([
            action.isEnabled ? action.detail : unavailableReason(for: action),
            action.shortcut ?? "",
        ].filter { !$0.isEmpty }.joined(separator: "; "))
    }

    func unavailableReason(for action: ActionPaletteAction) -> String {
        if action.id == "toggle-raw-jpeg-pairing",
           store.isChangingRawJPEGPairingMode {
            return L10n.text("Updating RAW + JPEG review")
        }
        if store.isFileOperationRunning { return L10n.text("Wait for the current file operation to finish") }
        if store.camera != nil {
            switch action.id {
            case "share-originals", "share-raw-jpeg", "review-exact-duplicates", "open-with-default-app":
                return CameraSession.unavailable
            case "trash-selection", "trash-no", "keep-only-yes", "trash-paired-jpegs", "trash-paired-raws":
                if let reason = store.cameraCleanUpReason { return reason }
            case _ where action.id.hasPrefix("open-with-"): return CameraSession.unavailable
            default: break
            }
        }
        if store.reviewsApplePhotos {
            switch action.id {
            case "share-originals", "open-with-default-app", "analyze-duplicate-burst-groups", "review-exact-duplicates",
                 "review-likely-similar-photos":
                return PhotosReviewBatch.unavailable
            case _ where action.id.hasPrefix("open-with-"): return PhotosReviewBatch.unavailable
            default: break
            }
        }
        switch action.id {
        case "toggle-raw-jpeg-pairing":
            if store.isXMPPublicationRunning {
                return L10n.text("Wait for XMP sidecar work to finish")
            }
            return L10n.text("No matching RAW + JPEG pairs in this folder")
        case "gallery", "grid", "map": return L10n.text("This view is already selected")
        case "grid-zoom-in", "grid-zoom-out":
            return store.viewMode == .map ? L10n.text("No photos are on the map") : L10n.text("Switch to Grid or Map first")
        case "rename-files-from-metadata", "organize", "organize-date-taken-only":
            return store.wholeFolderToolsUnavailableReason
                ?? L10n.text("Not available for the current media or selection")
        case "actual-size", "phone-size": return L10n.text("Select a photo in Gallery first")
        case "seek-video-backward", "seek-video-forward",
             "seek-video-backward-large", "seek-video-forward-large":
            return L10n.text("Select a playable video in Gallery first")
        case "toggle-current-media", "decrease-playback-rate", "increase-playback-rate",
             "set-playback-rate-1x", "set-playback-rate-1-5x",
             "set-playback-rate-2x", "set-playback-rate-2-5x":
            return L10n.text("Select a playable video or audio recording first")
        case "reset-filter": return L10n.text("No filters are active")
        case "show-all-types": return L10n.text("All types are already shown")
        case "clear-selection": return L10n.text("No multi-selection is active")
        case "return-normal-review": return L10n.text("No review group is active")
        case "undo": return L10n.text("Nothing to undo")
        default: return L10n.text("Not available for the current media or selection")
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if !commandShortcut(.commandPalette).isEmpty {
                footerHint(commandShortcut(.commandPalette), L10n.text("to open"))
            }
            Spacer()
            footerHint("↑↓", L10n.text("choose"))
            footerHint("↵", L10n.text("run"))
            footerHint("Esc", L10n.text("close"))
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 18)
        .frame(height: 38)
    }

    private func footerHint(_ keys: String, _ title: String) -> some View {
        HStack(spacing: 5) {
            ShortcutHint(keys: keys, textStyle: .caption)
            Text(title)
        }
    }

    private var filteredActions: [ActionPaletteAction] {
        ActionPaletteSearch.results(for: query, in: actions)
    }

    var actions: [ActionPaletteAction] {
        [
            ActionPaletteAction(
                id: "export",
                category: L10n.text("Files & folders"),
                title: L10n.text("Export…"),
                detail: store.reviewsApplePhotos ? L10n.text("Copy photos and videos to a folder")
                    : L10n.text("Copy, move, or write Metadata (XMP)"),
                symbol: "square.and.arrow.up",
                shortcut: shortcut(.export, command: .export),
                keywords: ["copy", "move", "xmp", "metadata", "sidecar", L10n.text("export media")],
                isEnabled: store.canExport,
                perform: { store.presentExport() }
            ),
            ActionPaletteAction(
                id: "share-originals",
                category: L10n.text("Files & folders"),
                title: L10n.text("Share…"),
                detail: L10n.text("Send the selected originals with AirDrop, Messages or another app"),
                symbol: "square.and.arrow.up",
                keywords: ["airdrop", "send", "messages", "mail", "iphone", "ipad", L10n.text("Share")],
                isEnabled: store.canHandOffOriginals(.selection),
                perform: { OriginalFilesSharer.share(.selection, from: .window, store: store) }
            ),
        ] + (store.mayHandOffPairs(.selection) ? [
            ActionPaletteAction(
                id: "share-raw-jpeg",
                category: L10n.text("Files & folders"),
                title: L10n.text("Share RAW + JPEG…"),
                detail: L10n.text("Send both files of each pair. Share… sends only the JPEG."),
                symbol: "square.and.arrow.up",
                keywords: ["airdrop", "send", "messages", "mail", "iphone", "ipad", L10n.text("Share")],
                isEnabled: store.canHandOffOriginals(.selection),
                perform: { OriginalFilesSharer.share(.selection, includesPairedRAWs: true, from: .window, store: store) }
            ),
        ] : []) + openWithActions() + [
            ActionPaletteAction(
                id: "rename-files-from-metadata",
                category: L10n.text("Files & folders"),
                title: L10n.text("Rename Files…"),
                detail: L10n.text("Preview names built from date, time, camera, lens, and sequence"),
                symbol: "textformat",
                keywords: [
                    L10n.text("rename files"), "filename", L10n.text("batch rename"), L10n.text("bulk rename"),
                    L10n.text("metadata rename"), "date", "time", "camera", "lens", "sequence",
                ],
                isEnabled: store.canRenameSource,
                perform: { store.presentMetadataFileRenaming() }
            ),
            ActionPaletteAction(
                id: "organize",
                category: L10n.text("Files & folders"),
                title: L10n.text("Organize Source Folder…"),
                detail: L10n.text("Preview a metadata-based folder layout"),
                symbol: "folder.badge.gearshape",
                keywords: [L10n.text("organize folder"), L10n.text("move into folders"), L10n.text("source hierarchy"), L10n.text("date folder"), L10n.text("camera folder")],
                isEnabled: store.canOrganizeSource,
                perform: { store.presentSourceOrganization() }
            ),
            ActionPaletteAction(
                id: "organize-date-taken-only",
                category: L10n.text("Files & folders"),
                title: L10n.text("Organize by Date Taken Only…"),
                detail: L10n.text("Preview folders named by date taken"),
                symbol: "calendar.badge.clock",
                keywords: [
                    L10n.text("organize by date"), L10n.text("date taken"), L10n.text("capture date"),
                    L10n.text("chronological folders"),
                ],
                isEnabled: store.canOrganizeSource,
                perform: {
                    store.presentSourceOrganization(
                        configuration: .dateTakenOnly
                    )
                }
            ),
            ActionPaletteAction(
                id: "open-folder",
                category: L10n.text("Files & folders"),
                title: L10n.text("Open Folder…"),
                detail: L10n.text("Save, then choose another media folder"),
                symbol: "folder",
                shortcut: commandShortcut(.openFolder),
                keywords: [L10n.text("change folder"), L10n.text("open folder"), L10n.text("choose folder")],
                isEnabled: !store.isFileOperationRunning,
                perform: { store.promptForSourceFolder() }
            ),
        ] + (store.canOpenWholeFolder ? [
            ActionPaletteAction(
                id: "open-whole-folder",
                category: L10n.text("Files & folders"),
                title: L10n.text("Open Whole Folder"),
                detail: L10n.text("Review everything in the folder of the selected files"),
                symbol: "folder",
                keywords: [L10n.text("open folder")],
                isEnabled: true,
                perform: { store.openWholeFolder() }
            ),
        ] : []) + [
            ActionPaletteAction(
                id: "rescan",
                category: L10n.text("Files & folders"),
                title: L10n.text("Rescan Folder"),
                detail: L10n.text("Find new or changed media in this folder"),
                symbol: "arrow.triangle.2.circlepath",
                shortcut: commandShortcut(.rescan),
                keywords: [L10n.text("refresh folder"), L10n.text("scan folder"), L10n.text("find new media")],
                isEnabled: !store.isFileOperationRunning,
                perform: { store.rescan() }
            ),
            ActionPaletteAction(
                id: "close-session",
                category: L10n.text("Files & folders"),
                title: L10n.text("Close Folder"),
                detail: L10n.text("Save and return to the folder chooser"),
                symbol: "folder.badge.minus",
                keywords: [L10n.text("close folder"), L10n.text("leave folder"), L10n.text("save session")],
                isEnabled: !store.isFileOperationRunning,
                perform: { store.closeSession() }
            ),
        ]
        + recentFolderActions()
        + [
            ActionPaletteAction(
                id: "filter",
                category: L10n.text("Find & arrange"),
                title: L10n.text("Filter Media…"),
                detail: L10n.text("Filter by metadata, date, type, camera, lens, or video details"),
                symbol: ToolbarStateIcon.filterSymbol,
                keywords: [L10n.text("filter media"), L10n.text("find by date"), L10n.text("filter camera"), L10n.text("filter lens"), L10n.text("filter color"), L10n.text("filter stars"), L10n.text("filter video"), L10n.text("filter codec"), L10n.text("filter resolution"), L10n.text("filter frame rate")],
                isEnabled: !store.isFileOperationRunning,
                perform: { store.isFilterPresented = true }
            ),
            ActionPaletteAction(
                id: "filter-search",
                category: L10n.text("Find & arrange"),
                title: L10n.text("Search Media…"),
                detail: L10n.text("Open Filter and focus Search"),
                symbol: "magnifyingglass",
                shortcut: commandShortcut(.filterSearch),
                keywords: [L10n.text("find media"), L10n.text("filter search"), "filename", L10n.text("metadata search")],
                isEnabled: !store.isFileOperationRunning,
                perform: { store.presentFilterSearch() }
            ),
        ]
        + typeFilterActions()
        + [
            ActionPaletteAction(
                id: "reset-filter",
                category: L10n.text("Find & arrange"),
                title: L10n.text("Reset Filters"),
                detail: L10n.text("Show the full folder again"),
                symbol: "line.3.horizontal.decrease.circle.fill",
                keywords: [L10n.text("clear filters"), L10n.text("show all media"), L10n.text("remove filters")],
                isEnabled: store.filterCanReset && !store.isFileOperationRunning,
                perform: { store.resetFilter() }
            ),
            ActionPaletteAction(
                id: "sort",
                category: L10n.text("Find & arrange"),
                title: L10n.text("Sort Media…"),
                detail: L10n.text("Choose date, stars, color, camera, video details, and more"),
                symbol: ToolbarStateIcon.sortSymbol,
                keywords: [
                    L10n.text("order media"), L10n.text("sort by date"), L10n.text("sort by name"), L10n.text("sort by decision"),
                    L10n.text("sort by stars"), L10n.text("sort by color"), L10n.text("sort by subfolder"),
                    L10n.text("sort by file type"), L10n.text("sort by media type"), L10n.text("sort by camera"),
                    L10n.text("sort by lens"), L10n.text("sort by aperture"), L10n.text("sort by shutter speed"),
                    L10n.text("sort by ISO"), L10n.text("sort by duration"), L10n.text("sort by video"),
                    "ascending", "descending", L10n.text("group media"), L10n.text("review group settings"),
                ],
                isEnabled: !store.isFileOperationRunning,
                perform: { store.isSortPresented = true }
            ),
            ActionPaletteAction(
                id: "sort-by-video-resolution",
                category: L10n.text("Find & arrange"),
                title: L10n.text("Sort by Video Resolution"),
                detail: L10n.text("Order videos by pixel dimensions"),
                symbol: "rectangle.on.rectangle",
                keywords: [L10n.text("sort video resolution"), L10n.text("video dimensions"), "4k", "hd"],
                isEnabled: store.facets.availableVideoResolutions.count > 1
                    && !store.isFileOperationRunning,
                perform: { store.sort.key = .videoResolution }
            ),
            ActionPaletteAction(
                id: "sort-by-video-frame-rate",
                category: L10n.text("Find & arrange"),
                title: L10n.text("Sort by Video Frame Rate"),
                detail: L10n.text("Order videos by frame rate"),
                symbol: "speedometer",
                keywords: [L10n.text("sort video frame rate"), L10n.text("video fps"), L10n.text("slow motion")],
                isEnabled: store.facets.videoFrameRateRange != nil
                    && !store.isFileOperationRunning,
                perform: { store.sort.key = .videoFrameRate }
            ),
            ActionPaletteAction(
                id: "sort-by-video-codec",
                category: L10n.text("Find & arrange"),
                title: L10n.text("Sort by Video Codec"),
                detail: L10n.text("Order videos by codec"),
                symbol: "film.stack",
                keywords: [L10n.text("sort video codec"), "h.264", "hevc", "prores"],
                isEnabled: store.facets.availableVideoCodecs.count > 1
                    && !store.isFileOperationRunning,
                perform: { store.sort.key = .videoCodec }
            ),
            ActionPaletteAction(
                id: "analyze-duplicate-burst-groups",
                category: L10n.text("Find & arrange"),
                title: L10n.text("Analyze Duplicate + Burst Groups"),
                detail: L10n.text("Analyze locally; files and ratings stay unchanged"),
                symbol: "rectangle.3.group",
                keywords: [L10n.text("analyze groups"), L10n.text("find duplicates"), L10n.text("find similar photos"), L10n.text("find bursts"), L10n.text("local analysis")],
                isEnabled: !store.items.isEmpty
                    && store.canCompareFiles
                    && !store.isFileOperationRunning
                    && !store.isXMPPublicationRunning,
                perform: { store.analyzeDuplicateAndBurstGroups() }
            ),
            ActionPaletteAction(
                id: "review-exact-duplicates",
                category: L10n.text("Find & arrange"),
                title: L10n.text("Review Exact Duplicates"),
                detail: L10n.text("Show verified byte-identical files as groups"),
                symbol: "doc.on.doc",
                keywords: [L10n.text("review duplicates"), L10n.text("identical files"), L10n.text("same bytes")],
                isEnabled: !store.items.isEmpty
                    && store.canFindExactDuplicates
                    && !store.isFileOperationRunning
                    && !store.isXMPPublicationRunning,
                perform: { store.enterGroupedReview(.exactDuplicates) }
            ),
            ActionPaletteAction(
                id: "review-likely-similar-photos",
                category: L10n.text("Find & arrange"),
                title: L10n.text("Review Likely Similar Photos"),
                detail: L10n.text("Group local preview matches; inspect before deciding"),
                symbol: "photo.on.rectangle.angled",
                keywords: [L10n.text("review similar"), L10n.text("near duplicates"), L10n.text("similarity groups")],
                isEnabled: !store.items.isEmpty
                    && store.canCompareFiles
                    && !store.isFileOperationRunning
                    && !store.isXMPPublicationRunning,
                perform: { store.enterGroupedReview(.likelySimilarPhotos) }
            ),
            ActionPaletteAction(
                id: "review-capture-bursts",
                category: L10n.text("Find & arrange"),
                title: L10n.text("Review Capture Bursts"),
                detail: L10n.text("Group photos taken close together in time"),
                symbol: "rectangle.stack",
                keywords: [L10n.text("review bursts"), L10n.text("capture sequence"), L10n.text("time groups")],
                isEnabled: !store.items.isEmpty
                    && !store.isFileOperationRunning
                    && !store.isXMPPublicationRunning,
                perform: { store.enterGroupedReview(.captureBursts) }
            ),
            ActionPaletteAction(
                id: "return-normal-review",
                category: L10n.text("Find & arrange"),
                title: L10n.text("Return to Normal Review"),
                detail: L10n.text("Restore normal filtered order"),
                symbol: "arrow.uturn.backward.circle",
                keywords: [L10n.text("normal review"), L10n.text("leave groups"), L10n.text("exit grouped review")],
                isEnabled: store.isGroupedReviewActive && !store.isFileOperationRunning,
                perform: { store.exitGroupedReview() }
            ),
            ActionPaletteAction(
                id: "toggle-raw-jpeg-pairing",
                category: L10n.text("Find & arrange"),
                title: store.rawJPEGPairingMode == .together
                    ? L10n.text("Review RAW + JPEG Separately")
                    : RawJPEGPairingMode.togetherControlTitle,
                detail: store.rawJPEGPairingMode == .together
                    ? L10n.text("Currently together. Show each file separately.")
                    : L10n.text("Currently separate. Review matching files as one photo."),
                symbol: store.rawJPEGPairingMode == .together ? "link.badge.plus" : "link",
                keywords: [
                    L10n.text("treat raw jpeg as one"), L10n.text("pair raw jpeg"), L10n.text("raw jpeg together"),
                    L10n.text("separate raw jpeg"), L10n.text("raw jpeg separately"), L10n.text("split raw jpeg"),
                    L10n.text("independent files"), "pairing", L10n.text("review together"), L10n.text("review separately"),
                ],
                isEnabled: store.rawJPEGPairCount > 0
                    && !store.isFileOperationRunning
                    && !store.isXMPPublicationRunning
                    && !store.isChangingRawJPEGPairingMode,
                perform: {
                    store.setRawJPEGPairingMode(
                        store.rawJPEGPairingMode == .together ? .separate : .together
                    )
                }
            ),
            ActionPaletteAction(
                id: "mark-yes",
                category: L10n.text("Rate & label"),
                title: L10n.text("Mark Yes"),
                detail: L10n.text("Mark Yes; advance if enabled in Review settings. Press again to make it Unmarked."),
                symbol: "checkmark.circle",
                shortcut: shortcut(.yes),
                keywords: [L10n.text("keep photo"), L10n.text("accept photo"), L10n.text("yes decision")],
                isEnabled: store.canRateSelection,
                perform: { store.rate(.yes) }
            ),
            ActionPaletteAction(
                id: "mark-no",
                category: L10n.text("Rate & label"),
                title: L10n.text("Mark No"),
                detail: L10n.text("Mark No; advance if enabled in Review settings. Press again to make it Unmarked."),
                symbol: "xmark.circle",
                shortcut: shortcut(.no),
                keywords: [L10n.text("reject photo")],
                isEnabled: store.canRateSelection,
                perform: { store.rate(.no) }
            ),
            ActionPaletteAction(
                id: "clear-stars",
                category: L10n.text("Rate & label"),
                title: L10n.text("Clear Stars"),
                detail: L10n.text("Remove the star rating from the current photo or selection"),
                symbol: "star.slash",
                shortcut: shortcut(.clearStars),
                keywords: [L10n.text("zero stars"), "unrated", L10n.text("remove star rating")],
                isEnabled: store.canRateSelection,
                perform: { store.setStarRating(nil) }
            ),
        ]
        + starActions()
        + [
            ActionPaletteAction(
                id: "clear-color-label",
                category: L10n.text("Rate & label"),
                title: L10n.text("Clear Color Label"),
                detail: L10n.text("Remove the color label from the current photo or selection"),
                symbol: "tag.slash",
                keywords: [L10n.text("remove color label"), L10n.text("no color"), "unlabel"],
                isEnabled: store.canRateSelection,
                perform: { store.setColorLabel(nil) }
            ),
        ]
        + colorLabelActions()
        + [
            ActionPaletteAction(
                id: "select-previous-item",
                category: L10n.text("Navigate & play"),
                title: L10n.text("Select Previous Item"),
                detail: L10n.text("Choose the previous visible item, including when reviewing a video"),
                symbol: "chevron.left",
                shortcut: [shortcut(.previous), store.currentItem?.isPlayableMedia == true ? "" : commandShortcut(.slower)]
                    .filter { !$0.isEmpty }.joined(separator: " / "),
                keywords: ["previous", "back", "left", "navigate", L10n.text("video"), "clip"],
                isEnabled: !store.visibleIndices.isEmpty && !store.isFileOperationRunning,
                perform: { store.goPrevious() }
            ),
            ActionPaletteAction(
                id: "select-next-item",
                category: L10n.text("Navigate & play"),
                title: L10n.text("Select Next Item"),
                detail: L10n.text("Choose the next visible item, including when reviewing a video"),
                symbol: "chevron.right",
                shortcut: [shortcut(.next), store.currentItem?.isPlayableMedia == true ? "" : commandShortcut(.faster)]
                    .filter { !$0.isEmpty }.joined(separator: " / "),
                keywords: ["next", "forward", "right", "navigate", L10n.text("video"), "clip"],
                isEnabled: !store.visibleIndices.isEmpty && !store.isFileOperationRunning,
                perform: { store.goNext() }
            ),
            ActionPaletteAction(
                id: "grid-item-above",
                category: L10n.text("Navigate & play"),
                title: L10n.text("Select Grid Item Above"),
                detail: L10n.text("Move to the item in the row above"),
                symbol: "chevron.up",
                shortcut: shortcut(.previousRow),
                keywords: [L10n.text("grid up"), L10n.text("previous row"), L10n.text("navigate grid")],
                isEnabled: store.viewMode == .grid
                    && !store.visibleIndices.isEmpty && !store.isFileOperationRunning,
                perform: { store.goVertical(-1) }
            ),
            ActionPaletteAction(
                id: "grid-item-below",
                category: L10n.text("Navigate & play"),
                title: L10n.text("Select Grid Item Below"),
                detail: L10n.text("Move to the item in the row below"),
                symbol: "chevron.down",
                shortcut: shortcut(.nextRow),
                keywords: [L10n.text("grid down"), L10n.text("next row"), L10n.text("navigate grid")],
                isEnabled: store.viewMode == .grid
                    && !store.visibleIndices.isEmpty && !store.isFileOperationRunning,
                perform: { store.goVertical(1) }
            ),
            ActionPaletteAction(
                id: "decrease-playback-rate",
                category: L10n.text("Navigate & play"),
                title: L10n.text("Slower Playback"),
                detail: L10n.text("Step down through the available video or audio playback speeds"),
                symbol: "backward.end",
                shortcut: commandShortcut(.slower),
                keywords: [L10n.text("video"), L10n.text("audio"), "playback", "speed", "slower"],
                isEnabled: store.canSetCurrentPlayableMediaPlaybackRate,
                perform: {
                    _ = store.adjustCurrentPlayableMediaPlaybackRate(
                        forward: false
                    )
                }
            ),
            ActionPaletteAction(
                id: "increase-playback-rate",
                category: L10n.text("Navigate & play"),
                title: L10n.text("Faster Playback"),
                detail: L10n.text("Step up through the available video or audio playback speeds"),
                symbol: "forward.end",
                shortcut: commandShortcut(.faster),
                keywords: [L10n.text("video"), L10n.text("audio"), "playback", "speed", "faster"],
                isEnabled: store.canSetCurrentPlayableMediaPlaybackRate,
                perform: {
                    _ = store.adjustCurrentPlayableMediaPlaybackRate(
                        forward: true
                    )
                }
            ),
            ActionPaletteAction(
                id: "seek-video-backward",
                category: L10n.text("Navigate & play"),
                title: L10n.text("Seek Video Backward 0.5 Seconds"),
                detail: L10n.text("Inspect the current Gallery video half a second earlier"),
                symbol: "gobackward",
                shortcut: shortcut(.seekBackward),
                keywords: [L10n.text("video"), "clip", "scrub", "rewind", "back", "left"],
                isEnabled: store.canSeekCurrentVideo,
                perform: { store.seekCurrentVideo(by: -0.5) }
            ),
            ActionPaletteAction(
                id: "seek-video-forward",
                category: L10n.text("Navigate & play"),
                title: L10n.text("Seek Video Forward 0.5 Seconds"),
                detail: L10n.text("Inspect the current Gallery video half a second later"),
                symbol: "goforward",
                shortcut: shortcut(.seekForward),
                keywords: [L10n.text("video"), "clip", "scrub", "forward", "right"],
                isEnabled: store.canSeekCurrentVideo,
                perform: { store.seekCurrentVideo(by: 0.5) }
            ),
            ActionPaletteAction(
                id: "seek-video-backward-large",
                category: L10n.text("Navigate & play"),
                title: L10n.text("Seek Video Backward 5 Seconds"),
                detail: L10n.text("Jump five seconds earlier in the current Gallery video"),
                symbol: "gobackward.5",
                shortcut: commandShortcut(.seekBackward),
                keywords: [L10n.text("video"), "clip", "scrub", "rewind", "back", "left", "jump"],
                isEnabled: store.canSeekCurrentVideo,
                perform: { store.seekCurrentVideo(by: -5) }
            ),
            ActionPaletteAction(
                id: "seek-video-forward-large",
                category: L10n.text("Navigate & play"),
                title: L10n.text("Seek Video Forward 5 Seconds"),
                detail: L10n.text("Jump five seconds later in the current Gallery video"),
                symbol: "goforward.5",
                shortcut: commandShortcut(.seekForward),
                keywords: [L10n.text("video"), "clip", "scrub", "forward", "right", "jump"],
                isEnabled: store.canSeekCurrentVideo,
                perform: { store.seekCurrentVideo(by: 5) }
            ),
            ActionPaletteAction(
                id: "toggle-current-media",
                category: L10n.text("Navigate & play"),
                title: L10n.text("Play or Pause Current Media"),
                detail: L10n.text("Play or pause the current video or audio recording"),
                symbol: "playpause",
                shortcut: shortcut(.playPause),
                keywords: [L10n.text("video"), L10n.text("audio"), "clip", "recording", "play", "pause", "transport", "k"],
                isEnabled: store.canToggleCurrentPlayableMedia,
                perform: { _ = store.toggleCurrentPlayableMedia() }
            ),
            ActionPaletteAction(
                id: "set-playback-rate-1x",
                category: L10n.text("Navigate & play"),
                title: L10n.text("Set Playback Speed to 1×"),
                detail: L10n.text("Review the current video or audio recording at normal speed"),
                symbol: "1.circle",
                keywords: [L10n.text("video"), L10n.text("audio"), "clip", "recording", "playback", "speed", "normal", "1x"],
                isEnabled: store.canSetCurrentPlayableMediaPlaybackRate,
                perform: { store.setCurrentPlayableMediaPlaybackRate(1) }
            ),
            ActionPaletteAction(
                id: "set-playback-rate-1-5x",
                category: L10n.text("Navigate & play"),
                title: L10n.text("Set Playback Speed to 1.5×"),
                detail: L10n.text("Play the current video or audio recording at 1.5× speed"),
                symbol: "1.circle",
                keywords: [L10n.text("video"), L10n.text("audio"), "clip", "recording", "playback", "speed", "1.5x"],
                isEnabled: store.canSetCurrentPlayableMediaPlaybackRate,
                perform: { store.setCurrentPlayableMediaPlaybackRate(1.5) }
            ),
            ActionPaletteAction(
                id: "set-playback-rate-2x",
                category: L10n.text("Navigate & play"),
                title: L10n.text("Set Playback Speed to 2×"),
                detail: L10n.text("Review the current video or audio recording at double speed"),
                symbol: "2.circle",
                keywords: [L10n.text("video"), L10n.text("audio"), "clip", "recording", "playback", "speed", "double", "2x"],
                isEnabled: store.canSetCurrentPlayableMediaPlaybackRate,
                perform: { store.setCurrentPlayableMediaPlaybackRate(2) }
            ),
            ActionPaletteAction(
                id: "set-playback-rate-2-5x",
                category: L10n.text("Navigate & play"),
                title: L10n.text("Set Playback Speed to 2.5×"),
                detail: L10n.text("Play the current video or audio recording at 2.5× speed"),
                symbol: "2.circle",
                keywords: [L10n.text("video"), L10n.text("audio"), "clip", "recording", "playback", "speed", "2.5x"],
                isEnabled: store.canSetCurrentPlayableMediaPlaybackRate,
                perform: { store.setCurrentPlayableMediaPlaybackRate(2.5) }
            ),
            ActionPaletteAction(
                id: "select-all",
                category: L10n.text("Select & clean up"),
                title: L10n.text("Select All Visible Media"),
                detail: L10n.text("Select every item that passes the current filter"),
                symbol: "checklist",
                shortcut: commandShortcut(.selectAll),
                keywords: ["selection", "filter"],
                isEnabled: !store.visibleIndices.isEmpty && !store.isFileOperationRunning,
                perform: { store.selectAllVisible() }
            ),
            ActionPaletteAction(
                id: "select-to-first",
                category: L10n.text("Select & clean up"),
                title: L10n.text("Select to First Item"),
                detail: L10n.text("Extend the selection from the current item to the first visible item"),
                symbol: "arrow.up.to.line",
                shortcut: commandShortcut(.selectFirst),
                keywords: [L10n.text("extend selection"), L10n.text("selection edge"), L10n.text("select previous")],
                isEnabled: !store.visibleIndices.isEmpty && !store.isFileOperationRunning,
                perform: { store.selectToEdge(forward: false) }
            ),
            ActionPaletteAction(
                id: "select-to-last",
                category: L10n.text("Select & clean up"),
                title: L10n.text("Select to Last Item"),
                detail: L10n.text("Extend the selection from the current item to the last visible item"),
                symbol: "arrow.down.to.line",
                shortcut: commandShortcut(.selectLast),
                keywords: [L10n.text("extend selection"), L10n.text("selection edge"), L10n.text("select next")],
                isEnabled: !store.visibleIndices.isEmpty && !store.isFileOperationRunning,
                perform: { store.selectToEdge(forward: true) }
            ),
            ActionPaletteAction(
                id: "clear-selection",
                category: L10n.text("Select & clean up"),
                title: L10n.text("Clear Selection"),
                detail: L10n.text("Return to reviewing the current photo"),
                symbol: "xmark.rectangle",
                shortcut: "Esc",
                keywords: ["deselect", "selection"],
                isEnabled: !store.selectedIndices.isEmpty && !store.isFileOperationRunning,
                perform: { store.clearSelection() }
            ),
            ActionPaletteAction(
                id: "trash-selection",
                category: L10n.text("Select & clean up"),
                title: store.selectionCleanUpTitle,
                detail: store.photosBatch != nil ? L10n.text("Asks first. Items go to Recently Deleted in Photos.")
                    : store.camera == nil ? L10n.text("Palette confirms; ⌘⌫ skips confirmation")
                    : L10n.text("Each photo is copied to this Mac’s Trash before it is deleted from the camera."),
                symbol: "trash",
                shortcut: commandShortcut(.trash),
                keywords: [L10n.text("trash selection"), L10n.text("delete selected"), L10n.text("remove selected"), L10n.text("clean up selection")],
                isEnabled: store.canCleanUp && store.hasCleanUpTargets(for: .selection),
                perform: { store.requestCleanUp(.selection) }
            ),
            ActionPaletteAction(
                id: "trash-no",
                category: L10n.text("Select & clean up"),
                title: L10n.text("Trash No…"),
                detail: L10n.text("Confirm which items to trash in the current Clean Up scope"),
                symbol: "trash",
                keywords: [L10n.text("clean up"), "reject", "delete"],
                isEnabled: store.canCleanUp && store.hasCleanUpTargets(for: .trashNo),
                perform: { store.requestCleanUp(.trashNo) }
            ),
            ActionPaletteAction(
                id: "keep-only-yes",
                category: L10n.text("Select & clean up"),
                title: L10n.text("Trash No + Unmarked…"),
                detail: L10n.text("Confirm which items to trash in the current Clean Up scope"),
                symbol: "trash",
                keywords: [L10n.text("clean up"), "delete", "reject", L10n.text("keep only yes")],
                isEnabled: store.canCleanUp && store.hasCleanUpTargets(for: .keepOnlyYes),
                perform: { store.requestCleanUp(.keepOnlyYes) }
            ),
            ActionPaletteAction(
                id: "trash-paired-jpegs",
                category: L10n.text("Select & clean up"),
                title: L10n.text("Trash Paired JPEGs…"),
                detail: L10n.text("Keep the RAW file from each matching RAW + JPEG pair"),
                symbol: "photo.badge.minus",
                keywords: [L10n.text("clean up"), "archive", "pair", "raw", "jpeg", "jpg", L10n.text("keep raw"), "delete", "remove"],
                isEnabled: store.canCleanUp && store.hasCleanUpTargets(for: .pairedJPEGs),
                perform: { store.requestCleanUp(.pairedJPEGs) }
            ),
            ActionPaletteAction(
                id: "trash-paired-raws",
                category: L10n.text("Select & clean up"),
                title: L10n.text("Trash Paired RAWs…"),
                detail: L10n.text("Keep the JPEG file from each matching RAW + JPEG pair"),
                symbol: "photo.badge.minus",
                keywords: [L10n.text("clean up"), "archive", "pair", "raw", "jpeg", "jpg", L10n.text("keep jpeg"), "delete", "remove"],
                isEnabled: store.canCleanUp && store.hasCleanUpTargets(for: .pairedRAWs),
                perform: { store.requestCleanUp(.pairedRAWs) }
            ),
            ActionPaletteAction(
                id: "undo",
                category: L10n.text("Select & clean up"),
                title: L10n.text("Undo Louppe Action"),
                detail: L10n.text("Restore the latest review, metadata, Trash, or organization action"),
                symbol: "arrow.uturn.backward",
                shortcut: shortcut(.undo, command: .undo),
                keywords: ["restore", "revert", L10n.text("undo action")],
                isEnabled: store.canUndo,
                perform: { store.undo() }
            ),
            ActionPaletteAction(
                id: "clear-decisions",
                category: L10n.text("Select & clean up"),
                title: L10n.text("Clear All Decisions…"),
                detail: L10n.text("Remove Yes and No decisions while keeping stars and color labels"),
                symbol: "eraser",
                shortcut: shortcut(.clear),
                keywords: [L10n.text("reset yes no"), L10n.text("clear yes no"), L10n.text("remove decisions")],
                isEnabled: store.archiveRatedCount > 0 && !store.isFileOperationRunning,
                perform: { store.requestClearAllRatings() }
            ),
            ActionPaletteAction(
                id: "clear-stars-labels",
                category: L10n.text("Select & clean up"),
                title: L10n.text("Clear Stars and Labels…"),
                detail: L10n.text("Remove stars and color labels while keeping Yes and No decisions"),
                symbol: "star.slash",
                keywords: [L10n.text("reset stars"), L10n.text("remove color labels")],
                isEnabled: store.canClearArchiveStarsAndLabels,
                perform: { store.requestClearStarsAndLabels() }
            ),
            ActionPaletteAction(
                id: "gallery",
                category: L10n.text("View & inspect"),
                title: L10n.text("Switch to Gallery"),
                detail: L10n.text("Review one photo, video, or audio file at a time"),
                symbol: "photo",
                shortcut: shortcut(.grid),
                keywords: ["view", "single"],
                isEnabled: store.viewMode != .gallery,
                perform: { store.viewMode = .gallery }
            ),
            ActionPaletteAction(
                id: "grid",
                category: L10n.text("View & inspect"),
                title: L10n.text("Switch to Grid"),
                detail: L10n.text("Review a visual overview of the folder"),
                symbol: "square.grid.3x3",
                shortcut: shortcut(.grid),
                keywords: ["view", "thumbnails"],
                isEnabled: store.viewMode != .grid,
                perform: { store.viewMode = .grid }
            ),
            ActionPaletteAction(
                id: "map",
                category: L10n.text("View & inspect"),
                title: L10n.text("Switch to Map"),
                detail: L10n.text("Review photos and videos where they were taken"),
                symbol: "map",
                shortcut: shortcut(.map),
                keywords: ["view", L10n.text("location"), L10n.text("place"), "gps"],
                isEnabled: store.viewMode != .map,
                perform: { store.viewMode = .map }
            ),
            ActionPaletteAction(
                id: "grid-zoom-in",
                category: L10n.text("View & inspect"),
                title: L10n.text("Zoom In"),
                detail: L10n.text("Show larger thumbnails in Grid or a closer map"),
                symbol: "plus.magnifyingglass",
                shortcut: commandShortcut(.zoomIn),
                keywords: [L10n.text("Larger Grid Thumbnails"), L10n.text("zoom grid in"), L10n.text("bigger thumbnails"), L10n.text("increase grid size")],
                isEnabled: store.canZoomView,
                perform: { store.zoomView(larger: true) }
            ),
            ActionPaletteAction(
                id: "grid-zoom-out",
                category: L10n.text("View & inspect"),
                title: L10n.text("Zoom Out"),
                detail: L10n.text("Show smaller thumbnails in Grid or more of the map"),
                symbol: "minus.magnifyingglass",
                shortcut: commandShortcut(.zoomOut),
                keywords: [L10n.text("Smaller Grid Thumbnails"), L10n.text("zoom grid out"), L10n.text("smaller thumbnails"), L10n.text("decrease grid size")],
                isEnabled: store.canZoomView,
                perform: { store.zoomView(larger: false) }
            ),
            ActionPaletteAction(
                id: "actual-size",
                category: L10n.text("View & inspect"),
                title: store.isAtActualSize ? L10n.text("Return to Fit from 100%") : L10n.text("View at 100%"),
                detail: L10n.text("Toggle source-pixel inspection in Gallery"),
                symbol: "1.magnifyingglass",
                shortcut: shortcut(.actualSize),
                keywords: [L10n.text("actual size"), "100 percent", L10n.text("zoom photo"), L10n.text("source pixels")],
                isEnabled: store.viewMode == .gallery
                    && store.currentItem?.mediaKind == .photo,
                perform: { store.toggleZoom(.actual) }
            ),
            ActionPaletteAction(
                id: "phone-size",
                category: L10n.text("View & inspect"),
                title: store.zoomMode == .small ? L10n.text("Return to Fit from Phone Size") : L10n.text("View Phone-Sized Preview"),
                detail: L10n.text("Toggle a smaller preview in Gallery"),
                symbol: "iphone",
                shortcut: shortcut(.phoneSize),
                keywords: [L10n.text("phone size"), L10n.text("small preview"), L10n.text("zoom photo"), "fit"],
                isEnabled: store.viewMode == .gallery
                    && store.currentItem?.mediaKind == .photo,
                perform: { store.toggleZoom(.small) }
            ),
            ActionPaletteAction(
                id: "browser",
                category: L10n.text("View & inspect"),
                title: store.isArchiveBrowserVisible ? L10n.text("Hide Browser") : L10n.text("Show Browser"),
                detail: L10n.text("Toggle the thumbnail browser in Gallery"),
                symbol: "sidebar.left",
                shortcut: shortcut(.browser),
                keywords: ["thumbnails", "sidebar"],
                isEnabled: true,
                perform: { store.toggleArchiveBrowser() }
            ),
            ActionPaletteAction(
                id: "info",
                category: L10n.text("View & inspect"),
                title: store.showMetadataPanel ? L10n.text("Hide Info") : L10n.text("Show Info"),
                detail: L10n.text("Toggle the camera, histogram, and metadata panel"),
                symbol: "info.circle",
                shortcut: shortcut(.info),
                keywords: ["metadata", "histogram", "camera"],
                isEnabled: true,
                perform: { store.showMetadataPanel.toggle() }
            ),
            ActionPaletteAction(
                id: "clipping",
                category: L10n.text("View & inspect"),
                title: store.showClippingWarnings ? L10n.text("Hide Preview Clipping Overlay") : L10n.text("Show Preview Clipping Overlay"),
                detail: L10n.text("Mark clipping estimated from the displayed preview"),
                symbol: "exclamationmark.triangle",
                shortcut: shortcut(.clipping),
                keywords: ["preview", "histogram", "exposure", "highlights", "shadows"],
                isEnabled: store.canToggleClippingWarnings,
                perform: { _ = store.toggleClippingWarnings() }
            ),
            ActionPaletteAction(
                id: "focus-peaking",
                category: L10n.text("View & inspect"),
                title: store.showFocusPeaking ? L10n.text("Hide Focus Peaking") : L10n.text("Show Focus Peaking"),
                detail: L10n.text("Mark sharp, in-focus edges on the photo"),
                symbol: "scope",
                shortcut: shortcut(.focusPeaking),
                keywords: ["focus", "sharpness", "edges", "peaking"],
                isEnabled: store.canToggleFocusPeaking,
                perform: { _ = store.toggleFocusPeaking() }
            ),
        ].filter { store.photosBatch == nil || !["trash-paired-jpegs", "trash-paired-raws"].contains($0.id) } + archiveFolderActions()
    }

    private func archiveFolderActions() -> [ActionPaletteAction] {
        let available = store.canUseArchiveFolderCommands(allowingActionPalette: true)
        let index = store.archiveFolderIndex
        let selected = store.archiveSelectedFolderID
        let detail = store.archiveScopeDescription ?? L10n.text("All Media")
        func action(_ id: String, _ title: String, shortcut: String? = nil, keywords: [String] = [],
                    enabled: Bool = true, perform: @escaping @MainActor () -> Void) -> ActionPaletteAction {
            .init(id: id, category: L10n.text("Folders"), title: title,
                  detail: detail, symbol: "folder", shortcut: shortcut,
                  keywords: ["tree", "sidebar", "directory", "parent", "folder"] + keywords,
                  isEnabled: available && enabled, perform: perform)
        }
        var result = [
            action("folders", store.isArchiveFoldersVisible
                ? L10n.text("Hide Folders") : L10n.text("Show Folders"), shortcut: shortcut(.folders),
                perform: { store.toggleArchiveFolders() }),
            action("expand-all-folders", L10n.text("Expand All Folders"),
                enabled: store.canExpandAllArchiveFolders,
                perform: { store.expandAllArchiveFolders() }),
            action("collapse-all-folders", L10n.text("Collapse All Folders"),
                enabled: store.canCollapseAllArchiveFolders,
                perform: { store.collapseAllArchiveFolders() }),
            action("next-folder", L10n.text("Next Folder"), shortcut: shortcut(.nextFolder),
                enabled: store.archiveFolderTargets?.next != nil,
                perform: { store.selectNextArchiveFolder() }),
            // The command ID predates the rename; "unfinished" still finds it.
            action("next-unfinished-folder", L10n.text("Next Folder with Unmarked Items"),
                keywords: ["unfinished", "unreviewed", "undecided", "mixed"],
                enabled: store.archiveFolderTargets?.nextUnfinished != nil,
                perform: { store.selectNextUnfinishedArchiveFolder() }),
            action("previous-folder", L10n.text("Previous Folder"), shortcut: shortcut(.previousFolder),
                enabled: store.archiveFolderTargets?.previous != nil,
                perform: { store.selectPreviousArchiveFolder() }),
            action("enclosing-folder", L10n.text("Enclosing Folder"), shortcut: commandShortcut(.enclosingFolder),
                enabled: index?.node(for: selected)?.parentID != nil,
                perform: { store.selectEnclosingArchiveFolder() }),
            action("current-item-folder", L10n.text("Show Current Item’s Folder"),
                enabled: store.currentItemArchiveFolderID.map { $0 != selected } == true,
                perform: { store.revealCurrentItemArchiveFolder() }),
            action("all-media", L10n.text("Go to All Media"), enabled: !selected.isEmpty,
                perform: { store.selectArchiveFolder("") }),
        ]
        // Bound both the action count and path work; no media enumeration.
        if let index, index.nodes.count - 1 <= 2_000, store.hasArchiveFolders {
            result += index.directories.filter { !$0.id.isEmpty }.map { folder in
                let path = folder.id.removingPercentEncoding ?? folder.id
                return action("archive-folder-" + folder.id, L10n.text("Go to Folder “\(path)”"),
                    enabled: folder.id != selected, perform: { store.selectArchiveFolder(folder.id) })
            }
        }
        return result
    }

    private func chooseFirstEnabledAction() {
        selectedActionID = filteredActions.first(where: \.isEnabled)?.id
    }

    private func moveSelection(by offset: Int) {
        let enabled = filteredActions.filter(\.isEnabled)
        guard !enabled.isEmpty else {
            selectedActionID = nil
            return
        }
        guard let currentID = selectedActionID,
              let index = enabled.firstIndex(where: { $0.id == currentID })
        else {
            self.selectedActionID = enabled[0].id
            revealKeyboardSelection()
            return
        }
        let next = (index + offset + enabled.count) % enabled.count
        selectedActionID = enabled[next].id
        revealKeyboardSelection()
    }

    private func revealKeyboardSelection() {
        selectionRevealGeneration &+= 1
    }

    private func runSelectedAction() {
        guard let action = filteredActions.first(where: { $0.id == selectedActionID }) else { return }
        run(action)
    }

    private func run(_ action: ActionPaletteAction) {
        guard action.isEnabled else { return }
        store.dismissActionPalette(then: action.perform)
    }

    /// Flat rows for installed editors, then each file's default app.
    /// They resolve the selection when run, after the palette closes.
    private func openWithActions() -> [ActionPaletteAction] {
        let isEnabled = store.canHandOffOriginals(.selection)
        let keywords = ["open with", "editor", "app", "application", "original", L10n.text("Open With")]
        return editorCatalog.editors.map { editor in
            ActionPaletteAction(
                id: "open-with-\(editor.id)",
                category: L10n.text("Files & folders"),
                title: L10n.text("Open with \(editor.title)"),
                detail: L10n.text("Open the selected originals in place"),
                symbol: "arrow.up.forward.app",
                keywords: keywords,
                isEnabled: isEnabled,
                perform: { OriginalFilesOpener.open(.selection, with: .editor(editor), store: store) }
            )
        } + [
            ActionPaletteAction(
                id: "open-with-default-app",
                category: L10n.text("Files & folders"),
                title: L10n.text("Open with Default App"),
                detail: L10n.text("Open each selected original in its default app"),
                symbol: "arrow.up.forward.app",
                keywords: keywords,
                isEnabled: isEnabled,
                perform: { OriginalFilesOpener.open(.selection, with: .defaultApplication, store: store) }
            ),
        ]
    }

    private func starActions() -> [ActionPaletteAction] {
        StarRating.allCases.map { rating in
            let title = L10n.plural("Set %lld Stars", rating.count)
            return ActionPaletteAction(
                id: "stars-\(rating.count)",
                category: L10n.text("Rate & label"),
                title: title,
                detail: L10n.text("Apply a portable star rating to the current photo or selection"),
                symbol: "star",
                shortcut: shortcut([ReviewShortcutAction.oneStar, .twoStars, .threeStars, .fourStars, .fiveStars][rating.count - 1]),
                keywords: ["rating", "metadata", "xmp"],
                isEnabled: store.canRateSelection,
                perform: { store.setStarRating(rating) }
            )
        }
    }

    private func colorLabelActions() -> [ActionPaletteAction] {
        PhotoColorLabel.allCases.map { label in
            let title = L10n.text("Set \(label.localizedDisplayName) Color Label")
            return ActionPaletteAction(
                id: "color-label-\(label.rawValue)",
                category: L10n.text("Rate & label"),
                title: title,
                detail: L10n.text("Apply a portable color label to the current photo or selection"),
                symbol: "tag",
                keywords: ["color", "label", "metadata", "xmp", label.rawValue],
                isEnabled: store.canRateSelection,
                perform: { store.setColorLabel(label) }
            )
        }
    }

    /// "Show … Only" for each media kind and file type in the folder, then the
    /// way back. A folder with a single kind or type has nothing to narrow.
    private func typeFilterActions() -> [ActionPaletteAction] {
        let kinds = store.facets.availableMediaKinds
        // An item without a known format is labeled by its kind, or not at all.
        let types = store.facets.availableTypes.filter { type in
            !type.isEmpty && !kinds.contains { $0.label.caseInsensitiveCompare(type) == .orderedSame }
        }
        guard kinds.count > 1 || store.facets.availableTypes.count > 1 else { return [] }

        func action(
            _ id: String, _ title: String, detail: String = L10n.text("Hide other types; keep other filters"),
            symbol: String, keywords: [String], isEnabled: Bool = true, perform: @escaping @MainActor () -> Void
        ) -> ActionPaletteAction {
            ActionPaletteAction(
                id: id, category: L10n.text("Find & arrange"), title: title, detail: detail,
                symbol: symbol, keywords: keywords,
                isEnabled: isEnabled && !store.isFileOperationRunning, perform: perform
            )
        }

        let kindActions: [ActionPaletteAction] = kinds.count > 1 ? kinds.map { kind in
            switch kind {
            case .photo:
                action("show-photos-only", L10n.text("Show Photos Only"), symbol: "photo",
                       keywords: [L10n.text("images only")]) { store.showOnly(.photo) }
            case .video:
                action("show-videos-only", L10n.text("Show Videos Only"), symbol: "film",
                       keywords: [L10n.text("video filter"), L10n.text("filter videos"), L10n.text("movies only"),
                                  L10n.text("clips only")]) { store.showOnly(.video) }
            case .audio:
                action("show-audio-only", L10n.text("Show Audio Only"), symbol: "waveform",
                       keywords: [L10n.text("recordings only")]) { store.showOnly(.audio) }
            case .text:
                action("show-text-only", L10n.text("Show Text Only"), symbol: "doc.text",
                       keywords: []) { store.showOnly(.text) }
            }
        } : []
        let typeActions: [ActionPaletteAction] = store.facets.availableTypes.count > 1 ? types.map { type in
            // Searching for the extension finds the label Louppe shows for it.
            let extensions = switch type {
            case "JPEG": ["jpg"]
            case "RAW": FolderScanner.rawExtensions.sorted()
            default: [String]()
            }
            return action("show-type-only-\(type)", L10n.text("Show \(type) Only"), symbol: "doc",
                          keywords: [L10n.text("File types")] + extensions) { store.showOnly(fileType: type) }
        } : []
        return kindActions + typeActions + [
            action("show-all-types", L10n.text("Show All Types"),
                   detail: L10n.text("Stop filtering by type; keep other filters"),
                   symbol: "square.stack", keywords: [L10n.text("File types")],
                   isEnabled: store.isFilteringByType) { store.showAllTypes() },
        ]
    }

    private func recentFolderActions() -> [ActionPaletteAction] {
        store.recentFolders.map { folder in
            let name = folder.lastPathComponent.isEmpty
                ? folder.path
                : folder.lastPathComponent
            return ActionPaletteAction(
                id: "recent-folder-\(folder.path)",
                category: L10n.text("Files & folders"),
                title: L10n.text("Open Recent Folder “\(name)”"),
                detail: folder.path,
                symbol: "clock.arrow.circlepath",
                keywords: ["recent", "open", "folder"],
                isEnabled: !store.isFileOperationRunning,
                perform: { store.openFolder(folder) }
            )
        }
    }
}

struct ActionPaletteAction: Identifiable {
    let id: String
    let category: String
    let title: String
    let detail: String
    let symbol: String
    var shortcut: String? = nil
    let keywords: [String]
    let isEnabled: Bool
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
