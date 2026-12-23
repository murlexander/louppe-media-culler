import Foundation

struct Trip: Identifiable, Hashable, Sendable {
    var photos: [Photo]
    /// Where most of the photos were taken, most first. Empty when none has a place.
    var places: [Coordinate]

    var id: String { photos[0].id }
    var start: Date { photos[0].date }
    var end: Date { photos[photos.count - 1].date }
}

/// Finds trips: runs of days spent away from home.
///
/// Home is wherever photos were taken on the most different days around that time, so a move to
/// another city does not turn the new home into one endless trip. With no places to go by, a run
/// of busy days counts instead.
struct TripFinder: Sendable {
    var calendar = Calendar.current
    var awayDistance = 60.0
    var fewestPhotos = 12
    /// Days without photos a trip may contain.
    var longestGap = 2
    /// Home needs photos on days at least this far apart; one trip alone in a library is not a home.
    var homeSpan = 30
    var homeWindow = 120

    private struct Day {
        var number: Int
        var photos: [Photo] = []
        var center: Coordinate?
    }

    func trips(in photos: [Photo]) -> [Trip] {
        let days = days(photos)
        guard !days.isEmpty else { return [] }
        var runs: [[Day]] = []
        var run: [Day] = []
        /// Days without any place, kept until the next day shows whether the trip went on.
        var undecided: [Day] = []

        func close() {
            if !run.isEmpty { runs.append(run) }
            run = []; undecided = []
        }

        let homes = homes(days)
        for (index, day) in days.enumerated() {
            if let last = (undecided.last ?? run.last), day.number - last.number > longestGap + 1 { close() }
            guard let center = day.center else {
                // A day with no places at all belongs to a trip only if it is in the middle of one.
                if !run.isEmpty { undecided.append(day) } else if homes[index] == nil { run.append(day) }
                continue
            }
            if let home = homes[index], center.distance(to: home) < awayDistance {
                close()
            } else {
                run += undecided; undecided = []
                run.append(day)
            }
        }
        close()

        return runs.compactMap { days in
            let photos = days.flatMap(\.photos)
            guard photos.count >= fewestPhotos else { return nil }
            return Trip(photos: photos, places: Self.places(photos))
        }
        .sorted { $0.start > $1.start }
    }

    private func days(_ photos: [Photo]) -> [Day] {
        var days: [Day] = []
        let reference = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 0))
        for photo in photos.sorted(by: { $0.date < $1.date }) {
            let number = calendar.dateComponents([.day], from: reference, to: calendar.startOfDay(for: photo.date)).day ?? 0
            if days.last?.number != number { days.append(Day(number: number)) }
            days[days.count - 1].photos.append(photo)
        }
        for index in days.indices { days[index].center = Self.places(days[index].photos).first }
        return days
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
                if let match = clusters.firstIndex(where: { $0.center.distance(to: center) < awayDistance }) {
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
                    .distance(to: coordinate) < 25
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
