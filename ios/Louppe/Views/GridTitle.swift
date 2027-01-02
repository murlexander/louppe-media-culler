import SwiftUI

/// The line under the name of a trip or card: what is shown, how many of how many, and what still goes on.
struct GridTitle {
    var filter = GridFilter()
    var counts = FilterCounts()
    /// Tiles, where grouping is on.
    var scenes: Int?
    /// How many photos have been read for grouping.
    var grouped: Int?
    var isListing = false
    /// How many are read for grouping, where that is not every photo.
    var toGroup: Int?

    /// The same said ever shorter. The first that fits is shown.
    var wordings: [String] {
        guard filter.isOn else {
            if isListing { return [CardWords.state(.listing, counts.total)] }
            let all = CardWords.count(counts.total)
            if let grouped { return ["Grouping \(grouped.formatted()) of \((toGroup ?? counts.total).formatted())"] }
            let tail = scenes.map { " in \($0.formatted()) \($0 == 1 ? "group" : "groups")" } ?? ""
            return [all + tail, all]
        }
        let going = isListing ? ", still reading" : grouped != nil ? ", grouping" : ""
        switch (filter.what, filter.mark) {
        case (.everything, nil):
            let all = CardWords.count(counts.matching)
            return ["\(all), \(counts.hiddenCount.formatted()) of them usually hidden\(going)", "\(all), \(counts.hiddenCount.formatted()) usually hidden\(going)", all + going]
        default:
            let whole = filter.what == .everything ? counts.total + counts.hiddenCount : counts.total
            let name = filter.name(besidePairs: counts.hasPairs)
            return ["\(name), \(counts.matching.formatted()) of \(whole.formatted())\(going)", "\(name), \(counts.matching.formatted())\(going)"]
                + (filter.chosen.count > 1 ? ["\(filter.chosen.count) types, \(counts.matching.formatted())\(going)"] : [])
                // Nothing else in the bar says which mark it is.
                + (filter.mark.map { ["\(GridFilter.name($0)), \(counts.matching.formatted())\(going)"] } ?? [])
        }
    }

    /// The days in view, as Photos writes them, from the running numbers of the first and the last one.
    static func dates(_ days: ClosedRange<Int>) -> String {
        func noon(_ day: Int) -> Date { Date(timeIntervalSince1970: (Double(day) + 0.5) * 86400) }
        return DayWords.write(noon(days.lowerBound)..<noon(days.upperBound), in: .gmt)
    }

    /// Away from the end of the grid it says the dates in view, unless a filter or something under way has to be told.
    func text(width: CGFloat, dates: String?) -> String {
        if let dates, !filter.isOn, !isListing, grouped == nil { return dates }
        return text(width: width)
    }

    /// The bar gives this line what its buttons leave, and cuts off the end of a longer one.
    private func text(width: CGFloat) -> String {
        wordings.first { Self.fits($0, width) } ?? wordings.last!
    }

    static func fits(_ text: String, _ width: CGFloat) -> Bool {
        (text as NSString).size(withAttributes: [.font: UIFont.preferredFont(forTextStyle: .caption1)]).width <= width
    }
}
