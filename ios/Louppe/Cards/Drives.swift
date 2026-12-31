import AVFoundation
import Observation

/// A drive or card reader on the USB port, as iOS names it. This says only that it is there. The way to its files
/// is a folder on it that he chooses once.
struct Drive: Identifiable, Equatable, Sendable { let id, name: String }

/// The drives that are plugged in and not open yet, and the folder last chosen on each.
///
/// `ICDeviceBrowser` leaves out many drives that Files shows. AVFoundation lists them, for apps that record to one.
/// It could also hand out places for new files, which would need his permission and make folders on the drive,
/// so it is asked for names alone.
@MainActor @Observable final class Drives {
    private(set) var all: [Drive] = []
    /// Told of a drive that was plugged in, and then of the folder he chose on it before, if that can still be read.
    @ObservationIgnored var arrived: (Drive, URL?) -> Void = { _, _ in }
    @ObservationIgnored private var watch: NSKeyValueObservation?
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "folders on drives"
    private static let most = 20

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["POCKET_DRIVE"] { return pretend(URL(fileURLWithPath: path)) }
        #endif
        guard AVExternalStorageDeviceDiscoverySession.isSupported, let session = AVExternalStorageDeviceDiscoverySession.shared else { return CardLog.shared.write("drives: not told by this device") }
        watch = session.observe(\.externalStorageDevices, options: .initial) { [weak self] session, _ in
            let now = session.externalStorageDevices.filter(\.isConnected).map { device in
                let name = device.displayName ?? "Drive"
                return Drive(id: device.uuid?.uuidString.uppercased() ?? name, name: name)
            }
            CardLog.shared.write("drives: \(now.isEmpty ? "none" : now.map { "“\($0.name)” \($0.id)" }.joined(separator: ", ")), permission \(AVExternalStorageDevice.authorizationStatus.rawValue)")
            Task { @MainActor in self?.take(now) }
        }
    }

    private func take(_ now: [Drive]) {
        let new = now.filter { !all.contains($0) }
        all = now
        for drive in new {
            Task {
                // A drive is listed before its files can be reached, and `ICDeviceBrowser` may name it too.
                for pause in [1, 2, 4] {
                    try? await Task.sleep(for: .seconds(pause))
                    guard all.contains(drive) else { return }
                    if pause == 1 { arrived(drive, nil) }
                    guard known[drive.id] != nil else { return }
                    if let folder = folder(on: drive) { return arrived(drive, folder) }
                }
            }
        }
    }

    // MARK: The folder on it

    /// Remembers the folder he chose, if it lies on one of these drives. `meant` is the drive he tapped first.
    func remember(_ folder: URL, meant: Drive?) -> Drive? {
        guard let volume = Self.volume(of: folder) else { return nil }
        guard let drive = all.first(where: { $0.name == volume }) ?? meant else { return nil }
        do {
            var known = known
            known[drive.id] = try folder.bookmarkData()
            // A drive that was formatted has a new number, so old ones would pile up.
            while known.count > Self.most, let old = known.keys.first(where: { $0 != drive.id }) { known[old] = nil }
            defaults.set(known, forKey: Self.key)
        } catch { CardLog.shared.write("folder on “\(drive.name)” not remembered: \(CardLog.describe(error))") }
        return drive
    }

    private var known: [String: Data] { defaults.dictionary(forKey: Self.key) as? [String: Data] ?? [:] }

    /// iOS may refuse after the drive was unplugged. The log says how, and he chooses the folder again.
    private func folder(on drive: Drive) -> URL? {
        guard let data = known[drive.id] else { return nil }
        do {
            var isStale = false
            let folder = try URL(resolvingBookmarkData: data, bookmarkDataIsStale: &isStale)
            let hasScope = folder.startAccessingSecurityScopedResource()
            defer { if hasScope { folder.stopAccessingSecurityScopedResource() } }
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            CardLog.shared.write("folder on “\(drive.name)” found again, \(isStale ? "stale" : "fresh"), \(hasScope ? "with" : "without") scope, \(names.count) names")
            // Two cards of the same name may be mistaken for each other.
            return Self.volume(of: folder) == nil ? nil : folder
        } catch {
            CardLog.shared.write("folder on “\(drive.name)” not found again: \(CardLog.describe(error))")
            return nil
        }
    }

    /// The name of the drive that holds this folder, or nil if it lies on the device itself.
    private static func volume(of folder: URL) -> String? {
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["POCKET_DRIVE"] { return folder.path.hasPrefix(path) ? URL(fileURLWithPath: path).lastPathComponent : nil }
        #endif
        func facts(_ url: URL) -> URLResourceValues? { try? url.resourceValues(forKeys: [.volumeIdentifierKey, .volumeLocalizedNameKey, .volumeNameKey]) }
        guard let there = facts(folder), let id = there.volumeIdentifier, !id.isEqual(facts(.homeDirectory)?.volumeIdentifier) else { return nil }
        return there.volumeLocalizedName ?? there.volumeName ?? ""
    }

    #if DEBUG
    /// For tests, since simulators have no USB port: `POCKET_DRIVE` is a folder that comes and goes as a drive would.
    private func pretend(_ place: URL) {
        Task {
            while true {
                let now = FileManager.default.fileExists(atPath: place.path) ? [Drive(id: "test", name: place.lastPathComponent)] : []
                if now != all { take(now) }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }
    #endif
}
