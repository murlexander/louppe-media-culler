import SwiftUI

struct PhotosLibraryView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var browser: PhotosLibraryBrowser
    @Environment(\.dismiss) private var dismiss
    @State private var useDates = false
    @State private var from = Calendar.current.date(byAdding: .year, value: -1, to: Date()) ?? Date()
    @State private var through = Date()

    var body: some View {
        Group {
            if browser.isOpening {
                loading
            } else {
                chooser
            }
        }
        // The chooser keeps its height; opening progress hugs its content.
        .operationSheetFrame(width: 540, height: browser.isOpening ? nil : 560)
        .interactiveDismissDisabled(browser.isOpening)
        .task { if !browser.isOpening { await browser.load() } }
        .onAppear {
            useDates = browser.query.startDate != nil
            from = browser.query.startDate ?? from
            if let end = browser.query.endDate { through = end.addingTimeInterval(-1) }
        }
        .onChange(of: browser.query) { _, _ in
            guard !browser.isOpening, browser.snapshot?.query != browser.query else { return }
            browser.page = 0
            Task { await browser.load() }
        }
    }

    private var chooser: some View {
        SheetForm(title: L10n.text("Apple Photos"), layout: .grouped) {
            if let failure = browser.failure {
                Section {
                    Text(failure.message).font(.callout).foregroundStyle(.orange).textSelection(.enabled)
                    if failure.isSelectionFailure {
                        Button(L10n.text("Retry")) { Task { await browser.load() } }
                    }
                    if failure.requiresDownload {
                        SettingsLink { Text(L10n.text("Open Settings…")) }
                    }
                }
            }
            selection
        } actions: {
            SheetActions {
                SheetCancelButton { dismiss() }
                SheetPrimaryButton(L10n.text("Open"), runsOnReturn: true) {
                    store.openPhotosSelection()
                }
                    .disabled(browser.isLoading || browser.snapshot?.count == nil || browser.snapshot?.count == 0
                              || browser.snapshot?.query != browser.query)
            }
        }
    }

    private var selection: some View {
        Group {
            Section {
                Picker(L10n.text("Source"), selection: $browser.query.albumID) {
                    Text(L10n.text("All Photos and Videos")).tag(String?.none)
                    ForEach(browser.albums) { album in Text(album.title).tag(Optional(album.id)) }
                }
                .disabled(browser.isLoading)
                Picker(L10n.text("Order"), selection: $browser.query.newestFirst) {
                    Text(L10n.text("Newest first")).tag(true)
                    Text(L10n.text("Oldest first")).tag(false)
                }
            }
            Section {
                Toggle(L10n.text("Date range"), isOn: $useDates)
                    .onChange(of: useDates) { _, _ in updateDates() }
                Menu(L10n.text("Recent Dates")) {
                    ForEach(PhotosRecentDateRange.allCases, id: \.self) { range in
                        Button(range.title) { applyRecentDates(range) }
                    }
                }
                if useDates {
                    DatePicker(L10n.text("From"), selection: $from, in: ...through, displayedComponents: .date)
                        .onChange(of: from) { _, _ in updateDates() }
                    DatePicker(L10n.text("Through"), selection: $through, in: from..., displayedComponents: .date)
                        .onChange(of: through) { _, _ in updateDates() }
                }
            }
            Section {
                if browser.isLoading {
                    HStack { ProgressView().controlSize(.small); Text(L10n.text("Reading Photos selection…")) }
                } else if let snapshot = browser.snapshot {
                    Text(L10n.plural("%lld items match this selection.", snapshot.count))
                }
            } footer: {
                Text(L10n.text("Review images load as you browse. Photos may download source data for previews. Original detail and Copy request originals separately. Decisions stay in Louppe. Add to Album requires confirmation. Live Photos use their still image."))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Opening the chosen selection: saving decisions, then preparing items.
    private var loading: some View {
        let stop = OperationProgressSheet<AnyView>.Stop(title: L10n.text("Cancel"), isCancelAction: true) {
            store.cancelPhotosOpening()
        }
        let note = AnyView(Text(L10n.text("Opening the selection does not download its originals."))
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true))
        return Group {
            if let progress = browser.progress {
                let preparing = L10n.plural("Preparing %@ of %lld items…", progress.total, arguments: [L10n.number(progress.completed)])
                // The headline is the count, so there is no separate count line.
                OperationProgressSheet(
                    headline: preparing,
                    progress: .determinate(value: Double(progress.completed) + progress.downloadFraction,
                                           total: Double(max(1, progress.total)), summary: nil),
                    accessibilityLabel: preparing,
                    stop: stop
                ) { note }
            } else {
                OperationProgressSheet(
                    headline: L10n.text("Saving decisions before opening Photos…"),
                    progress: .indeterminate,
                    accessibilityLabel: L10n.text("Saving decisions before opening Photos…"),
                    stop: stop
                ) { note }
            }
        }
    }

    private func updateDates() {
        guard !browser.isOpening else { return }
        var query = browser.query
        query.startDate = useDates ? Calendar.current.startOfDay(for: from) : nil
        query.endDate = useDates
            ? Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: through))
            : nil
        browser.query = query
    }

    private func applyRecentDates(_ range: PhotosRecentDateRange) {
        guard let interval = range.interval() else { return }
        from = interval.start
        through = interval.end.addingTimeInterval(-1)
        useDates = true
        updateDates()
    }
}
