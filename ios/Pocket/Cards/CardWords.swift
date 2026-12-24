import Foundation

/// What the screens say about cards and imports.
enum CardWords {
    static func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }

    static func count(_ photos: Int, _ videos: Int = 0) -> String {
        let one = photos == 1 ? "1 photo" : "\(photos) photos", other = videos == 1 ? "1 video" : "\(videos) videos"
        return videos == 0 ? one : photos == 0 ? other : "\(one) and \(other)"
    }

    /// Under the name of a card on the Home screen.
    static func state(_ state: CardSession.State, photos: Int, videos: Int) -> String {
        switch state {
        case .waiting: "Opening"
        case .listing: photos + videos == 0 ? "Looking for photos" : "\(count(photos, videos)) so far"
        case .open: photos + videos == 0 ? "No photos or videos" : count(photos, videos)
        case .disconnected: "Disconnected"
        case .closed(let why): why
        }
    }

    static func length(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds.rounded()).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }

    struct Ending: Equatable { var title: String; var symbol: String; var details: String; var canGoOn: Bool }

    /// Every sentence is there only when it is true.
    static func ending(_ outcome: Importer.Outcome, device: String) -> Ending {
        let arrived = outcome.arrived, total = outcome.total, failed = outcome.failures.count
        let all = total == 1 ? "The photo is in your library." : "All \(total) are in your library."
        let some = arrived == 0 ? "Nothing was imported." : "\(arrived) of \(total) \(arrived == 1 ? "is" : "are") in your library."
        let open = total - arrived
        let rest = arrived == 0 ? "Your marks are kept." : open == 1 ? "The other one is still marked Yes." : "The other \(open) are still marked Yes."
        switch outcome.end {
        case .done where open == 0:
            return Ending(title: total == 1 ? "1 Imported" : "\(total) Imported", symbol: "checkmark.circle", details: all, canGoOn: false)
        case .done:
            return Ending(title: arrived == 0 ? "Not Imported" : "Partly Imported", symbol: "exclamationmark.triangle", details: "\(some) \(failed == 1 ? "1 file" : "\(failed) files") could not be imported.", canGoOn: true)
        case .stopped: return Ending(title: "Import Stopped", symbol: "stop.circle", details: "\(some) \(rest)", canGoOn: true)
        case .disconnected: return Ending(title: "\(outcome.card) Was Disconnected", symbol: "cable.connector.slash", details: "\(some) \(rest) Plug it in again to go on.", canGoOn: true)
        case .full: return Ending(title: "\(device) Is Full", symbol: "externaldrive.badge.exclamationmark", details: "\(some) \(rest) Free some space to go on.", canGoOn: true)
        case .refused(let why): return Ending(title: "Import Stopped", symbol: "exclamationmark.triangle", details: "\(why) \(some)", canGoOn: true)
        }
    }

    /// On the Home screen, after the app was closed in the middle of an import.
    static func interrupted(_ outcome: Importer.Outcome) -> String {
        outcome.arrived == 0
            ? "The import from \(outcome.card) was cut short before a photo arrived. Your marks are kept, so you can import again."
            : "The import from \(outcome.card) was cut short after \(outcome.arrived) of \(outcome.total). \(outcome.left == 1 ? "The other one is still marked Yes, and importing again brings only that one." : "The other \(outcome.left) are still marked Yes, and importing again brings only them.")"
    }
}
