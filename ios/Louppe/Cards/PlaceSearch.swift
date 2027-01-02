import AVFoundation
import CoreLocation
import ImageIO
import Observation
import Photos

/// Looks for the places of shots that have none of their own, among the photos and videos he took around the same
/// time. All of it happens on the device. An import never waits long for it and never fails because of it.
@MainActor @Observable final class PlaceSearch {
    struct Found: Sendable {
        /// By the names of the shots.
        var places: [String: PlaceGuess.Place] = [:]
        /// What the sheet calls those places.
        var towns: [String: String] = [:]
    }

    private(set) var found = Found()
    @ObservationIgnored private var isLooking = false
    @ObservationIgnored private var number = 0

    /// The rule looks at all shots of the card, because together they tell what its clock shows. It goes on when the
    /// sheet closes, because an import may have begun that waits for it.
    func look(for session: CardSession, in model: LouppeModel) {
        number += 1
        isLooking = true
        // The date of a file alone proves nothing: a computer may have written it.
        let shots = session.shots.values.filter { $0.hasOwnDate && !$0.isUnread && $0.photo.date != .distantPast }
            .map { PlaceGuess.Shot(id: $0.id, date: $0.photo.date, zone: $0.photo.zone, coordinate: $0.photo.coordinate, camera: String($0.shown.base.prefix { !$0.isNumber })) }
        Task { [number] in
            let found = await find(shots, model, number)
            guard number == self.number else { return }
            (self.found, isLooking) = (found, false)
        }
    }

    /// For an import that begins before the search has ended.
    func places(within time: Duration) async -> [String: PlaceGuess.Place] {
        let end = ContinuousClock.now + time
        while isLooking, !Task.isCancelled, .now < end { try? await Task.sleep(for: .milliseconds(20)) }
        return isLooking ? [:] : found.places
    }

    private func find(_ shots: [PlaceGuess.Shot], _ model: LouppeModel, _ number: Int) async -> Found {
        func mayRead() -> Bool { model.access == .full || model.access == .limited }
        guard shots.contains(where: { $0.coordinate == nil }), mayRead() else { return Found() }
        // Home opens before the older photos have been read. Without access they never are.
        while !model.isWhole, number == self.number, mayRead() { try? await Task.sleep(for: .milliseconds(50)) }
        guard mayRead() else { return Found() }
        let photos = model.photos
        // Asked for after the photos, so that it knows every one of them that an import has just brought.
        guard let earlier = model.cards.importer.earlierPlaces else { return Found() }
        await Foreground.shared.waitForUse()
        return await Self.guess(shots, photos, earlier)
    }

    @concurrent private static func guess(_ shots: [PlaceGuess.Shot], _ photos: [Photo], _ earlier: Importer.EarlierPlaces) async -> Found {
        let doubtful = earlier.doubtful.union(GuessMark.guessed(around: shots.map(\.date))), names = PlaceNames.bundled
        let known = photos.compactMap { photo in photo.isScreenshot || doubtful.contains(photo.id) ? nil : photo.coordinate.map { PlaceGuess.Known(date: photo.date, coordinate: $0) } }
        var found = Found(), towns: [Coordinate: String?] = [:]
        if !known.isEmpty { found.places = PlaceGuess(known: known, names: names, device: .current).places(for: shots) }
        // Neither Photos nor the journal takes a place that is none, and the photo would stay behind with it.
        found.places = found.places.filter { $0.value.accuracy.isFinite && CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: $0.value.coordinate.latitude, longitude: $0.value.coordinate.longitude)) }
            .mapValues { PlaceGuess.Place(coordinate: $0.coordinate, accuracy: GuessMark.rounded($0.accuracy)) }
        // The other file of a shot, and the rest of an import that broke off, get what was given out before.
        let wanted = Set(shots.lazy.filter { $0.coordinate == nil }.map(\.id))
        found.places.merge(earlier.given.filter { wanted.contains($0.key) }) { $1 }
        for (id, place) in found.places {
            if towns[place.coordinate] == nil { towns[place.coordinate] = .some(names.nearest(to: place.coordinate)?.name) }
            found.towns[id] = towns[place.coordinate]!
        }
        return found
    }
}

/// How a guess is known in Photos. The journal is on one device, and iCloud brings what was imported on another.
/// Its radius is rounded up to whole hundreds of metres. A phone says how exact its place is to a part of a metre.
enum GuessMark {
    static func rounded(_ accuracy: Double) -> Double { max(1, (accuracy / 100).rounded(.up)) * 100 }

    static func isOn(_ accuracy: Double) -> Bool { accuracy > 99 && abs(accuracy - rounded(accuracy - 1)) < 0.01 }

    /// The guessed ones among the photos of these days and those beside them, which are all that a guess is made of.
    static func guessed(around moments: [Date]) -> Set<String> {
        let margin = 4.0 * 86400
        var spans: [ClosedRange<Date>] = []
        for moment in moments.sorted() {
            let start = moment.addingTimeInterval(-margin), end = moment.addingTimeInterval(margin)
            if let last = spans.last, last.upperBound >= start { spans[spans.count - 1] = last.lowerBound...end } else { spans.append(start...end) }
        }
        var found: Set<String> = []
        for span in spans {
            let options = PHFetchOptions()
            options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate <= %@", span.lowerBound as NSDate, span.upperBound as NSDate)
            PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, _ in if let place = asset.location, isOn(place.horizontalAccuracy) { found.insert(asset.localIdentifier) } }
        }
        return found
    }
}

/// Whether files say themselves where they were taken.
enum OwnPlace {
    /// Whether one of these copies says itself where it was taken. The list of a card is read from the start of one
    /// file of each shot, which does not tell that of every video and RAW.
    @concurrent static func isIn(_ files: [ImportedFile]) async -> Bool {
        for file in files {
            if file.file.kind == .video {
                let facts = (try? await AVURLAsset(url: file.place).load(.metadata)) ?? []
                if facts.contains(where: { $0.commonKey == .commonKeyLocation || $0.identifier == .quickTimeMetadataLocationISO6709 || $0.identifier == .quickTimeUserDataLocationISO6709 }) { return true }
            } else if let source = CGImageSourceCreateWithURL(file.place as CFURL, nil), let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      let place = all[kCGImagePropertyGPSDictionary] as? [CFString: Any], place[kCGImagePropertyGPSLatitude] != nil { return true }
        }
        return false
    }
}
