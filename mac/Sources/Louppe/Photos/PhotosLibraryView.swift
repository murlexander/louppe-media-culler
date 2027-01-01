import SwiftUI

struct PhotosLibraryView: View {
    private enum Dates: Hashable {
        case all
        case recent(PhotosRecentDateRange)
        case custom
    }

    @ObservedObject var store: SessionStore
    @ObservedObject var browser: PhotosLibraryBrowser
    @Environment(\.dismiss) private var dismiss
    @State private var dates = Dates.all
    @State private var from = Calendar.current.date(byAdding: .year, value: -1, to: Date()) ?? Date()
    @State private var through = Date()
    /// Open stores it; Cancel doesn't.
    @State private var downloads = true

    var body: some View {
        // Setup only: opening the selection shows in the progress panel, and
        // Cancel or a failure brings the chooser back.
        chooser
            .operationSheetFrame(width: 540, height: 460)
            .task {
                if browser.keepsChooserStateOnce {
                    browser.keepsChooserStateOnce = false
                } else if !browser.isOpening {
                    await browser.load()
                }
            }
            .onAppear {
                showDates(of: browser.query)
                downloads = store.photosDownloadPermission != .off
            }
            // An answer given in Settings meanwhile is the newer one.
            .onChange(of: store.photosDownloadPermission) { _, permission in downloads = permission != .off }
            .onChange(of: browser.query) { _, _ in
                guard !browser.isOpening, browser.snapshot?.query != browser.query else { return }
                browser.page = 0
                Task { await browser.load() }
            }
            // Back from System Settings, where access may have been given.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await browser.retryAfterMissingAccess() }
            }
    }

    private var isMissingAccess: Bool { browser.failure?.isMissingAccess == true }

    private var chooser: some View {
        SheetForm(title: L10n.text("Apple Photos"), layout: .grouped) {
            if isMissingAccess {
                Section {
                    Text(L10n.text("Louppe needs access to Photos to show your library."))
                        .fixedSize(horizontal: false, vertical: true)
                    SystemSettingsButton(page: .photos)
                }
            } else {
                if let failure = browser.failure {
                    Section {
                        Text(failure.message).font(.callout).foregroundStyle(.orange).textSelection(.enabled)
                        if failure.isSelectionFailure {
                            Button(L10n.text("Retry")) { Task { await browser.load() } }
                        }
                    }
                }
                selection
            }
        } actions: {
            SheetActions {
                // The check before opening, inline beside the actions like
                // Export's and Add to Album's, then what it found.
                if browser.isLoading {
                    ProgressView().controlSize(.small)
                    Text(L10n.text("Reading Photos selection…")).font(.caption).foregroundStyle(.secondary)
                } else if let snapshot = browser.snapshot {
                    Text(L10n.plural("%lld items match this selection.", snapshot.count))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } trailing: {
                SheetCancelButton { dismiss() }
                SheetPrimaryButton(L10n.text("Open"), runsOnReturn: true) {
                    store.setPhotosDownloads(allowed: downloads)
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
                Picker(L10n.text("Dates"), selection: $dates) {
                    Text(L10n.text("All dates")).tag(Dates.all)
                    ForEach(PhotosRecentDateRange.allCases, id: \.self) { range in
                        Text(range.title).tag(Dates.recent(range))
                    }
                    Text(L10n.text("Chosen dates")).tag(Dates.custom)
                }
                .onChange(of: dates) { _, _ in updateDates() }
                if dates == .custom {
                    DatePicker(L10n.text("From"), selection: $from, in: ...through, displayedComponents: .date)
                        .onChange(of: from) { _, _ in updateDates() }
                    DatePicker(L10n.text("Through"), selection: $through, in: from..., displayedComponents: .date)
                        .onChange(of: through) { _, _ in updateDates() }
                }
            }
            Section {
                Toggle(L10n.text("Download from iCloud"), isOn: $downloads)
            } footer: {
                PhotosDownloadsDescription()
            }
        }
    }

    private func showDates(of query: PhotosLibraryQuery) {
        guard let start = query.startDate, let end = query.endDate else { return dates = .all }
        from = start
        through = end.addingTimeInterval(-1)
        dates = PhotosRecentDateRange.allCases
            .first { $0.interval() == DateInterval(start: start, end: max(start, end)) }
            .map(Dates.recent) ?? .custom
    }

    private func updateDates() {
        guard !browser.isOpening else { return }
        let calendar = Calendar.current
        var query = browser.query
        switch dates {
        case .all:
            query.startDate = nil
            query.endDate = nil
        case .recent(let range):
            guard let interval = range.interval() else { return }
            query.startDate = interval.start
            query.endDate = interval.end
            // “Chosen dates” then starts from this range.
            from = interval.start
            through = interval.end.addingTimeInterval(-1)
        case .custom:
            query.startDate = calendar.startOfDay(for: from)
            query.endDate = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: through))
        }
        browser.query = query
    }
}
