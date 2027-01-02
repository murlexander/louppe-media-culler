import SwiftUI

extension ActionPaletteView {
    var actions: [ActionPaletteAction] {
        fileActions + arrangeActions + ratingActions + playbackActions + selectionActions + viewActions
            + archiveFolderActions()
    }

    private var originalsReason: String? {
        store.camera != nil ? CameraSession.unavailable : store.reviewsApplePhotos ? PhotosReviewBatch.unavailable : nil
    }

    private var playableReason: String { L10n.text("Select a playable video or audio recording first") }

    private var zoomReason: String {
        store.viewMode == .map ? L10n.text("No photos are on the map") : L10n.text("Switch to Grid or Map first")
    }

    private var fileActions: [ActionPaletteAction] {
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
                unavailableReason: originalsReason,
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
                unavailableReason: store.camera == nil ? nil : CameraSession.unavailable,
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
                unavailableReason: store.wholeFolderToolsUnavailableReason,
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
                unavailableReason: store.wholeFolderToolsUnavailableReason,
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
                unavailableReason: store.wholeFolderToolsUnavailableReason,
                perform: { store.presentSourceOrganization(configuration: .dateTakenOnly) }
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
    }

    private var arrangeActions: [ActionPaletteAction] {
        [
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
                unavailableReason: L10n.text("No filters are active"),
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
                unavailableReason: store.reviewsApplePhotos ? PhotosReviewBatch.unavailable : nil,
                perform: { store.groupedReview.analyze() }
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
                unavailableReason: originalsReason,
                perform: { store.groupedReview.enter(.exactDuplicates) }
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
                unavailableReason: store.reviewsApplePhotos ? PhotosReviewBatch.unavailable : nil,
                perform: { store.groupedReview.enter(.likelySimilarPhotos) }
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
                perform: { store.groupedReview.enter(.captureBursts) }
            ),
            ActionPaletteAction(
                id: "return-normal-review",
                category: L10n.text("Find & arrange"),
                title: L10n.text("Return to Normal Review"),
                detail: L10n.text("Restore normal filtered order"),
                symbol: "arrow.uturn.backward.circle",
                keywords: [L10n.text("normal review"), L10n.text("leave groups"), L10n.text("exit grouped review")],
                isEnabled: store.groupedReview.isActive && !store.isFileOperationRunning,
                unavailableReason: L10n.text("No review group is active"),
                perform: { store.groupedReview.exit() }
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
                unavailableReason: store.isChangingRawJPEGPairingMode ? L10n.text("Updating RAW + JPEG review")
                    : store.isXMPPublicationRunning ? L10n.text("Wait for XMP sidecar work to finish")
                    : L10n.text("No matching RAW + JPEG pairs in this folder"),
                perform: {
                    store.setRawJPEGPairingMode(
                        store.rawJPEGPairingMode == .together ? .separate : .together
                    )
                }
            ),
        ]
    }

    private var ratingActions: [ActionPaletteAction] {
        [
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
    }

    private var playbackActions: [ActionPaletteAction] {
        [
            ActionPaletteAction(
                id: "select-previous-item",
                category: L10n.text("Navigate & play"),
                title: L10n.text("Select Previous Item"),
                detail: L10n.text("Choose the previous visible item, including when reviewing a video"),
                symbol: "chevron.left",
                shortcut: joined(shortcut(.previous), store.currentItem?.isPlayableMedia == true ? "" : commandShortcut(.slower)),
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
                shortcut: joined(shortcut(.next), store.currentItem?.isPlayableMedia == true ? "" : commandShortcut(.faster)),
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
                unavailableReason: playableReason,
                perform: { _ = store.adjustCurrentPlayableMediaPlaybackRate(forward: false) }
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
                unavailableReason: playableReason,
                perform: { _ = store.adjustCurrentPlayableMediaPlaybackRate(forward: true) }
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
                unavailableReason: L10n.text("Select a playable video in Gallery first"),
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
                unavailableReason: L10n.text("Select a playable video in Gallery first"),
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
                unavailableReason: L10n.text("Select a playable video in Gallery first"),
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
                unavailableReason: L10n.text("Select a playable video in Gallery first"),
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
                unavailableReason: playableReason,
                perform: { _ = store.toggleCurrentPlayableMedia() }
            ),
        ]
        + playbackRateActions()
    }

    private var selectionActions: [ActionPaletteAction] {
        [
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
                unavailableReason: L10n.text("No multi-selection is active"),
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
                unavailableReason: store.cameraCleanUpReason,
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
                unavailableReason: store.cameraCleanUpReason,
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
                unavailableReason: store.cameraCleanUpReason,
                perform: { store.requestCleanUp(.keepOnlyYes) }
            ),
        ]
        // Apple Photos keeps a RAW and its JPEG as one item.
        + (store.photosBatch == nil ? [
            ActionPaletteAction(
                id: "trash-paired-jpegs",
                category: L10n.text("Select & clean up"),
                title: L10n.text("Trash Paired JPEGs…"),
                detail: L10n.text("Keep the RAW file from each matching RAW + JPEG pair"),
                symbol: "photo.badge.minus",
                keywords: [L10n.text("clean up"), "archive", "pair", "raw", "jpeg", "jpg", L10n.text("keep raw"), "delete", "remove"],
                isEnabled: store.canCleanUp && store.hasCleanUpTargets(for: .pairedJPEGs),
                unavailableReason: store.cameraCleanUpReason,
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
                unavailableReason: store.cameraCleanUpReason,
                perform: { store.requestCleanUp(.pairedRAWs) }
            ),
        ] : [])
        + [
            ActionPaletteAction(
                id: "undo",
                category: L10n.text("Select & clean up"),
                title: L10n.text("Undo Louppe Action"),
                detail: L10n.text("Restore the latest review, metadata, Trash, or organization action"),
                symbol: "arrow.uturn.backward",
                shortcut: shortcut(.undo, command: .undo),
                keywords: ["restore", "revert", L10n.text("undo action")],
                isEnabled: store.canUndo,
                unavailableReason: L10n.text("Nothing to undo"),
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
        ]
    }

    private var viewActions: [ActionPaletteAction] {
        [
            ActionPaletteAction(
                id: "gallery",
                category: L10n.text("View & inspect"),
                title: L10n.text("Switch to Gallery"),
                detail: L10n.text("Review one photo, video, or audio file at a time"),
                symbol: "photo",
                shortcut: shortcut(.grid),
                keywords: ["view", "single"],
                isEnabled: store.viewMode != .gallery,
                unavailableReason: L10n.text("This view is already selected"),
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
                unavailableReason: L10n.text("This view is already selected"),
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
                unavailableReason: L10n.text("This view is already selected"),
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
                unavailableReason: zoomReason,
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
                unavailableReason: zoomReason,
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
                unavailableReason: L10n.text("Select a photo in Gallery first"),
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
                unavailableReason: L10n.text("Select a photo in Gallery first"),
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
        ]
    }

    private func playbackRateActions() -> [ActionPaletteAction] {
        let rates: [(id: String, rate: Double, title: String, detail: String, symbol: String, keywords: [String])] = [
            ("1x", 1, L10n.text("Set Playback Speed to 1×"),
             L10n.text("Review the current video or audio recording at normal speed"), "1.circle", ["normal", "1x"]),
            ("1-5x", 1.5, L10n.text("Set Playback Speed to 1.5×"),
             L10n.text("Play the current video or audio recording at 1.5× speed"), "1.circle", ["1.5x"]),
            ("2x", 2, L10n.text("Set Playback Speed to 2×"),
             L10n.text("Review the current video or audio recording at double speed"), "2.circle", ["double", "2x"]),
            ("2-5x", 2.5, L10n.text("Set Playback Speed to 2.5×"),
             L10n.text("Play the current video or audio recording at 2.5× speed"), "2.circle", ["2.5x"]),
        ]
        return rates.map { speed in
            ActionPaletteAction(
                id: "set-playback-rate-\(speed.id)",
                category: L10n.text("Navigate & play"),
                title: speed.title,
                detail: speed.detail,
                symbol: speed.symbol,
                keywords: [L10n.text("video"), L10n.text("audio"), "clip", "recording", "playback", "speed"] + speed.keywords,
                isEnabled: store.canSetCurrentPlayableMediaPlaybackRate,
                unavailableReason: playableReason,
                perform: { store.setCurrentPlayableMediaPlaybackRate(speed.rate) }
            )
        }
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
                unavailableReason: originalsReason,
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
                unavailableReason: originalsReason,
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
            symbol: String, keywords: [String], isEnabled: Bool = true, unavailableReason: String? = nil,
            perform: @escaping @MainActor () -> Void
        ) -> ActionPaletteAction {
            ActionPaletteAction(
                id: id, category: L10n.text("Find & arrange"), title: title, detail: detail,
                symbol: symbol, keywords: keywords,
                isEnabled: isEnabled && !store.isFileOperationRunning,
                unavailableReason: unavailableReason, perform: perform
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
                   isEnabled: store.isFilteringByType,
                   unavailableReason: L10n.text("All types are already shown")) { store.showAllTypes() },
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
