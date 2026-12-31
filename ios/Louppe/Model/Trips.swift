import Foundation

struct Trip: Identifiable, Hashable, Sendable {
    var photos: [Photo]
    /// Where most of the photos were taken, most first. Empty when none has a place.
    var places: [Coordinate]

    var id: String { photos[0].id }
    var start: Date { photos[0].date }
    var end: Date { photos[photos.count - 1].date }
}

/// Finds trips: runs of days spent away from home, and runs of busy days whose photos have no place.
///
/// Home is wherever photos were taken on the most different days around that time, so a move to
/// another city does not turn the new home into one endless trip. Days without places are judged
/// against his usual number of photos a day.
struct TripFinder: Sendable {
    var calendar = Calendar.current
    var awayDistance = 60.0
    var fewestPhotos = 12
    /// Days without photos a trip may contain.
    var longestGap = 2
    /// Home needs photos on days at least this far apart; one trip alone in a library is not a home.
    var homeSpan = 30
    var homeWindow = 120
    /// A day without places is busy from this many photos, or from three times his usual day.
    var fewestOnBusyDay = 4
    /// Quiet days without places that may follow or lead a trip.
    var quietDays = 2

    /// A day, or the part of a travel day before or after the journey.
    private struct Part {
        enum Kind { case home, away, busy, quiet }
        var number: Int
        var kind: Kind
        var photos: [Photo]
    }

    private struct Day {
        var number: Int
        var photos: [Photo] = []
        var center: Coordinate?
        /// Taken together: a burst counts as one photo.
        var count = 0
    }

    /// A list that is not whole lacks the older photos and begins with a whole day. Of its trips, only those are
    /// given that are the same in the whole one: home and his usual day are known a window later, and from the
    /// next day at home or long pause on, nothing older can belong to a trip.
    func trips(in photos: [Photo], isWhole: Bool = true) -> [Trip] {
        let days = days(photos)
        guard !days.isEmpty else { return [] }
        var trips: [Trip] = []
        let known = days[0].number + homeWindow
        var isSure = isWhole, previous = days[0].number
        /// Days that make the trip what it is, and quiet days since, which count only near one of those.
        var run: [Part] = [], quiet: [Part] = []

        func close() {
            let near = quiet.prefix { $0.number - (run.last?.number ?? .min / 2) <= quietDays }
            let photos = (run + near).flatMap(\.photos)
            if isSure, !run.isEmpty, Self.count(photos) >= fewestPhotos { trips.append(Trip(photos: photos, places: Self.places(photos))) }
            run = []; quiet = []
        }

        for part in parts(days) {
            if let last = (quiet.last ?? run.last), part.number - last.number > longestGap + 1 { close() }
            if part.number >= known, part.number - previous > longestGap + 1 { isSure = true }
            previous = part.number
            switch part.kind {
            case .home:
                close()
                if part.number >= known { isSure = true }
            case .quiet: quiet.append(part)
            case .away, .busy:
                run += run.isEmpty ? quiet.filter { part.number - $0.number <= quietDays } : quiet
                quiet = []
                run.append(part)
            }
        }
        close()
        return trips.sorted { $0.start > $1.start }
    }

    // MARK: Days

    private static func count(_ photos: [Photo]) -> Int {
        photos.count { $0.burst == nil } + Set(photos.compactMap(\.burst)).count
    }

    private func days(_ photos: [Photo]) -> [Day] {
        var days: [Day] = []
        let reference = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 0))
        // The calendar is asked once a day and not once a photo.
        var today: DateInterval?
        for photo in photos.sorted(by: { $0.date < $1.date }) {
            if let today, photo.date >= today.start, photo.date < today.end { days[days.count - 1].photos.append(photo); continue }
            let day = calendar.dateInterval(of: .day, for: photo.date) ?? DateInterval(start: calendar.startOfDay(for: photo.date), duration: 86400)
            today = day
            // Midnights are whole days apart, but for an hour when the clocks change. The calendar takes far longer to count them.
            let number = Int((day.start.timeIntervalSince(reference) / 86400).rounded())
            if days.last?.number != number { days.append(Day(number: number)) }
            days[days.count - 1].photos.append(photo)
        }
        for index in days.indices {
            days[index].center = Self.places(days[index].photos).first
            days[index].count = Self.count(days[index].photos)
        }
        return days
    }

    private func parts(_ days: [Day]) -> [Part] {
        let homes = homes(days), usual = usual(days)
        return days.indices.flatMap { index -> [Part] in
            let day = days[index]
            guard day.center != nil else {
                let isBusy = day.count >= max(fewestOnBusyDay, usual[index] * 3)
                return [Part(number: day.number, kind: isBusy ? .busy : .quiet, photos: day.photos)]
            }
            guard let home = homes[index] else { return [Part(number: day.number, kind: .away, photos: day.photos)] }
            // A photo without a place was taken where the nearest one in time was.
            let placed = day.photos.compactMap { photo in photo.coordinate.map { (photo.date, !$0.isWithin(awayDistance, of: home)) } }
            var next = 0
            var parts: [Part] = []
            for photo in day.photos {
                while next + 1 < placed.count, abs(placed[next + 1].0.timeIntervalSince(photo.date)) <= abs(placed[next].0.timeIntervalSince(photo.date)) { next += 1 }
                let kind: Part.Kind = placed[next].1 ? .away : .home
                if parts.last?.kind != kind { parts.append(Part(number: day.number, kind: kind, photos: [])) }
                parts[parts.count - 1].photos.append(photo)
            }
            // A few photos "at home" between others far away are wrong places, not a visit.
            if parts.count > 2, parts.first?.kind == .away, parts.last?.kind == .away { return [Part(number: day.number, kind: .away, photos: day.photos)] }
            return parts
        }
    }

    /// Photos on his usual day around each day: the middle one of all days, empty ones too.
    private func usual(_ days: [Day]) -> [Int] {
        var lower = 0, upper = 0
        var counts: [Int: Int] = [:]
        return days.indices.map { index in
            while upper < days.count, days[upper].number <= days[index].number + homeWindow { counts[days[upper].count, default: 0] += 1; upper += 1 }
            while days[lower].number < days[index].number - homeWindow { counts[days[lower].count]! -= 1; lower += 1 }
            let first = max(days[0].number, days[index].number - homeWindow), last = min(days[days.count - 1].number, days[index].number + homeWindow)
            // In a library of a few days there is no usual day yet.
            let span = max(2 * homeSpan, last - first + 1)
            var left = span / 2 - (span - (upper - lower))
            guard left >= 0 else { return 0 }
            for count in counts.keys.sorted() {
                left -= counts[count]!
                if left < 0 { return count }
            }
            return 0
        }
    }

    /// Home as seen from each day.
    private func homes(_ days: [Day]) -> [Coordinate?] {
        var lower = 0, upper = 0
        return days.indices.map { index in
            while days[lower].number < days[index].number - homeWindow { lower += 1 }
            while upper < days.count, days[upper].number <= days[index].number + homeWindow { upper += 1 }
            var clusters: [(center: Coordinate, days: Int, first: Int, last: Int)] = []
            for day in days[lower..<upper] {
                guard let center = day.center else { continue }
                if let match = clusters.firstIndex(where: { $0.center.isWithin(awayDistance, of: center) }) {
                    clusters[match].days += 1
                    clusters[match].last = day.number
                } else {
                    clusters.append((center, 1, day.number, day.number))
                }
            }
            return clusters.filter { $0.last - $0.first >= homeSpan }.max { $0.days < $1.days }?.center
        }
    }

    /// Centres of the areas about 25 km across that hold the photos, fullest first. An area with
    /// under a quarter of the fullest one's photos was a stop on the way and is left out.
    static func places(_ photos: [Photo]) -> [Coordinate] {
        var clusters: [(sum: Coordinate, count: Int)] = []
        for coordinate in photos.compactMap(\.coordinate) {
            if let match = clusters.firstIndex(where: { cluster in
                Coordinate(latitude: cluster.sum.latitude / Double(cluster.count), longitude: cluster.sum.longitude / Double(cluster.count))
                    .isWithin(25, of: coordinate)
            }) {
                clusters[match].sum.latitude += coordinate.latitude
                clusters[match].sum.longitude += coordinate.longitude
                clusters[match].count += 1
            } else {
                clusters.append((coordinate, 1))
            }
        }
        let most = clusters.map(\.count).max() ?? 0
        return clusters.filter { $0.count * 4 >= most }.sorted { $0.count > $1.count }.map {
            Coordinate(latitude: $0.sum.latitude / Double($0.count), longitude: $0.sum.longitude / Double($0.count))
        }
    }
}
