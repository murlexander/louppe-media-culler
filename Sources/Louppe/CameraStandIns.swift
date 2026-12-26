import Darwin
import Foundation

/// Keeps the folder of stand-ins in line with what is on the camera. See `CameraFolder`.
enum CameraStandIns {
    struct Result {
        let folder: URL
        /// By place in the folder, as "102_FUJI/DSCF1234.RAF".
        let files: [String: any CameraFile]
        /// Photos and clips the camera lists without a usable name or size.
        let unusable: [String]
    }

    static let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Louppe/Cameras", isDirectory: true)

    /// A stand-in whose photo is still there stays as it is, so its rating and thumbnail do too.
    static func sync(_ files: [any CameraFile], name: String, key: String, root: URL = root) throws -> Result {
        let home = root.appendingPathComponent(key, isDirectory: true)
        let folder = home.appendingPathComponent(title(name), isDirectory: true)
        try makeFolder(home)
        // The camera's name may have come late the last time, or changed in its menu.
        if access(folder.path, F_OK) != 0, let earlier = self.folder(in: home) { try FileManager.default.moveItem(at: earlier, to: folder) }
        try makeFolder(folder)
        let (places, unusable) = places(of: files)
        for name in Set(places.keys.map { ($0 as NSString).deletingLastPathComponent }) where !name.isEmpty {
            try makeFolder(folder.appendingPathComponent(name, isDirectory: true))
        }
        var status = stat()
        if let names = FileManager.default.enumerator(atPath: folder.path) {
            for case let name as String in names where places[name] == nil {
                let path = folder.path + "/" + name
                if lstat(path, &status) == 0, isStandIn(status) { try set(path, aside: name, status, in: home) }
            }
        }
        // First everything that has to go, since a photo from the second card may move up.
        var missing: [(place: String, file: any CameraFile)] = []
        for (place, file) in places {
            let path = folder.path + "/" + place
            if lstat(path, &status) == 0 {
                guard isStandIn(status) else { continue }
                if status.st_size == file.size, isSame(file.modified, status.st_mtimespec) { continue }
                try set(path, aside: place, status, in: home)
            }
            missing.append((place, file))
        }
        for (place, file) in missing {
            let path = folder.path + "/" + place
            if bringBack(place, of: file, to: path, in: home) { continue }
            let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0)
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(descriptor) }
            guard ftruncate(descriptor, file.size) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            if let date = file.modified {
                let time = timespec(tv_sec: Int(date.timeIntervalSince1970.rounded(.down)), tv_nsec: 0)
                futimens(descriptor, [time, time])
            }
        }
        return Result(folder: folder, files: places, unusable: unusable)
    }

    // MARK: Photos that are away

    /// Another card, or a USB mode that shows nothing, must not cost the ratings, which belong to the
    /// stand-in itself. So it waits beside the folder until its photo is back.
    private static func set(_ path: String, aside place: String, _ status: stat, in home: URL) throws {
        let away = waitingPlace(place, in: home)
        try makeFolder(away)
        guard rename(path, away.appendingPathComponent("\(status.st_size)-\(status.st_mtimespec.tv_sec)-\(status.st_ino)").path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func bringBack(_ place: String, of file: any CameraFile, to path: String, in home: URL) -> Bool {
        let away = waitingPlace(place, in: home)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: away.path)) ?? [] {
            var status = stat()
            let waiting = away.appendingPathComponent(name).path
            guard lstat(waiting, &status) == 0, isStandIn(status), status.st_size == file.size,
                  isSame(file.modified, status.st_mtimespec), rename(waiting, path) == 0 else { continue }
            rmdir(away.path)
            return true
        }
        return false
    }

    /// The same for "102_FUJI" and "102_FUJI 2", because the number depends on the other card.
    private static func waitingPlace(_ place: String, in home: URL) -> URL {
        let folder = (place as NSString).deletingLastPathComponent.replacingOccurrences(of: #"(^| )[0-9]+$"#, with: "", options: .regularExpression)
        return home.appendingPathComponent(".away", isDirectory: true)
            .appendingPathComponent((folder as NSString).appendingPathComponent((place as NSString).lastPathComponent), isDirectory: true)
    }

    /// Removes what an earlier Louppe read from cameras and couldn't clear itself. A photo that was on its
    /// way to the Trash still goes there: it may be the only copy.
    static func clearStores(in root: URL = root, trash: (URL) throws -> URL = CameraStandIns.trash) {
        for home in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: store(for: home.lastPathComponent, root: root))
            let staging = staging(for: home.lastPathComponent, root: root)
            var isDone = true
            if let copies = FileManager.default.enumerator(at: staging, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles) {
                for case let copy as URL in copies where (try? copy.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                    if (try? trash(copy)) == nil { isDone = false }
                }
            }
            if isDone { try? FileManager.default.removeItem(at: staging) }
        }
    }

    @Sendable static func trash(_ url: URL) throws -> URL {
        var landed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &landed)
        guard let landed = landed as URL? else { throw CameraError.incomplete }
        return landed
    }

    static func staging(for key: String, root: URL = root) -> URL {
        root.appendingPathComponent(key, isDirectory: true).appendingPathComponent(".leaving", isDirectory: true)
    }

    static func store(for key: String, root: URL = root) -> URL {
        root.appendingPathComponent(key, isDirectory: true).appendingPathComponent(".reading", isDirectory: true)
    }

    private static func makeFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private static func folder(in home: URL) -> URL? {
        (try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil, options: .skipsHiddenFiles))?.first
    }

    private static func isStandIn(_ status: stat) -> Bool {
        status.st_mode & S_IFMT == S_IFREG && status.st_mode & 0o777 == 0
    }

    /// PTP dates carry no time zone, so all of them shift when the Mac travels.
    private static func isSame(_ date: Date?, _ time: timespec) -> Bool {
        guard let date else { return true }
        let gap = abs(date.timeIntervalSince1970 - Double(time.tv_sec))
        let step = gap.truncatingRemainder(dividingBy: 900)
        return gap <= 26 * 3600 + 2 && min(step, 900 - step) <= 2
    }

    private static func title(_ name: String) -> String {
        let title = name.components(separatedBy: CharacterSet(charactersIn: "/:").union(.controlCharacters)).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespaces))
        return title.isEmpty || title.utf8.count > 200 ? "Camera" : title
    }

    // MARK: Two cards

    /// Files keep the camera's folder. A second card may hold the same names: a copy of the same photos is
    /// listed once, and other photos go to "102_FUJI 2", together with the rest of their RAW + JPEG pair.
    private static func places(of files: [any CameraFile]) -> (places: [String: any CameraFile], unusable: [String]) {
        struct Group: Hashable { let storage: String, folder: String, stem: String, copy: Int }
        var order: [Group] = [], members: [Group: [any CameraFile]] = [:], listed: [String: Int] = [:], unusable: [String] = []
        for file in files where isMedia(file) {
            guard isUsable(file.name), file.folder.isEmpty || isUsable(file.folder), isUsable(file.size) else {
                unusable.append(file.name)
                continue
            }
            // A camera with two cards may list both without telling them apart.
            let place = [file.storage, file.folder, file.name.lowercased()].joined(separator: "/"), copy = listed[place, default: 0]
            listed[place] = copy + 1
            let group = Group(storage: file.storage, folder: file.folder,
                              stem: (file.name as NSString).deletingPathExtension.lowercased(), copy: copy)
            if members[group] == nil { order.append(group) }
            members[group, default: []].append(file)
        }
        var places: [String: any CameraFile] = [:], taken: [String: any CameraFile] = [:]
        for group in order {
            let files = members[group] ?? []
            for number in 1... {
                let folder = number == 1 ? group.folder : group.folder.isEmpty ? "\(number)" : "\(group.folder) \(number)"
                func place(_ file: any CameraFile) -> String { folder.isEmpty ? file.name : folder + "/" + file.name }
                guard files.allSatisfy({ file in taken[place(file).lowercased()].map { isSame(file, $0) } ?? true }) else { continue }
                for file in files where taken[place(file).lowercased()] == nil {
                    places[place(file)] = file
                    taken[place(file).lowercased()] = file
                }
                break
            }
        }
        return (places, unusable)
    }

    private static func isSame(_ file: any CameraFile, _ other: any CameraFile) -> Bool {
        guard file.size == other.size, let date = file.modified, let its = other.modified else { return false }
        return abs(date.timeIntervalSince(its)) <= 2
    }

    /// Not the index files that cameras keep, and no hidden files that computers leave on a card.
    private static func isMedia(_ file: any CameraFile) -> Bool {
        let format = (file.name as NSString).pathExtension
        return FolderScanner.isRecognizedExtension(format) && !FolderScanner.isTextExtension(format)
            && !file.name.hasPrefix(".") && !file.folder.hasPrefix(".") && !file.storage.split(separator: "/").contains { $0.hasPrefix(".") }
    }

    /// The names come from another device, so one must stay a plain name inside the folder.
    private static func isUsable(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\0") && name.utf8.count <= 240
    }

    /// PTP gives UInt32.max for “4 GB or more”, which says nothing about where the file ends.
    private static func isUsable(_ size: Int64) -> Bool { size > 0 && size != Int64(UInt32.max) && size < 1 << 50 }
}
