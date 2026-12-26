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
    /// RAW and JPEG of a shot are counted as two photos.
    var isSeparate = false
    /// How many are read for grouping, where that is not every photo.
    var toGroup: Int?

    /// The same said ever shorter. The first that fits is shown.
    var wordings: [String] {
        guard filter.isOn else {
            if isListing { return [CardWords.state(.listing, photos: counts.photos, videos: counts.videos)] }
            let all = CardWords.count(counts.photos, counts.videos)
            if let grouped { return ["Grouping \(grouped) of \(toGroup ?? counts.total)"] }
            let tail = scenes.map { " in \($0) scenes" } ?? ""
            let apart = counts.allKinds.filter { $0.video == nil }
            if isSeparate, apart.count == 2, let still = apart.compactMap(\.still).first, apart.contains(where: \.hasRaw) {
                let photos = CardWords.count(counts.photos), videos = counts.videos == 0 ? "" : ", and \(CardWords.count(0, counts.videos))"
                return ["\(photos), RAW and \(still) separately\(videos)\(tail)", all + tail, all]
            }
            guard let kind = counts.onlyPhotoKind?.name(besidePairs: false), counts.photos > 0 else { return [all + tail, all] }
            let photos = CardWords.count(counts.photos), videos = counts.videos == 0 ? "" : CardWords.count(0, counts.videos)
            return ["\(photos), \(kind)\(videos.isEmpty ? "" : ", and \(videos)")\(tail.isEmpty || !videos.isEmpty ? "" : ",")\(tail)",
                    "\(counts.photos) \(kind)\(videos.isEmpty ? "" : " and \(videos)")\(tail)",
                    "\(counts.photos) \(kind)\(videos.isEmpty ? "" : " and \(videos)")", all]
        }
        let going = isListing ? ", still reading" : grouped != nil ? ", grouping" : ""
        switch (filter.what, filter.mark) {
        case (.hidden, nil): return [(counts.matching == 1 ? "1 hidden picture" : "\(counts.matching) hidden pictures") + going]
        case (.everything, nil):
            let all = CardWords.count(counts.matching)
            return ["\(all), \(counts.hiddenCount) of them usually hidden\(going)", "\(all), \(counts.hiddenCount) usually hidden\(going)", all + going]
        default:
            let whole = filter.what == .hidden ? counts.hiddenCount : filter.what == .everything ? counts.total + counts.hiddenCount : counts.total
            let name = filter.name(besidePairs: counts.hasPairs)
            return ["\(name), \(counts.matching) of \(whole)\(going)", "\(name), \(counts.matching)\(going)"]
        }
    }

    /// The bar gives this line what its buttons leave, and cuts off the end of a longer one.
    func text(width: CGFloat) -> String {
        let font = UIFont.preferredFont(forTextStyle: .caption1)
        return wordings.first { ($0 as NSString).size(withAttributes: [.font: font]).width <= width } ?? wordings.last!
    }
}
