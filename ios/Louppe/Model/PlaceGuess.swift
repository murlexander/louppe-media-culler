import Foundation

/// Where photos without a place were taken, going by the photos and videos in the library from around the same time.
///
/// Two things are uncertain. One is where he was between two of those photos. Every answer therefore has a radius
/// that grows with the time to the nearest one, and quickly once he was on the way. The other is the camera’s
/// clock: it may show the time of the place or that of home, with or without summer time, and name the wrong zone. Every clock it can have
/// shown is tried, and the radius covers all the answers. Where that takes more than a town, there is none.
struct PlaceGuess: Sendable {
    /// A photo or video in the library with a place.
    struct Known: Sendable { let date: Date; let coordinate: Coordinate }

    /// A photo or video on the card, exactly as `Photo` holds it.
    struct Shot: Sendable {
        let id: String
        /// Without a `zone` it was read in the device’s present zone.
        let date: Date
        /// As written in the file, nil if it says none.
        let zone: TimeZone?
        /// Its own place, if its file has one.
        var coordinate: Coordinate? = nil
        /// Tells the cameras of a card apart. Two of them may have two clocks.
        var camera = ""
    }

    /// `accuracy` is a radius in metres. From about 1,000 on it means the town, and then a photo was taken at the coordinate.
    struct Place: Sendable, Equatable { let coordinate: Coordinate; let accuracy: Double }

    // MARK: Limits

    // Kilometres and hours, chosen with simulated trips: a limit went as far as fewer than one shot in 200 landed
    // more than 5 km off. Programs that go by a GPS track fill gaps of half an hour. A phone’s photos lie further
    // apart, so here the radius grows instead.

    /// More than this is no answer. With 6, half as many again were more than 5 km off.
    private static let widest = 5.0
    /// What a phone’s own place and a camera’s clock that is a minute off come to.
    private static let error = 0.065
    /// How fast he gets away from a photo on foot, with the stops people make.
    private static let walk = 2.0
    /// How far he gets when the photos before and after, at most `pause` hours apart, are from one town.
    private static let stay = 2.0, pause = 6.0
    /// How fast when they are from two places: he may have left right after the first.
    private static let ride = 60.0
    /// How fast when there is no photo on the other side, as on the evening of the import.
    private static let alone = 5.0
    /// One photo alone proves nothing, it may be from a friend. Another one has to be near it within so many hours.
    private static let backed = 6.0, town = 10.0
    /// People don’t photograph in their sleep: a clock that puts this part of the shots there is wrong, if one
    /// that is far from it puts almost none there.
    private static let asleep = 0.25, awake = 0.03

    // MARK: Evidence

    private struct Fix { let time: Double; let coordinate: Coordinate }

    /// In kilometres.
    private struct Spot { let coordinate: Coordinate; let radius: Double }

    /// The first of them after that time.
    private static func index(after time: Double, in fixes: [Fix]) -> Int {
        var low = 0, high = fixes.count
        while low < high {
            let middle = (low + high) / 2
            if fixes[middle].time <= time { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// Photos that one person can have taken. A library also holds those of others, and nobody is in two towns at once.
    private struct Track {
        private(set) var fixes: [Fix] = []
        /// How many ten minutes with photos there were up to each one, so that a burst counts once.
        private var moments: [Int] = []
        var start: Double { fixes[0].time }
        var last: Fix { fixes[fixes.count - 1] }
        var length: Int { moments[moments.count - 1] }

        mutating func append(_ fix: Fix) {
            let isNew = fixes.last.map { Int($0.time / 600) != Int(fix.time / 600) } ?? true
            moments.append((moments.last ?? 0) + (isNew ? 1 : 0))
            fixes.append(fix)
        }

        func moments(from start: Double, to end: Double) -> Int {
            let first = index(after: start, in: fixes), last = index(after: end, in: fixes)
            return first < last ? moments[last - 1] - moments[first] + 1 : 0
        }

        private func isBacked(_ fix: Fix, at time: Double) -> Bool {
            fixes[index(after: time - backed * 3600, in: fixes)..<index(after: time + backed * 3600, in: fixes)]
                .contains { abs($0.time - fix.time) > 600 && $0.coordinate.isWithin(town, of: fix.coordinate) }
        }

        /// Where he can have been then: in one of these circles, or on the way between them.
        func spots(at time: Double) -> [Spot]? {
            let next = index(after: time, in: fixes)
            let before = next > 0 ? fixes[next - 1] : nil, after = next < fixes.count ? fixes[next] : nil
            guard let nearest = [before, after].compactMap(\.self).min(by: { abs($0.time - time) < abs($1.time - time) }) else { return nil }
            let hours = abs(nearest.time - time) / 3600
            guard hours < 24, isBacked(nearest, at: time) else { return nil }
            guard let before, let after else { return [Spot(coordinate: nearest.coordinate, radius: error + alone * hours)] }
            let apart = before.coordinate.distance(to: after.coordinate), gap = after.time - before.time
            let around = error + (gap < pause * 3600 ? min(stay, walk * hours) : walk * hours)
            // Only between two photos of one spot is the way a straight line, and not across a lake.
            if apart < 0.5, gap > 0, abs(before.coordinate.longitude - after.coordinate.longitude) < 180 {
                let part = (time - before.time) / gap
                return [Spot(coordinate: Coordinate(latitude: before.coordinate.latitude + part * (after.coordinate.latitude - before.coordinate.latitude),
                                                    longitude: before.coordinate.longitude + part * (after.coordinate.longitude - before.coordinate.longitude)), radius: around)]
            }
            if ride * hours < apart * 0.7 { return [Spot(coordinate: nearest.coordinate, radius: around + ride * hours)] }
            return [Spot(coordinate: before.coordinate, radius: around), Spot(coordinate: after.coordinate, radius: around)]
        }
    }

    private let names: PlaceNames
    private let device: TimeZone
    private let now: Date
    /// All of them, by time, and the same ones by who can have taken them.
    private let fixes: [Fix]
    private let tracks: [Track]

    init(known: [Known], names: PlaceNames, device: TimeZone, now: Date = .now) {
        (self.names, self.device, self.now) = (names, device, now)
        fixes = known.map { Fix(time: $0.date.timeIntervalSince1970, coordinate: $0.coordinate) }.sorted { $0.time < $1.time }
        tracks = Self.tracks(fixes)
    }

    private static func tracks(_ fixes: [Fix]) -> [Track] {
        var tracks: [Track] = [], recent: [Int] = []
        for fix in fixes {
            recent.removeAll { fix.time - tracks[$0].last.time > 36 * 3600 }
            var best: (index: Int, distance: Double)?
            for index in recent {
                let last = tracks[index].last, distance = last.coordinate.distance(to: fix.coordinate)
                // By car or train at first, and by plane from half an hour on.
                let needed = distance < 1 ? 0 : distance < 100 ? distance / 200 : 0.5 + (distance - 100) / 900
                if needed * 3600 <= fix.time - last.time, distance < best?.distance ?? .infinity { best = (index, distance) }
            }
            // After days without photos he can be anywhere, and whoever has the most goes on.
            var index = best?.index ?? (recent.isEmpty ? tracks.indices.max { tracks[$0].length < tracks[$1].length } : nil)
            if index == nil { tracks.append(Track()); index = tracks.count - 1 }
            tracks[index!].append(fix)
            if !recent.contains(index!) { recent.append(index!) }
        }
        return tracks
    }

    /// Where he can have been at a true moment. If two people took photos then, only one with far more of them on
    /// that day and in all counts alone. Otherwise he can have been with either.
    private func spots(at time: Double) -> [Spot]? {
        var found: [(track: Int, count: Int)] = []
        for index in tracks.indices where tracks[index].start < time + 43200 && tracks[index].last.time > time - 43200 {
            let count = tracks[index].moments(from: time - 21600, to: time + 21600)
            if count > 0 { found.append((index, count)) }
        }
        found.sort { $0.count > $1.count }
        if found.count > 1, found[0].count >= 3 * found[1].count, tracks[found[0].track].length > 3 * tracks[found[1].track].length { found = [found[0]] }
        var spots: [Spot] = []
        for one in found {
            guard let more = tracks[one.track].spots(at: time) else { return nil }
            spots += more
        }
        return spots.isEmpty ? nil : spots
    }

    /// The smallest circle that covers them all, around a place where a photo was really taken.
    private func common(_ spots: [Spot], around times: [Double]) -> Spot? {
        guard spots.allSatisfy({ $0.radius <= Self.widest }) else { return nil }
        guard spots.count > 1 else { return spots.first }
        var best: Spot?
        func test(_ centre: Coordinate) {
            var radius = 0.0
            for spot in spots {
                radius = max(radius, spot.coordinate.distance(to: centre) + spot.radius)
                if radius > Self.widest || radius >= best?.radius ?? .infinity { return }
            }
            best = Spot(coordinate: centre, radius: radius)
        }
        for spot in spots { test(spot.coordinate) }
        // A photo from the middle of the town covers it better than those at its edges.
        for time in times {
            let near = Self.index(after: time - Self.pause * 3600, in: fixes)..<Self.index(after: time + Self.pause * 3600, in: fixes)
            for index in stride(from: near.lowerBound, to: near.upperBound, by: max(1, near.count / 24)) { test(fixes[index].coordinate) }
        }
        return best
    }

    // MARK: Clocks

    /// What was looked up once.
    private struct Clocks {
        struct Cell: Hashable { let latitude, longitude: Int }
        var zones: [Cell: TimeZone?] = [:]
        var homes: [Int: TimeZone?] = [:]
        var offsets: [Quarter: Set<Double>] = [:]
        struct Quarter: Hashable { let number: Int, written: Int? }
    }

    private func zone(at place: Coordinate, _ clocks: inout Clocks) -> TimeZone? {
        let cell = Clocks.Cell(latitude: Int((place.latitude * 2).rounded()), longitude: Int((place.longitude * 2).rounded()))
        if let zone = clocks.zones[cell] { return zone }
        let zone = names.nearest(to: place).flatMap { TimeZone(identifier: $0.zone) }
        clocks.zones[cell] = .some(zone)
        return zone
    }

    /// The zone where he took photos on the most days in the months around that time.
    private func home(_ time: Double, _ clocks: inout Clocks) -> TimeZone? {
        let month = Int(time / 2_592_000)
        if let zone = clocks.homes[month] { return zone }
        var days: [Clocks.Cell: (count: Int, last: Int, place: Coordinate)] = [:]
        for fix in fixes[Self.index(after: time - 120 * 86400, in: fixes)..<Self.index(after: time + 120 * 86400, in: fixes)] {
            let day = Int(fix.time / 86400), cell = Clocks.Cell(latitude: Int(fix.coordinate.latitude.rounded()), longitude: Int(fix.coordinate.longitude.rounded()))
            if days[cell]?.last != day { days[cell] = ((days[cell]?.count ?? 0) + 1, day, fix.coordinate) }
        }
        let zone = days.values.max { ($0.count, $0.last) < ($1.count, $1.last) }.flatMap { self.zone(at: $0.place, &clocks) }
        clocks.homes[month] = .some(zone)
        return zone
    }

    /// By how many seconds a camera can have been ahead of UTC in these six hours of its clock: as in every place
    /// of the last three days and the next, at home, or where the device is now. In each of them with summer time
    /// and without, because many cameras are never changed. If the file names a zone, that is one answer. The
    /// others are the places, because abroad people set the time and forget the zone.
    private func offsets(_ quarter: Int, written: Int?, _ clocks: inout Clocks) -> Set<Double> {
        let key = Clocks.Quarter(number: quarter, written: written)
        if let known = clocks.offsets[key] { return known }
        let start = Double(quarter) * 21600
        var zones: Set<TimeZone> = [], last: Coordinate?
        for fix in fixes[Self.index(after: start - 3 * 86400, in: fixes)..<Self.index(after: start + 72000, in: fixes)] where last.map({ !$0.isWithin(20, of: fix.coordinate) }) ?? true {
            last = fix.coordinate
            if let zone = zone(at: fix.coordinate, &clocks) { zones.insert(zone) }
        }
        if written == nil { zones.formUnion([device, home(start, &clocks)].compactMap(\.self)) }
        let seasons = (written == nil ? [0, 91, 182, 273] : [0]).map { Date(timeIntervalSince1970: start + $0 * 86400) }
        let offsets = Set(zones.flatMap { zone in seasons.map { Double(zone.secondsFromGMT(for: $0)) } } + [written].compactMap { $0.map(Double.init) })
        clocks.offsets[key] = offsets
        return offsets
    }

    /// A moment on a camera’s clock, in seconds as if it were UTC, and the place if the file has one.
    private typealias Moment = (wall: Double, place: Coordinate?)

    /// The clocks that a camera can’t have shown on a day, by all it took from the day before to the day after:
    /// those that have him take photos in his sleep, or elsewhere than the camera’s own GPS says, while another
    /// clock fits.
    private func impossible(on day: Int, written: Int?, _ shots: [Int: [Moment]], _ clocks: inout Clocks) -> Set<Double> {
        var moments: [Int: Coordinate?] = [:]
        for shot in (day - 1...day + 1).flatMap({ shots[$0] ?? [] }) {
            let moment = Int(shot.wall / 600)
            if moments[moment] == nil || shot.place != nil { moments[moment] = .some(shot.place) }
        }
        // Photos at nine hours of the clock leave room for one night only, those of a party for any.
        let isLong = Set(moments.keys.map { $0 / 6 % 24 }).count >= 9
        var counts: [Double: (asleep: Double, right: Int, wrong: Int)] = [:]
        for offset in (day * 4 - 4..<day * 4 + 8).reduce(into: Set(), { $0.formUnion(offsets($1, written: written, &clocks)) }) {
            var count = (asleep: 0.0, right: 0, wrong: 0)
            for (moment, place) in moments {
                let time = Double(moment) * 600 + 300 - offset
                if isLong, isAsleep(at: time, &clocks) { count.asleep += 1 / Double(moments.count) }
                if let place, let spots = spots(at: time) {
                    if spots.contains(where: { $0.coordinate.distance(to: place) < $0.radius + 1 }) { count.right += 1 } else if spots.count == 1, spots[0].radius < Self.widest { count.wrong += 1 }
                }
            }
            counts[offset] = count
        }
        return Set(counts.filter { offset, count in
            count.wrong > 1 && count.right == 0 && counts.values.contains { $0.right > 1 && $0.wrong == 0 }
                || count.asleep >= Self.asleep && counts.contains { abs($0.key - offset) >= 4 * 3600 && $0.value.asleep <= Self.awake }
        }.keys)
    }

    /// In the small hours, and in a long pause between two photos in the library.
    private func isAsleep(at time: Double, _ clocks: inout Clocks) -> Bool {
        let next = Self.index(after: time, in: fixes)
        guard next > 0, next < fixes.count, fixes[next].time - fixes[next - 1].time > 5 * 3600, let zone = zone(at: fixes[next - 1].coordinate, &clocks) else { return false }
        return 3600..<21600 ~= (Int(time) + zone.secondsFromGMT(for: Date(timeIntervalSince1970: time))) % 86400
    }

    /// Days on a clock that began anew. A camera whose battery was empty goes on from 1 January of an old year, and
    /// that year has photos in the library too. So photos that begin there after a week without any are left out.
    private func reset(_ days: some Sequence<Int>) -> Set<Int> {
        var calendar = Calendar(identifier: .gregorian)
        let year = calendar.component(.year, from: now)
        calendar.timeZone = .gmt
        var reset: Set<Int> = [], last = Int.min / 2, isReset = false
        for day in days.sorted() {
            if day - last > 7 {
                let start = calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(day) * 86400))
                isReset = start.month == 1 && start.day! <= 3 && start.year! < year
            }
            if isReset { reset.insert(day) }
            last = day
        }
        return reset
    }

    // MARK: Guessing

    /// Only shots without a place of their own get one, and only where the evidence is clear.
    func places(for shots: [Shot]) -> [String: Place] {
        guard !fixes.isEmpty else { return [:] }
        /// By the zone it writes too, because each has a clock of its own.
        struct Camera: Hashable { let name: String, written: Int? }
        var days: [Camera: [Int: [Moment]]] = [:]
        let taken = shots.map { shot in
            let written = shot.zone?.secondsFromGMT(for: shot.date)
            return (camera: Camera(name: shot.camera, written: written), wall: shot.date.timeIntervalSince1970 + Double(written ?? device.secondsFromGMT(for: shot.date)))
        }
        for (shot, (camera, wall)) in zip(shots, taken) { days[camera, default: [:]][Int(wall / 86400), default: []].append((wall, shot.coordinate)) }

        let resets = days.mapValues { reset($0.keys) }
        var clocks = Clocks(), impossible: [Camera: [Int: Set<Double>]] = [:], places: [String: Place] = [:]
        for (shot, (camera, wall)) in zip(shots, taken) where shot.coordinate == nil {
            let day = Int(wall / 86400)
            if resets[camera]!.contains(day) { continue }
            if impossible[camera]?[day] == nil { impossible[camera, default: [:]][day] = self.impossible(on: day, written: camera.written, days[camera]!, &clocks) }
            let times = offsets(Int(wall / 21600), written: camera.written, &clocks).subtracting(impossible[camera]![day]!).sorted().map { wall - $0 }
            var all: [Spot] = []
            guard !times.isEmpty, times.allSatisfy({ time in spots(at: time).map { all += $0 } != nil }), let spot = common(all, around: times) else { continue }
            places[shot.id] = Place(coordinate: spot.coordinate, accuracy: spot.radius * 1000)
        }
        return places
    }
}
