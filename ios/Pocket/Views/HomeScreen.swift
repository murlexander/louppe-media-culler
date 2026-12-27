import PhotosUI
import SwiftUI

struct HomeScreen: View {
    @Environment(PocketModel.self) private var model
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.scenePhase) private var phase
    @State private var path: [Source] = []
    @State private var asksForDates = false
    @State private var picksMore = false
    @State private var support: SupportSheet?
    @State private var showsAllTrips = false
    @State private var showsAllAlbums = false
    /// The width between the margins, which says how many trips and albums stand side by side.
    @State private var width: CGFloat = 0
    /// How far the buttons of an iPad window reach into the page. There is no bar to hold them.
    @State private var windowButtons: CGFloat = 0

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $path) {
            content
                .accessibilityElement(children: .contain).accessibilityLabel("Louppe")
                .navigationTitle("Louppe")
                // Only the way back has this name. The page itself has no bar.
                .toolbar(.hidden, for: .navigationBar)
                .modifier(TopFade())
                .navigationDestination(for: Source.self) { source in
                    // Another card in its place gets a screen of its own.
                    GridScreen(source: source, decisions: model.decisions, home: { path = [] }, show: { path = [$0.source] }).id(source.id)
                }
        }
        .sheet(isPresented: $asksForDates) { DatesSheet { path.append($0) } }
        .sheet(isPresented: $picksMore) { LimitedPicker().ignoresSafeArea() }
        .modifier(SupportHosting(sheet: $support, isElsewhere: !path.isEmpty || asksForDates || picksMore))
        .task { await model.load() }
        .onChange(of: phase) { _, new in if new == .active { Task { await model.cameBack() } } }
        .alert("Louppe", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) { } message: { Text(model.problem ?? "") }
    }

    @ViewBuilder private var content: some View {
        switch model.access {
        case .unknown:
            ContentUnavailableView {
                Label("Choose from Your Photos", systemImage: "photo.stack")
            } description: {
                Text("Photos stay on this device. Louppe never edits them, and deletes only what you tell it to.").foregroundStyle(Color.quiet)
            } actions: {
                Button("Continue") { Task { await model.askForAccess() } }.buttonStyle(.glassProminent).tint(.louppeFilledAccent)
            }
        case .denied:
            ContentUnavailableView {
                Label("No Access to Photos", systemImage: "lock")
            } description: {
                Text("Allow access in Settings to choose from your photos.").foregroundStyle(Color.quiet)
            } actions: { SettingsButton() }
        case .limited, .full:
            if !model.isLoaded { ProgressView() } else { ScrollViewReader { library($0) } }
        }
    }

    private func library(_ page: ScrollViewProxy) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                CardsSection { open($0.source) }
                if model.access == .limited { limited }
                if model.photos.isEmpty {
                    ContentUnavailableView("No Photos", systemImage: "photo.on.rectangle")
                } else {
                    section("Dates") { DatesRow(open: open, choose: { asksForDates = true }) }
                    if !model.trips.isEmpty { section("Trips") { trips(page) } }
                    if model.shelves?.isEmpty != true { section("Albums") { albums(page) } }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Button("Support Louppe") { support = .tips }
                .font(.subheadline).foregroundStyle(Color.quiet).buttonStyle(.plain)
                .frame(minHeight: 44).contentShape(.rect).padding(.bottom, 12)
        }
        .contentMargins(.top, windowButtons, for: .scrollContent)
        .onGeometryChange(for: CGFloat.self) { max(0, $0.containerCornerInsets.topLeading.height) } action: { windowButtons = $0 }
    }

    /// Two quick taps open one grid, not two.
    private func open(_ source: Source) {
        if path.isEmpty, !asksForDates, !picksMore, support == nil { path.append(source) }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            content()
        }
        // Where the page goes when the section is rolled up: a little above it, clear of the fade at the top.
        .padding(.top, 16).id(title).padding(.top, -16)
    }

    @ViewBuilder private func trips(_ page: ScrollViewProxy) -> some View {
        let columns = HomeCount.columns(in: width, atLeast: 320, spacing: 20)
        let few = HomeCount.trips(of: model.trips.count, columns: columns)
        let shown = Array(model.trips.prefix(showsAllTrips ? model.trips.count : few)), picks = model.tripPicks
        // Not a lazy grid. With one above the albums, the way back from an album moves the page by a few rows.
        Grid(alignment: .topLeading, horizontalSpacing: 20, verticalSpacing: 14) {
            ForEach(Array(stride(from: 0, to: shown.count, by: columns)), id: \.self) { first in
                GridRow {
                    ForEach(shown[first..<min(first + columns, shown.count)]) { trip in
                        NavigationLink(value: trip) { TripCard(source: trip, picks: picks[trip.id] ?? 0) }.buttonStyle(.plain)
                    }
                    // A last row that is not full keeps the width of the columns.
                    ForEach(min(columns, shown.count - first)..<columns, id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
                }
            }
        }
        if model.trips.count > few { UnrollLine(name: "Trips", count: model.trips.count, isUnrolled: $showsAllTrips, page: page) }
    }

    @ViewBuilder private func albums(_ page: ScrollViewProxy) -> some View {
        // Large text needs the width for the names.
        let columns = HomeCount.columns(in: width, atLeast: textSize.isAccessibilitySize ? 280 : 104, spacing: 12)
        let few = HomeCount.albums(of: model.recentAlbums.count, columns: columns)
        AlbumsGrid(columns: columns, few: few, showsAll: showsAllAlbums) { source in
            // A large album takes a moment to open. By then he may be somewhere else, and stays there.
            open(source)
        }
        if model.recentAlbums.count > few { UnrollLine(name: "Albums", count: model.recentAlbums.count, isUnrolled: $showsAllAlbums, page: page) }
    }

    private var limited: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(model.photos.count == 1 ? "Louppe can see 1 photo" : "Louppe can see \(model.photos.count) photos")
            Spacer()
            Button("Choose More") { picksMore = true }.buttonStyle(.glass)
        }
    }
}

private struct DatesSheet: View {
    @Environment(PocketModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let open: (Source) -> Void
    @State private var start = Date()
    @State private var end = Date()

    private var source: Source { model.source(from: start, to: end) }

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("From", selection: $start, displayedComponents: .date)
                DatePicker("To", selection: $end, displayedComponents: .date)
                LabeledContent("Photos", value: "\(source.photos.count)")
            }
            .navigationTitle("Dates").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Open") { let chosen = source; dismiss(); open(chosen) }.disabled(source.photos.isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            guard let last = model.photos.last?.date else { return }
            end = last
            start = Calendar.current.date(byAdding: .day, value: -6, to: last) ?? last
        }
    }
}

/// iOS's own sheet for changing which photos the app may see.
private struct LimitedPicker: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> Host { Host { dismiss() } }
    func updateUIViewController(_ controller: Host, context: Context) {}

    final class Host: UIViewController {
        private let done: () -> Void
        private var isPresented = false
        init(done: @escaping () -> Void) { self.done = done; super.init(nibName: nil, bundle: nil) }
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard !isPresented else { return }
            isPresented = true
            PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: self) { _ in Task { @MainActor in self.done() } }
        }
    }
}
