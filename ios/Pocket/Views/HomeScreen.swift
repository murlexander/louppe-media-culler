import PhotosUI
import SwiftUI

struct HomeScreen: View {
    @Environment(PocketModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var path: [Source] = []
    @State private var asksForDates = false
    @State private var picksMore = false
    @State private var hold = HoldState()
    @State private var support: SupportSheet?

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $path) {
            content
                .navigationTitle("Louppe Pocket")
                // Large and in the bar itself, which holds nothing else.
                .toolbarTitleDisplayMode(textSize.isAccessibilitySize ? .inline : .inlineLarge)
                .navigationDestination(for: Source.self) { GridScreen(source: $0, decisions: model.decisions) }
        }
        .environment(hold)
        .overlay {
            if let holding = hold.current { HoldOverlay(holding: holding).transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.14), value: hold.current == nil)
        .sheet(isPresented: $asksForDates) { DatesSheet { path.append($0) } }
        .sheet(isPresented: $picksMore) { LimitedPicker().ignoresSafeArea() }
        .modifier(SupportHosting(sheet: $support, isElsewhere: !path.isEmpty || asksForDates || picksMore || hold.current != nil))
        .task { await model.load() }
        .onChange(of: phase) { _, new in if new == .active { Task { await model.cameBack() } } }
        .alert("Picks", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) { } message: { Text(model.problem ?? "") }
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
            if !model.isLoaded { ProgressView() } else { library }
        }
    }

    private var library: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                CardsSection { path.append($0.source) }
                if model.access == .limited { limited }
                if model.photos.isEmpty {
                    ContentUnavailableView("No Photos", systemImage: "photo.on.rectangle")
                } else {
                    if !model.trips.isEmpty {
                        section("Trips") {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 20, alignment: .top)], spacing: 24) {
                                ForEach(model.trips) { trip in
                                    NavigationLink(value: trip) { TripCard(source: trip, picks: model.picks(in: Set(trip.photos.map(\.id))).count) }.buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    section("Dates") {
                        Button { asksForDates = true } label: { row { Label("Choose Dates", systemImage: "calendar") } }.buttonStyle(.plain)
                    }
                    let albums = model.albums.filter { $0.count > 0 }
                    if !albums.isEmpty {
                        section("Albums") {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 20)], spacing: 10) {
                                ForEach(albums) { album in
                                    Button { Task { path.append(await model.source(for: album)) } } label: { row { AlbumRow(album: album) } }
                                        .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Button("Support Louppe") { support = .tips }
                .font(.subheadline).foregroundStyle(Color.quiet).buttonStyle(.plain)
                .frame(minHeight: 44).contentShape(.rect).padding(.bottom, 12)
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func row(@ViewBuilder _ content: () -> some View) -> some View {
        HStack {
            content()
            Spacer(minLength: 8)
            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
        }
        .frame(minHeight: 48)
        .contentShape(.rect)
    }

    private var limited: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(model.photos.count == 1 ? "1 photo shared" : "\(model.photos.count) photos shared")
            Spacer()
            Button("Choose More") { picksMore = true }.buttonStyle(.glass)
        }
    }
}

private struct TripCard: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let source: Source
    let picks: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 2) {
                ForEach(PocketModel.covers(source.photos)) { LibraryImage(id: $0.id, size: .tile(300)).aspectRatio(0.72, contentMode: .fit) }
            }
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
            let isLarge = textSize.isAccessibilitySize
            let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(source.title).font(.headline)
                    Text(source.dates).font(.subheadline).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
                }
                if !isLarge { Spacer() }
                VStack(alignment: isLarge ? .leading : .trailing, spacing: 2) {
                    Text("\(source.photos.count)").font(.headline).monospacedDigit()
                    if picks > 0 { Text("\(picks) Yes").font(.subheadline).foregroundStyle(Color.yes).monospacedDigit() }
                }
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(source.title), \(source.dates), \(source.photos.count) pictures" + (picks > 0 ? ", \(picks) marked Yes" : ""))
        .accessibilityIdentifier("trip")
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
                LabeledContent("Pictures", value: "\(source.photos.count)")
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
