import AppKit
import Combine

/// A tile's context menu: modifier-click and review actions for touch and
/// pointer users, without a keyboard or hover. It is built when asked for and
/// belongs to one photo: a choice acts only while the list still holds that
/// photo at its place. It follows the store and the editor list while open.
@MainActor
final class MediaTileMenu: NSMenu {
    private let store: SessionStore
    private let index: Int
    private let revision: PhotoContentRevision
    private let select: NSMenuItem, share: NSMenuItem, openWith: NSMenuItem
    private var ratings: [NSMenuItem] = []
    private var editors: [PhotoEditorApplication]?
    private var changes: AnyCancellable?
    private var origin: OriginalFilesOrigin { .item(index: index, revision: revision) }

    init(store: SessionStore, index: Int, revision: PhotoContentRevision, open: @escaping () -> Void) {
        self.store = store
        self.index = index
        self.revision = revision
        func ifListed(_ action: @escaping () -> Void) -> () -> Void {
            { if store.holdsItem(revision, at: index) { action() } }
        }
        func share(_ title: String, includesPairedRAWs: Bool) -> NSMenuItem {
            ActionMenuItem(title: title) {
                OriginalFilesSharer.share(.item(index: index, revision: revision), includesPairedRAWs: includesPairedRAWs,
                                          from: .pointer(NSEvent.mouseLocation), store: store)
            }
        }
        select = ActionMenuItem(title: "", run: ifListed { store.toggleSelection(of: index) })
        self.share = store.mayHandOffPairs(.item(index: index, revision: revision))
            ? Self.submenu(L10n.text("Share"), [share(L10n.text("JPEG Only…"), includesPairedRAWs: false),
                                                share(L10n.text("RAW + JPEG…"), includesPairedRAWs: true)])
            : share(L10n.text("Share…"), includesPairedRAWs: false)
        openWith = Self.submenu(L10n.text("Open With"), [])
        ratings = MediaTileAccessibility.RatingAction.allCases.map { action in
            ActionMenuItem(title: L10n.label(action.rawValue), run: ifListed { store.rate(action.rating, at: index) })
        }
        super.init(title: "")
        autoenablesItems = false
        items = [ActionMenuItem(title: L10n.text("Show in Gallery"), run: ifListed(open)), select, .separator(),
                 self.share, openWith, .separator()] + ratings
        let catalog = PhotoEditorCatalog.shared
        // A lookup older than the catalog's interval refreshes off-main.
        catalog.refreshIfStale()
        changes = store.objectWillChange.merge(with: store.reviewWillChange, catalog.objectWillChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.showState() } }
        showState()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: ""), menu = NSMenu()
        menu.autoenablesItems = false
        menu.items = items
        item.submenu = menu
        return item
    }

    private func showState() {
        select.title = store.selectedIndices.contains(index)
            ? L10n.text("Remove from Selection") : L10n.text("Add to Selection")
        let canHandOff = store.canHandOffOriginals(origin)
        for item in [share, openWith] { item.isEnabled = canHandOff }
        let canRate = store.canRate && store.holdsItem(revision, at: index)
        for item in ratings { item.isEnabled = canRate }
        let catalog = PhotoEditorCatalog.shared
        guard editors != catalog.editors else { return }
        editors = catalog.editors
        func open(_ title: String, _ choice: OpenWithChoice) -> NSMenuItem {
            ActionMenuItem(title: title) { [store, origin] in OriginalFilesOpener.open(origin, with: choice, store: store) }
        }
        openWith.submenu?.items = catalog.editors.map { editor in
            let item = open(editor.title, .editor(editor))
            item.image = catalog.icon(for: editor)
            return item
        } + (catalog.editors.isEmpty ? [] : [.separator()]) + [open(L10n.text("Default App"), .defaultApplication)]
    }
}
