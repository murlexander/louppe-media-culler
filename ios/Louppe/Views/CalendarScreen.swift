import SwiftUI

/// Every day with photos, month under month, the newest at the bottom. A tap opens a day, and Select several of them.
struct CalendarScreen: View {
    @Environment(LouppeModel.self) private var model
    @Environment(\.calendar) private var calendar
    /// He chooses several days. Home knows, because Escape ends that first and only then leaves the page.
    @Binding var isChoosing: Bool
    let open: (Source) -> Void
    @State private var months: [Month] = []
    /// Nothing is missing of what Home knows.
    @State private var isAll = false
    /// The first moments of the first and the last chosen day.
    @State private var chosen: ClosedRange<Date>?
    /// The room for the button. It is always kept, so that no day moves when the button comes.
    @State private var barHeight: CGFloat = 0

    private struct Known: Equatable { let isWhole: Bool, revision: Int, calendar: Calendar }

    var body: some View {
        CalendarView(months: months, isWhole: isAll && model.isWhole, chosen: chosen, revision: model.revision, bar: barHeight, touched: read, tapped: tap)
            .ignoresSafeArea()
            .overlay { if isAll, model.isWhole, months.isEmpty { ContentUnavailableView("No Photos", systemImage: "photo.on.rectangle") } }
            .overlay(alignment: .bottom) { openButton }
            .navigationTitle("Calendar").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if isChoosing { Button("Cancel", systemImage: "xmark") { isChoosing = false }.tint(.primary) } else { Button("Select") { isChoosing = true }.tint(.primary).disabled(months.isEmpty) }
                }
            }
            .onAppear(perform: begin)
            .task(id: Known(isWhole: model.isWhole, revision: model.revision, calendar: calendar)) {
                let photos = model.photos, calendar = calendar
                let now = await Task.detached(priority: .userInitiated) { Month.all(of: photos, in: calendar) }.value
                guard !Task.isCancelled else { return }
                if now != months { months = now }
                isAll = true
            }
            .onChange(of: isChoosing) { chosen = nil }
            // The days he chose are open, or he has left.
            .onDisappear { isChoosing = false }
    }

    /// The last year is there with the first frame. The years before it follow a moment later, above it.
    private func begin() {
        guard !isAll, let last = model.photos.last?.date, let year = calendar.date(byAdding: .year, value: -1, to: last), let first = calendar.dateInterval(of: .month, for: year) else { return }
        months = Month.all(of: LouppeModel.photos(model.photos, from: first.start, through: last), in: calendar)
    }

    private var openButton: some View {
        let count = chosen.map { chosen in months.reduce(0) { $0 + $1.days.reduce(0) { $0 + (chosen.contains($1.start) ? $1.count : 0) } } } ?? 0
        return ZStack {
            // Never seen. It keeps the room.
            button(0).hidden().accessibilityHidden(true).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 }
            if count > 0 { button(count) }
        }
        .moves(with: count > 0)
    }

    private func button(_ count: Int) -> some View {
        Button { if let chosen { open(model.source(from: chosen.lowerBound, to: chosen.upperBound)) } } label: {
            Text("Open \(count.formatted())").rolls(with: count)
        }
        .buttonStyle(.glassProminent).controlSize(.large).tint(.louppeFilledAccent)
        // Larger, it would cover a week.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityLabel("Open " + CardWords.count(count))
        .padding(.vertical, 8)
    }

    /// A finger is on a day, and what its grid opens with is read while the tap ends.
    private func read(_ day: Month.Day) {
        guard !isChoosing else { return }
        let photos = model.source(from: day.start, to: day.start).photos
        Task { await ImageLoader.shared.expect(photos) }
    }

    /// While he chooses, the first tap is one end and the second the other. A third starts again.
    private func tap(_ day: Month.Day) {
        guard isChoosing else { return open(model.source(from: day.start, to: day.start)) }
        if let one = chosen, one.lowerBound == one.upperBound { chosen = min(one.lowerBound, day.start)...max(one.lowerBound, day.start) } else { chosen = day.start...day.start }
    }
}

private struct CalendarView: UIViewControllerRepresentable {
    let months: [Month]
    let isWhole: Bool
    let chosen: ClosedRange<Date>?
    /// A photo may have been edited, and its day shows it.
    let revision: Int
    let bar: CGFloat
    let touched: (Month.Day) -> Void
    let tapped: (Month.Day) -> Void

    func makeUIViewController(context: Context) -> CalendarController { CalendarController() }

    func updateUIViewController(_ controller: CalendarController, context: Context) {
        (controller.touched, controller.tapped) = (touched, tapped)
        if controller.additionalSafeAreaInsets.bottom != bar { controller.additionalSafeAreaInsets.bottom = bar }
        controller.update(months, isWhole: isWhole, chosen: chosen)
    }
}
