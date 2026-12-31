import MapKit
import SwiftUI

/// The visible items on a map: the same filter, order, selection, decisions
/// and keys as Gallery and Grid. Apple's map loads only after "Show Map".
struct MapReviewView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var state: MapReviewState

    init(store: SessionStore) {
        self.store = store
        state = store.mapReview
    }

    var body: some View {
        // A stack keeps this view, and its onAppear, while there is nothing to show yet.
        ZStack { content }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.appBackground)
            .onAppear { state.refresh(from: store) }
            .onChange(of: store.reviewStateRevision) { state.refresh(from: store) }
            .onChange(of: store.itemsGeneration) { state.refresh(from: store) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.text("Map"))
            .accessibilityIdentifier("mapReview")
    }

    @ViewBuilder
    private var content: some View {
        if let empty = ReviewEmptyState(store: store) {
            ReviewEmptyStateView(store: store, state: empty)
        } else if let points = state.points {
            if points.points.isEmpty {
                noLocations
            } else if !state.allowsAppleMaps {
                consent
            } else {
                MapCanvasHost(store: store, state: state,
                              currentIndex: store.currentItem == nil ? -1 : store.currentIndex,
                              selection: store.selectedIndices, marks: store.reviewStateRevision)
                    .overlay(alignment: .top) {
                        VStack(spacing: 8) {
                            if state.isOffline { MapOfflineNotice() }
                            MapUnlocatedNotice(store: store, check: state.locationCheck)
                        }
                        .padding(.top, 12)
                        .padding(.horizontal, 16)
                    }
                    .overlay(alignment: .bottom) { MapControls(store: store, state: state, points: points) }
            }
        }
    }

    private var consent: some View {
        ContentUnavailableView {
            Label(L10n.text("Map"), systemImage: "map")
        } description: {
            Text(L10n.paragraph(L10n.text("Apple draws this map. It opens on the places where the photos were taken, so Apple can see roughly where that is. Louppe sends Apple no photos or file names. You can turn the map off in Settings.")))
        } actions: {
            // Not the default button: Return also opens a photo in this view,
            // and a stray one must not contact Apple.
            Button(L10n.text("Show Map")) { state.allowAppleMaps() }
                .buttonStyle(.borderedProminent)
                .tint(Color.louppeFilledAccent)
                .accessibilityIdentifier("mapConsent")
        }
    }

    @ViewBuilder
    private var noLocations: some View {
        switch state.locationCheck {
        case .running:
            VStack(spacing: 8) {
                ProgressView()
                Text(L10n.text("Checking locations…")).foregroundStyle(.secondary)
            }
        case .unfinished:
            ContentUnavailableView {
                Label(L10n.text("Locations Not Checked"), systemImage: "mappin.slash")
            } description: {
                Text(L10n.text("Louppe couldn’t finish checking where these items were taken."))
            } actions: {
                Button(L10n.text("Rescan Folder")) { store.rescan() }.disabled(store.isFileOperationRunning)
            }
        case .settled:
            ContentUnavailableView {
                Label(L10n.text("No Locations"), systemImage: "mappin.slash")
            } description: {
                Text(verbatim: [store.filter.isActive
                     ? L10n.text("None of the filtered items saved where it was taken.")
                     : L10n.text("None of these items saved where it was taken."),
                     state.points?.unreadPartnersNote].compactMap { $0 }.joined(separator: " "))
            } actions: {
                if store.filter.place != nil {
                    Button(L10n.text("Show All Places")) { store.showAllPlaces() }
                } else if store.filter.isActive {
                    Button(L10n.text("Clear Filters")) { store.resetFilter() }
                }
            }
        }
    }
}

/// While a folder opens, the choice of the map waits for Ready: nothing has
/// been placed yet and MapKit must not compete with the opening.
struct MapOpeningPlaceholder: View {
    var body: some View {
        VStack(spacing: 8) {
            ProgressView()
            Text(L10n.text("The map opens when the folder is ready.")).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The place filter and the items the map cannot show, in one capsule clear of
/// MapKit's zoom buttons and legal link.
private struct MapControls: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var state: MapReviewState
    let points: MapPointSet
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 4) {
            if store.filter.place == nil {
                Button { if let canvas = state.canvas { store.showOnly(canvas.visibleArea) } } label: {
                    label(L10n.text("Show Only This Area"))
                }
                .tint(Color.primary)
                .disabled(!state.hasItemsInView)
                .help(L10n.text("Hide everything outside the map’s edges. Hold ⇧ and drag to choose a smaller area."))
            } else {
                Button { store.showAllPlaces() } label: { label(L10n.text("Show All Places")) }
                    .tint(Color.louppeAccent)
                    .fontWeight(.semibold)
            }
            if points.withoutLocation > 0 {
                Divider().frame(height: 16)
                switch state.locationCheck {
                case .running:
                    ProgressView().controlSize(.mini).padding(.leading, 6)
                    label(L10n.text("Checking locations…")).foregroundStyle(.secondary)
                case .unfinished:
                    label(L10n.text("Locations Not Checked")).foregroundStyle(.secondary)
                    Button { store.rescan() } label: { label(L10n.text("Rescan Folder")) }
                        .tint(Color.primary)
                        .help(L10n.text("Louppe couldn’t finish checking where these items were taken."))
                case .settled:
                    Button { store.showItemsWithoutLocation() } label: {
                        label(L10n.plural("%lld without location", points.withoutLocation))
                    }
                    .tint(Color.primary)
                    .help([L10n.text("Show these items in Grid. They did not save where they were taken."),
                           points.unreadPartnersNote].compactMap { $0 }.joined(separator: " "))
                }
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .modifier(FloatingControlSurface(shape: Capsule(), reduceTransparency: reduceTransparency, contrast: contrast))
        .padding(.bottom, 16)
        .disabled(store.isFileOperationRunning)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mapControls")
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .monospacedDigit()
            .padding(.horizontal, 6)
            .frame(minHeight: 36)
            .contentShape(Rectangle())
    }
}

private extension MapPointSet {
    /// Together mode never opens a pair's JPEG, so its location stays unknown.
    var unreadPartnersNote: String? {
        unreadPartners > 0 ? L10n.plural("In %lld RAW+JPEG pairs only the RAW file was checked.", unreadPartners) : nil
    }
}

/// F, D, stars and labels act on the selection, or on the current photo while
/// its pin is in view. Whatever of that has no pin is named here.
private struct MapUnlocatedNotice: View {
    @ObservedObject var store: SessionStore
    let check: MapLocationCheck
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let targets = store.unlocatedTargets
        let text = text(for: targets)
        // The container stays, so a change of the text is announced.
        ZStack {
            if let text {
                HStack(spacing: 12) {
                    Label(text, systemImage: "mappin.slash")
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    if targets.count == 1, let index = targets.first {
                        Button(L10n.text("Show in Gallery")) { store.openInGalleryFromMap(index) }
                            .buttonStyle(.borderless)
                            .tint(Color.louppeAccent)
                            .fontWeight(.semibold)
                            .fixedSize()
                    }
                }
                .font(.callout)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .frame(minHeight: 36)
                .modifier(FloatingControlSurface(shape: RoundedRectangle(cornerRadius: 18, style: .continuous),
                                                 reduceTransparency: reduceTransparency, contrast: contrast, role: .panel))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("mapUnlocated")
            }
        }
        .onChange(of: text, initial: true) { _, text in
            if let text { AccessibilityNotification.Announcement(text).post() }
        }
    }

    private func text(for targets: [Int]) -> String? {
        guard let first = targets.first, store.items.indices.contains(first) else { return nil }
        if targets.count > 1 { return L10n.plural("%lld selected items have no location, so they aren’t on the map.", targets.count) }
        let item = store.items[first], name = item.displayName
        switch check {
        case .running: return L10n.text("“\(name)” isn’t on the map yet. Louppe is still checking locations.")
        case .unfinished: return L10n.text("“\(name)” isn’t on the map. Louppe couldn’t finish checking locations.")
        case .settled: break
        }
        return item.pairedFile?.metadataIsLoaded == false
            ? L10n.text("The RAW file of “\(name)” has no location, so it isn’t on the map. Its JPEG was not checked.")
            : L10n.text("“\(name)” has no location, so it isn’t on the map.")
    }
}

/// Settings' switch for the choice first made with "Show Map".
struct MapSettingsSection: View {
    @ObservedObject var state: MapReviewState

    var body: some View {
        Section {
            Toggle(L10n.text("Show Apple’s map"), isOn: Binding(
                get: { state.allowsAppleMaps }, set: { state.setAllowsAppleMaps($0) }))
                .accessibilityIdentifier("louppe.settings.appleMap")
        } header: {
            Text(L10n.text("Apple’s map"))
        } footer: {
            Text(L10n.paragraph(L10n.text("The map view opens on the places where your photos were taken, so Apple can see roughly where that is. Louppe sends Apple no photos or file names. With this off, the map view asks before it loads anything.")))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct MapOfflineNotice: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Label(L10n.text("Apple’s map can’t load. Photos keep their places."), systemImage: "wifi.slash")
            .font(.callout)
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .modifier(FloatingControlSurface(shape: Capsule(), reduceTransparency: reduceTransparency,
                                             contrast: contrast, role: .panel))
            .accessibilityElement(children: .combine)
    }
}

/// Mounts the folder's one canvas, which outlives this view.
private struct MapCanvasHost: NSViewRepresentable {
    @ObservedObject var store: SessionStore
    @ObservedObject var state: MapReviewState
    /// From a view's `body`: reads made in `updateNSView` are not followed.
    let currentIndex: Int, selection: Set<Int>, marks: UInt64
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ host: NSView, context: Context) {
        guard let canvas = state.canvas(for: store) else { return }
        if canvas.view.superview !== host {
            canvas.view.frame = host.bounds
            canvas.view.autoresizingMask = [.width, .height]
            host.addSubview(canvas.view)
        }
        canvas.update(currentIndex: currentIndex, selection: selection,
                      isRightToLeft: layoutDirection == .rightToLeft, reduceMotion: reduceMotion)
    }

    static func dismantleNSView(_ host: NSView, coordinator: ()) {
        host.subviews.forEach { $0.removeFromSuperview() }
    }
}
