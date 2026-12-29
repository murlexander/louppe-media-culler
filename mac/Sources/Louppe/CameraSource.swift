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
    /// Protected on the camera, or on a card with its lock on.
    var isLocked: Bool { get }
    /// Files in the same folder that macOS treats as part of this one, such as the RAW of a JPEG.
    var companions: [String] { get }
    /// Deletes it on the camera, for good. Only Clean Up asks for this, once a copy is in the Mac's Trash.
    func delete() throws
}

/// A camera on a cable.
@MainActor protocol CameraSource: AnyObject {
    /// Called once, when the camera is unplugged or switched off.
    var lost: (@MainActor () -> Void)? { get set }
    /// `found` counts the files while the camera lists them.
    func files(found: @escaping @MainActor (Int) -> Void) async throws -> [any CameraFile]
    /// Whether it lets the Mac delete a photo. Many cameras don't.
    var canDelete: Bool { get }
    func close()
}

enum CameraError: LocalizedError, Equatable {
    case disconnected
    case noAnswer
    case unopened(String)
    case refused(String)
    case undeleted(String, String)
    case incomplete
    case protected(String)
    case tied(String, String)
    case partnerGone(String)
    case changed(String)

    /// The camera is fine, and so are its other photos.
    var isAboutOnePhoto: Bool {
        switch self {
        case .protected, .tied: true
        default: false
        }
    }

    var errorDescription: String? {
        switch self {
        case .disconnected: L10n.text("The camera was disconnected or switched off.")
        case .noAnswer: L10n.text("The camera stopped answering. Switch it off and on, then try again.")
        case .unopened(let reason): L10n.text("Louppe couldn’t open the camera. Quit other apps that use it, or unplug it and try again. \(reason)")
        case .refused(let reason): L10n.text("The camera didn’t let Louppe read it. \(reason)")
        case .undeleted(let name, let reason): L10n.text("The camera didn’t let Louppe delete “\(name)”. A copy is in this Mac’s Trash. \(reason)")
        case .incomplete: L10n.text("The camera sent only part of a file.")
        case .protected(let name): L10n.text("“\(name)” is protected on the camera, or the card is locked. Remove the protection, connect the camera again, then try again.")
        case .changed(let name): L10n.text("“\(name)” on the camera is not the photo shown here. Use Rescan Folder, then try again.")
        case .tied(let name, let partner): L10n.text("“\(name)” shares its name with “\(partner)”, which Louppe can’t show or copy. Delete them in the camera.")
        case .partnerGone(let name): L10n.text("“\(name)” may be gone from the camera too. A copy is in this Mac’s Trash.")
        }
    }
}
