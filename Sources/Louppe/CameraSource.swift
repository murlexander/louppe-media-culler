import Darwin
import Foundation

/// One photo or video as a connected camera lists it.
protocol CameraFile: Sendable {
    /// The card it is on, for cameras with two.
    var storage: String { get }
    /// The camera's folder, such as "102_FUJI". Empty at the top of the card.
    var folder: String { get }
    var name: String { get }
    var size: Int64 { get }
    var modified: Date? { get }
    /// Reads part of the file and waits for it. May answer with fewer bytes. An empty answer before the end is an error.
    func read(at offset: Int64, count: Int) throws -> Data
    /// Fetches the whole file into a new one at `url`, for cameras that can't read a part.
    func download(to url: URL) throws
}

/// A camera on a cable. It is only ever read: nothing here can delete, rename or send a file.
@MainActor protocol CameraSource: AnyObject {
    /// Called once, when the camera is unplugged or switched off.
    var lost: (@MainActor () -> Void)? { get set }
    /// `found` counts the files while the camera lists them.
    func files(found: @escaping @MainActor (Int) -> Void) async throws -> [any CameraFile]
    func close()
}

enum CameraError: LocalizedError, Equatable {
    case disconnected
    case noAnswer
    case unopened(String)
    case refused(String)
    case incomplete

    var errorDescription: String? {
        switch self {
        case .disconnected: L10n.text("The camera was disconnected or switched off.")
        case .noAnswer: L10n.text("The camera stopped answering. Switch it off and on, then try again.")
        case .unopened(let reason): L10n.text("Louppe couldn’t open the camera. Quit other apps that use it, or unplug it and try again. \(reason)")
        case .refused(let reason): L10n.text("The camera didn’t let Louppe read it. \(reason)")
        case .incomplete: L10n.text("The camera sent only part of a file.")
        }
    }
}
