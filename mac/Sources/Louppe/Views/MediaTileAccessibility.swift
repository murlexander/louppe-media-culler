import SwiftUI

/// SwiftUI updates an open context menu in place, so a tile that took another
/// photo would hand that photo to the menu of the one before. A tile whose menu
/// was built is therefore replaced, not updated, for its next photo: the menu
/// keeps its own photo's actions, however it was opened and until it closes.
@MainActor
final class TileMenuUse {
    private var wasBuilt = false
    private var identity = 0
    private var shownID: AnyHashable?
    /// VoiceOver may hold one of the tile's controls from now on.
    var wasReadByAccessibility = false

    func noteBuilt() { wasBuilt = true }

    /// With VoiceOver on, SwiftUI moves the elements of a kept tile to the next
    /// photo, so a tile it has read is built again for another photo.
    func identityOfNextTile(showing id: AnyHashable) -> Int {
        if wasBuilt || (wasReadByAccessibility && id != shownID) {
            identity += 1
            wasBuilt = false
            // What was read belongs to the tile replaced here.
            wasReadByAccessibility = false
        }
        shownID = id
        return identity
    }
}

private struct TileMenuUseKey: EnvironmentKey {
    static let defaultValue: TileMenuUse? = nil
}

extension EnvironmentValues {
    var tileMenuUse: TileMenuUse? {
        get { self[TileMenuUseKey.self] }
        set { self[TileMenuUseKey.self] = newValue }
    }
}

extension SessionStore {
    /// A menu or a VoiceOver element can outlive the list it was made for, and
    /// its index then belongs to another photo.
    func holdsItem(_ revision: PhotoContentRevision, at index: Int) -> Bool {
        items.indices.contains(index) && items[index].contentRevision == revision
    }
}

/// Native menus expose modifier-click and review actions to touch and pointer
/// users without requiring a keyboard or relying on hover.
struct MediaTileContextMenu: View {
    @Environment(\.tileMenuUse) private var tileMenuUse
    @ObservedObject var store: SessionStore
    let index: Int
    let revision: PhotoContentRevision
    let open: () -> Void

    private var isCurrentItem: Bool { store.holdsItem(revision, at: index) }

    var body: some View {
        let _ = tileMenuUse?.noteBuilt()
        Button(L10n.text("Show in Gallery")) {
            if isCurrentItem { open() }
        }
        Button(store.selectedIndices.contains(index)
               ? L10n.text("Remove from Selection") : L10n.text("Add to Selection")) {
            if isCurrentItem { store.toggleSelection(of: index) }
        }
        Divider()
        ShareOriginalsButton(store: store, origin: .item(index: index, revision: revision))
        OpenWithMenu(store: store, origin: .item(index: index, revision: revision))
        Divider()
        ForEach(MediaTileAccessibility.RatingAction.allCases, id: \.self) { action in
            Button(L10n.label(action.rawValue)) {
                if isCurrentItem { store.rate(action.rating, at: index) }
            }
                .disabled(!store.canRate)
        }
        .disabled(!isCurrentItem)
    }
}

/// One consistent VoiceOver description for Browser and Grid media tiles.
///
/// The visual tile communicates several states with borders, badge shapes,
/// and color. VoiceOver needs the same information as text, plus direct
/// alternatives to the click, double-click, and modifier-click gestures.
enum MediaTileAccessibility {
    enum RatingAction: String, CaseIterable, Equatable {
        case yes = "Mark Yes"
        case no = "Mark No"
        case clear = "Clear Decision"

        var rating: Rating {
            switch self {
            case .yes: return .yes
            case .no: return .no
            case .clear: return .undecided
            }
        }
    }

    static func value(
        for item: PhotoItem,
        marks: PhotoItemMetadataState? = nil,
        areMarksKnown: Bool = true,
        isCurrent: Bool,
        isSelected: Bool
    ) -> String {
        var parts = [mediaDescription(for: item)]
        if areMarksKnown {
            let marks = marks ?? item.metadataState
            parts += [
                decisionDescription(for: marks.decision),
                starDescription(for: marks.stars),
                colorDescription(for: marks.color),
            ]
        }
        if isCurrent { parts.append(L10n.text("Current item")) }
        if isSelected { parts.append(L10n.text("Selected")) }
        return parts.joined(separator: ", ")
    }

    static func decisionDescription(
        for state: PhotoItemRatingState
    ) -> String {
        switch state {
        case .yes: return L10n.text("Decision Yes")
        case .no: return L10n.text("Decision No")
        case .undecided: return L10n.text("Unmarked")
        case .mixed: return L10n.text("Mixed decision")
        }
    }

    static func starDescription(for state: PhotoItemStarRatingState) -> String {
        switch state {
        case .unrated: return L10n.text("No stars")
        case .stars(let rating): return starCounts[rating.count - 1]
        case .mixed: return L10n.text("Mixed stars")
        }
    }

    /// Plural lookups are slow and every tile body needs these; the language
    /// is fixed for the process.
    private static let starCounts = (1...5).map { L10n.plural("%lld stars", $0) }
    static let setStarsTitles = (1...5).map { L10n.plural("Set %lld Stars", $0) }
    static let setColorTitles: [(String, PhotoColorLabel)] = [
        (L10n.text("Set Red Label"), .red), (L10n.text("Set Yellow Label"), .yellow), (L10n.text("Set Green Label"), .green),
        (L10n.text("Set Blue Label"), .blue), (L10n.text("Set Purple Label"), .purple)]

    static func colorDescription(for state: PhotoItemColorLabelState) -> String {
        switch state {
        case .none: return L10n.text("No color label")
        case .label(let label): return L10n.text("\(label.localizedDisplayName) color label")
        case .mixed: return L10n.text("Mixed color labels")
        }
    }

    static func ratingActions(canRate: Bool) -> [RatingAction] {
        canRate ? RatingAction.allCases : []
    }

    static func actionHint(canRate: Bool) -> String {
        canRate
            ? L10n.text("Use actions to show, open, change decision, stars, or color label, or select this item.")
            : L10n.text("Use actions to show, open, or select this item.")
    }

    private static func mediaDescription(for item: PhotoItem) -> String {
        if item.fileTypeLabel == "RAW + JPEG" {
            return L10n.text("RAW and JPEG photo")
        }
        return "\(item.fileTypeLabel) \(L10n.label(item.mediaKind.singularLabel))"
    }
}

/// Adds a complete, gesture-free interaction surface for a media tile while
/// leaving its visual behavior to the Browser or Grid.
private struct MediaTileAccessibilityModifier: ViewModifier {
    let item: PhotoItem
    let marks: PhotoItemMetadataState?
    let areMarksKnown: Bool
    let isCurrent: Bool
    let isSelected: Bool
    let showActionTitle: String
    let isStillListed: () -> Bool
    let show: () -> Void
    let open: () -> Void
    let canRate: Bool
    let rate: (Rating) -> Void
    let setStars: (StarRating?) -> Void
    let setColor: (PhotoColorLabel?) -> Void
    let toggleSelection: () -> Void

    /// VoiceOver can keep this element after the list changed.
    private func ifListed(_ action: @escaping () -> Void) -> () -> Void {
        { if isStillListed() { action() } }
    }

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.displayName)
            .accessibilityValue(
                MediaTileAccessibility.value(
                    for: item,
                    marks: marks,
                    areMarksKnown: areMarksKnown,
                    isCurrent: isCurrent,
                    isSelected: isSelected
                )
            )
            .accessibilityHint(
                MediaTileAccessibility.actionHint(canRate: canRate)
            )
            .accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(
                isCurrent || isSelected ? .isSelected : []
            )
            .accessibilityAction(.default, ifListed(show))
            .accessibilityAction(named: Text(showActionTitle), ifListed(show))
            .accessibilityAction(named: Text(L10n.text("Open in Gallery")), ifListed(open))
            .modifier(
                MediaTileRatingActionsModifier(
                    actions: MediaTileAccessibility.ratingActions(
                        canRate: canRate
                    ),
                    rate: { rating in if isStillListed() { rate(rating) } }
                )
            )
            .modifier(
                MediaTileMetadataActionsModifier(
                    isEnabled: canRate,
                    setStars: { stars in if isStillListed() { setStars(stars) } },
                    setColor: { label in if isStillListed() { setColor(label) } }
                )
            )
            .accessibilityAction(
                named: Text(
                    isSelected ? L10n.text("Remove from Selection") : L10n.text("Add to Selection")
                ),
                ifListed(toggleSelection)
            )
    }
}

private struct MediaTileMetadataActionsModifier: ViewModifier {
    let isEnabled: Bool
    let setStars: (StarRating?) -> Void
    let setColor: (PhotoColorLabel?) -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content
                .accessibilityAction(named: Text(L10n.text("Clear Stars"))) { setStars(nil) }
                .accessibilityAction(named: Text(MediaTileAccessibility.setStarsTitles[0])) { setStars(.one) }
                .accessibilityAction(named: Text(MediaTileAccessibility.setStarsTitles[1])) { setStars(.two) }
                .accessibilityAction(named: Text(MediaTileAccessibility.setStarsTitles[2])) { setStars(.three) }
                .accessibilityAction(named: Text(MediaTileAccessibility.setStarsTitles[3])) { setStars(.four) }
                .accessibilityAction(named: Text(MediaTileAccessibility.setStarsTitles[4])) { setStars(.five) }
                .accessibilityAction(named: Text(L10n.text("Clear Color Label"))) { setColor(nil) }
                .accessibilityAction(named: Text(L10n.text("Set Red Label"))) { setColor(.red) }
                .accessibilityAction(named: Text(L10n.text("Set Yellow Label"))) { setColor(.yellow) }
                .accessibilityAction(named: Text(L10n.text("Set Green Label"))) { setColor(.green) }
                .accessibilityAction(named: Text(L10n.text("Set Blue Label"))) { setColor(.blue) }
                .accessibilityAction(named: Text(L10n.text("Set Purple Label"))) { setColor(.purple) }
        } else {
            content
        }
    }
}

/// Adds rating actions only while the same central `canRate` condition that
/// drives the visible controls is true. Omitting unavailable custom actions is
/// clearer to VoiceOver than presenting an action whose store guard is a no-op.
private struct MediaTileRatingActionsModifier: ViewModifier {
    let actions: [MediaTileAccessibility.RatingAction]
    let rate: (Rating) -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if actions.isEmpty {
            content
        } else {
            content
                .accessibilityAction(
                    named: Text(
                        L10n.label(MediaTileAccessibility.RatingAction.yes.rawValue)
                    )
                ) {
                    rate(MediaTileAccessibility.RatingAction.yes.rating)
                }
                .accessibilityAction(
                    named: Text(
                        L10n.label(MediaTileAccessibility.RatingAction.no.rawValue)
                    )
                ) {
                    rate(MediaTileAccessibility.RatingAction.no.rating)
                }
                .accessibilityAction(
                    named: Text(
                        L10n.label(MediaTileAccessibility.RatingAction.clear.rawValue)
                    )
                ) {
                    rate(MediaTileAccessibility.RatingAction.clear.rating)
                }
        }
    }
}

extension View {
    func mediaTileAccessibility(
        item: PhotoItem,
        marks: PhotoItemMetadataState? = nil,
        areMarksKnown: Bool = true,
        isCurrent: Bool,
        isSelected: Bool,
        showActionTitle: String = L10n.text("Show Item"),
        isStillListed: @escaping () -> Bool,
        show: @escaping () -> Void,
        open: @escaping () -> Void,
        canRate: Bool,
        rate: @escaping (Rating) -> Void,
        setStars: @escaping (StarRating?) -> Void,
        setColor: @escaping (PhotoColorLabel?) -> Void,
        toggleSelection: @escaping () -> Void
    ) -> some View {
        modifier(
            MediaTileAccessibilityModifier(
                item: item,
                marks: marks,
                areMarksKnown: areMarksKnown,
                isCurrent: isCurrent,
                isSelected: isSelected,
                showActionTitle: showActionTitle,
                isStillListed: isStillListed,
                show: show,
                open: open,
                canRate: canRate,
                rate: rate,
                setStars: setStars,
                setColor: setColor,
                toggleSelection: toggleSelection
            )
        )
    }
}
