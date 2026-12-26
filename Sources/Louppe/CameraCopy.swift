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
    /// Reads part of the file. May answer with fewer bytes. An empty answer before the end is an error.
    func read(at offset: Int64, count: Int) async throws -> Data
    /// Fetches the whole file into a new one at `url`, for cameras that can't read a part.
    func download(to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws
}

/// A camera on a cable. It is only ever read: nothing here can delete, rename or send a file.
@MainActor protocol CameraSource: AnyObject {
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

/// What to copy and where. Files keep the camera's folder ("102_FUJI/DSCF1234.RAF").
///
/// A file is skipped only when one with its name, size and date is already there. Name and size
/// aren't enough: cameras start again at 0001, and every uncompressed RAW is equally large. When only
/// the date differs, the start and end of both files decide: some cameras tell no dates, and theirs carry no
/// time zone, so all of them shift when the Mac travels. A file
/// whose name is taken by another goes to "102_FUJI 2", together with the rest of its RAW + JPEG
/// pair.
struct CameraCopyPlan {
    struct Step {
        let file: any CameraFile
        let folder: String
        /// The same file on a second card, for when the first can't be read.
        var spares: [any CameraFile] = []
    }

    /// Clips over 4 GB come last: some cameras stop answering there, and by then everything else is safe.
    private(set) var steps: [Step] = []
    private(set) var alreadyThere = 0
    /// Files that can't be copied: a name no folder on the Mac can hold, or no believable size.
    private(set) var unusable: [String] = []
    var bytes: Int64 { ExportDestinationValidator.combinedRequiredCapacity(steps.map(\.file.size)) }

    /// A file on the camera or on the disk.
    private struct Facts {
        let size: Int64
        let modified: Date?
        private let read: (_ offset: Int64, _ count: Int) async throws -> Data

        init(_ file: any CameraFile) {
            size = file.size
            modified = file.modified
            read = file.read
        }

        /// Anything in the way counts, a folder or link too, but only a regular file can be the same.
        init?(at url: URL) {
            var status = stat()
            guard lstat(url.path, &status) == 0 else { return nil }
            let isFile = status.st_mode & S_IFMT == S_IFREG
            size = isFile ? Int64(status.st_size) : -1
            modified = Date(timeIntervalSince1970: Double(status.st_mtimespec.tv_sec) + Double(status.st_mtimespec.tv_nsec) / 1e9)
            read = { offset, count in
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                try handle.seek(toOffset: UInt64(offset))
                return try handle.read(upToCount: count) ?? Data()
            }
        }

        /// exFAT keeps dates in steps of up to two seconds. `readsParts` turns false when the camera refuses.
        func isSame(as other: Facts, readsParts: inout Bool) async throws -> Bool {
            guard size == other.size else { return false }
            if let modified, let date = other.modified, abs(modified.timeIntervalSince(date)) <= 2 { return true }
            // A long clip may silence the camera before anything was copied.
            guard readsParts, !CameraCopyWorker.isLong(size) else { return false }
            // The start holds the capture time and settings. The end is missing when another app's copy broke off.
            let count = Int(min(size, 128 << 10))
            do {
                for offset in Set([0, size - Int64(count)]) {
                    let mine = try await read(offset, count), its = try await other.read(offset, count)
                    guard mine.count == count, mine == its else { return false }
                }
                return true
            } catch {
                if CameraCopyWorker.endsCopying(error) { throw error }
                if error is CameraError { readsParts = false }
                return false
            }
        }
    }

    /// A RAW + JPEG pair and its companions. `copy` counts files of one name in one folder, since
    /// a camera with two cards may list both without telling them apart.
    private struct Group: Hashable { let storage: String, folder: String, stem: String, copy: Int }

    init(files: [any CameraFile], destination: URL) async throws {
        var order: [Group] = [], members: [Group: [any CameraFile]] = [:], listed: [String: Int] = [:]
        for file in files where !Self.isHousekeeping(file) {
            guard Self.isUsable(file.name), file.folder.isEmpty || Self.isUsable(file.folder), Self.isUsable(file.size) else {
                unusable.append(file.name.isEmpty ? "?" : file.name)
                continue
            }
            let stem = (file.name as NSString).deletingPathExtension.lowercased()
            let place = [file.storage, file.folder, file.name.lowercased()].joined(separator: "/"), copy = listed[place, default: 0]
            listed[place] = copy + 1
            let group = Group(storage: file.storage, folder: file.folder, stem: stem, copy: copy)
            if members[group] == nil { order.append(group) }
            members[group, default: []].append(file)
        }
        var planned: [String: (facts: Facts, step: Int)] = [:], found: Set<String> = []
        var readsParts = true
        for group in order {
            let files = members[group] ?? []
            for number in 1... {
                let folder = Self.name(group.folder, number: number)
                var missing: [any CameraFile] = [], spares: [(step: Int, file: any CameraFile)] = [], there: [String] = [], fits = true
                for file in files {
                    let place = folder + "/" + file.name, facts = Facts(file)
                    if let other = planned[place.lowercased()] {
                        guard try await facts.isSame(as: other.facts, readsParts: &readsParts) else { fits = false; break }
                        spares.append((other.step, file))
                    } else if let other = Facts(at: destination.appendingPathComponent(place)) {
                        guard try await facts.isSame(as: other, readsParts: &readsParts) else { fits = false; break }
                        there.append(place.lowercased())
                    } else {
                        missing.append(file)
                    }
                }
                guard fits else { continue }
                for spare in spares { steps[spare.step].spares.append(spare.file) }
                for file in missing {
                    planned[(folder + "/" + file.name).lowercased()] = (Facts(file), steps.count)
                    steps.append(Step(file: file, folder: folder))
                }
                found.formUnion(there)
                break
            }
        }
        alreadyThere = found.count
        steps = steps.filter { !CameraCopyWorker.isLong($0.file.size) } + steps.filter { CameraCopyWorker.isLong($0.file.size) }
    }

    /// What cameras and computers keep beside the photos: hidden files and folders, and empty index files.
    private static func isHousekeeping(_ file: any CameraFile) -> Bool {
        if file.name.hasPrefix(".") || file.folder.hasPrefix(".") && !file.folder.contains("/") { return true }
        if file.storage.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { return true }
        return file.size == 0 && ["ctg", "dat", "ind", "bdm", "mpl", "cpi"].contains((file.name as NSString).pathExtension.lowercased())
    }

    private static func name(_ folder: String, number: Int) -> String {
        if number == 1 { return folder }
        return folder.isEmpty ? "\(number)" : "\(folder) \(number)"
    }

    /// The names come from another device, so one must stay a plain name inside the chosen folder.
    private static func isUsable(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\0") && name.utf8.count <= 240
    }

    /// PTP gives UInt32.max for “4 GB or more”, which says nothing about where the file ends.
    private static func isUsable(_ size: Int64) -> Bool { size > 0 && size != Int64(UInt32.max) && size < 1 << 50 }
}

struct CameraCopyResult {
    var copied = 0
    var failed: [String] = []
    /// Clips over 4 GB, which many cameras can't send over USB.
    var tooLong: [String] = []
    /// Why the copying ended early, or why the first file failed.
    var error: (any Error)?
    var isStopped = false
}

/// Copies a plan's files one by one. Each is written to a hidden file beside its place, checked for
/// its full length and flushed to the drive, and only then takes its name, never over another file.
/// So a visible file is always a whole one, on exFAT too, where Export's Copy can't go.
enum CameraCopyWorker {
    /// Parts of 1 MB take almost twice as long, and some Canon cameras don't give 5 MB at once.
    static let chunk = 4 << 20

    static func isLong(_ size: Int64) -> Bool { size > 1 << 32 }

    static func copy(_ plan: CameraCopyPlan, to destination: URL, leftover: CameraCopyLeftover = .init(),
                     progress: @escaping @Sendable (Int64) -> Void) async -> CameraCopyResult {
        var result = CameraCopyResult()
        do {
            let binding = try DurableFileIO.DirectoryBinding(url: destination)
            let root = try DurableFileIO.BoundDirectory(binding)
            leftover.remove(inside: destination)
            var strategy: DurableFileIO.NoOverwriteRenameStrategy =
                (try? ExportDestinationValidator.requireCollisionSafePublication(at: binding)) == nil ? .foundation : .exclusivePOSIX
            var finished: Int64 = 0, readsParts = true
            for (index, step) in plan.steps.enumerated() {
                try Task.checkCancellation()
                do {
                    let folder = step.folder.isEmpty ? root
                        : try root.openChildDirectory(component: Data(step.folder.utf8), createIfMissing: true,
                                                      syncPolicy: .allowUnsupported)
                    var sources = [step.file] + step.spares
                    while true {
                        let file = sources.removeFirst()
                        do {
                            try await copy(file, into: folder, readsParts: &readsParts, strategy: &strategy, leftover: leftover) { [finished] in progress(finished + $0) }
                            break
                        } catch { if sources.isEmpty || endsCopying(error) { throw error } }
                    }
                    result.copied += 1
                    finished += step.file.size
                } catch let error as CameraError where isLong(step.file.size) && error != .disconnected {
                    result.tooLong.append(step.file.name)
                    // It may not answer again before it is switched off and on, and only long clips are left.
                    if error == .noAnswer {
                        result.tooLong += plan.steps[(index + 1)...].map(\.file.name)
                        break
                    }
                } catch {
                    if endsCopying(error) { throw error }
                    // The destination went away or was replaced: nothing after this can work either.
                    try root.requireCurrentPath()
                    result.failed.append(step.file.name)
                    result.error = result.error ?? error
                }
                progress(finished)
            }
        } catch is CancellationError {
            result.isStopped = true
        } catch {
            result.error = error
            result.failed = []
        }
        return result
    }

    static func endsCopying(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let camera = error as? CameraError { return camera == .disconnected || camera == .noAnswer }
        return ((error as? POSIXError)?.code).map { [.ENOSPC, .EDQUOT, .EROFS].contains($0) } ?? false
    }

    private static func copy(_ file: any CameraFile, into folder: DurableFileIO.BoundDirectory,
                             readsParts: inout Bool, strategy: inout DurableFileIO.NoOverwriteRenameStrategy,
                             leftover: CameraCopyLeftover, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let place = folder.binding.url.appendingPathComponent(file.name)
        let partial = folder.binding.url.appendingPathComponent(".louppe-camera-\(UUID().uuidString.lowercased()).partial")
        try folder.requireCurrentPath()
        leftover.remember(partial)
        var isPublished = false
        defer {
            // On a drive that was pulled out it stays, for the next copy there to remove.
            if isPublished || (try? DurableFileIO.unlinkRegularFile(at: partial)) != nil { leftover.forget(partial) }
        }
        do {
            guard readsParts else { throw CameraError.incomplete }
            try await readParts(of: file, into: partial, progress: progress)
        } catch let error as CameraError where !endsCopying(error) {
            // Reading a part is optional for a camera, and some only do it for the first 4 GB.
            try? DurableFileIO.unlinkRegularFile(at: partial)
            do { try await file.download(to: partial, progress: progress) } catch let other where !endsCopying(other) {
                try? DurableFileIO.unlinkRegularFile(at: partial)
                if let room = ExportDestinationValidator.availableCapacity(at: folder.binding.url), room < file.size { throw POSIXError(.ENOSPC) }
                throw readsParts ? error : other
            }
            if case .refused = error { readsParts = false }
        }
        let descriptor = open(partial.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_size == file.size,
              try await !startsOver(file.size, read: { try part(of: descriptor, at: $0, count: $1) }) else {
            throw CameraError.incomplete
        }
        if let modified = file.modified {
            // The camera's date tells this file from another of the same name, now and next time.
            let seconds = modified.timeIntervalSince1970.rounded(.down)
            let time = timespec(tv_sec: Int(seconds), tv_nsec: Int((modified.timeIntervalSince1970 - seconds) * 1e9))
            guard futimens(descriptor, [time, time]) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        try DurableFileIO.syncFile(at: partial, fullSync: true)
        do {
            try folder.move(partial, to: place, in: folder, strategy: strategy)
        } catch let error as POSIXError where strategy == .exclusivePOSIX && [.ENOTSUP, .EINVAL].contains(error.code) {
            // Some network drives only then say that they lack this kind of rename.
            strategy = .foundation
            try folder.move(partial, to: place, in: folder, strategy: strategy)
        }
        isPublished = true
        try folder.syncRename(to: folder, policy: .allowUnsupported)
    }

    private static func readParts(of file: any CameraFile, into partial: URL, progress: @Sendable (Int64) -> Void) async throws {
        let descriptor = open(partial.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        guard try await !startsOver(file.size, read: file.read) else { throw CameraError.incomplete }
        var offset: Int64 = 0
        while offset < file.size {
            try Task.checkCancellation()
            let data = try await file.read(at: offset, count: Int(min(Int64(chunk), file.size - offset)))
            guard !data.isEmpty, Int64(data.count) <= file.size - offset else { throw CameraError.incomplete }
            try write(data, to: descriptor)
            offset += Int64(data.count)
            progress(offset)
        }
    }

    /// A camera that counts in 32 bits starts over at 4 GB and fills the rest with the wrong part.
    private static func startsOver(_ size: Int64, read: (Int64, Int) async throws -> Data) async throws -> Bool {
        guard isLong(size) else { return false }
        let count = Int(min(1 << 16, size - (1 << 32)))
        let start = try await read(0, count), beyond = try await read(1 << 32, count), shared = min(start.count, beyond.count)
        return shared == 0 || start.prefix(shared) == beyond.prefix(shared)
    }

    private static func part(of descriptor: Int32, at offset: Int64, count: Int) throws -> Data {
        var data = Data(count: count)
        let read = data.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, count, offset) }
        guard read >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return data.prefix(read)
    }

    /// Unlike `FileHandle`, tells a full drive from other failures.
    private static func write(_ data: Data, to descriptor: Int32) throws {
        try data.withUnsafeBytes { bytes in
            var written = 0
            while written < bytes.count {
                let count = Darwin.write(descriptor, bytes.baseAddress! + written, bytes.count - written)
                if count > 0 { written += count } else if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
        }
    }
}

/// The hidden files being written. If Louppe or the Mac stops in the middle, or the drive is pulled
/// out, the next copy into the same folder removes them. The random name is proof enough.
struct CameraCopyLeftover: @unchecked Sendable {
    static let key = "cameraCopyPartialFiles"
    var defaults = UserDefaults.standard
    private var paths: [String] { defaults.stringArray(forKey: Self.key) ?? [] }

    func remember(_ partial: URL) { defaults.set(paths + [partial.path], forKey: Self.key) }

    func forget(_ partial: URL) {
        let rest = paths.filter { $0 != partial.path }
        if rest.isEmpty { defaults.removeObject(forKey: Self.key) } else { defaults.set(rest, forKey: Self.key) }
    }

    func remove(inside folder: URL) {
        for path in paths where path.hasPrefix(folder.path + "/") {
            let partial = URL(fileURLWithPath: path)
            try? DurableFileIO.unlinkRegularFile(at: partial)
            if !FileManager.default.fileExists(atPath: path) { forget(partial) }
        }
    }
}

/// Copying from a camera, for the progress panel and the start screen.
@MainActor final class CameraCopyModel: ObservableObject {
    enum Phase: Equatable {
        case reading(found: Int)
        case copying(done: Int64, total: Int64)
    }

    /// A copy that ended without opening its folder.
    struct Notice: Equatable {
        let message: String
        /// Where the copied files are, if there are any.
        let folder: URL?
    }

    @Published private(set) var cameraName = ""
    @Published private(set) var phase: Phase?
    @Published private(set) var isStopping = false
    @Published var notice: Notice?
    private var task: Task<Void, Never>?
    #if LOUPPE_TEST_SEAMS
    var leftover = CameraCopyLeftover()
    func showForTesting(name: String, phase: Phase) { cameraName = name; self.phase = phase }
    #else
    let leftover = CameraCopyLeftover()
    #endif

    /// `finish` gets the folder to open when every file is there, otherwise nil and the notice says why.
    func start(name: String, source: any CameraSource, destination: URL, finish: @escaping @MainActor (URL?) -> Void) {
        guard task == nil else { return }
        cameraName = name
        notice = nil
        isStopping = false
        phase = .reading(found: 0)
        task = Task {
            let outcome = await run(source: source, destination: destination)
            source.close()
            task = nil
            phase = nil
            isStopping = false
            notice = outcome
            finish(outcome == nil ? destination : nil)
        }
    }

    func stop() {
        guard let task, !isStopping else { return }
        isStopping = true
        task.cancel()
    }

    private func run(source: any CameraSource, destination: URL) async -> Notice? {
        do {
            let files = try await source.files { [weak self] count in
                if case .reading = self?.phase { self?.phase = .reading(found: count) }
            }
            let plan = try await CameraCopyPlan(files: files, destination: destination)
            guard !plan.steps.isEmpty || plan.alreadyThere > 0 || !plan.unusable.isEmpty else {
                return Notice(message: L10n.text("“\(cameraName)” shows no photos or videos. If it has some, open the USB setting in the camera’s menu and choose MTP, PTP or Card Reader, then connect it again."), folder: nil)
            }
            let bytes = plan.bytes
            if let available = await Task.detached(operation: { ExportDestinationValidator.availableCapacity(at: destination) }).value,
               available < bytes {
                throw ExportDestinationValidator.ValidationError.insufficientSpace(required: bytes, available: available)
            }
            try Task.checkCancellation()
            phase = .copying(done: 0, total: bytes)
            let latest = LatestBytes()
            let ticker = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(200))
                    guard !Task.isCancelled else { return }
                    self?.phase = .copying(done: latest.value, total: bytes)
                }
            }
            defer { ticker.cancel() }
            let result = await CameraCopyWorker.copy(plan, to: destination, leftover: leftover) { latest.value = $0 }
            return notice(for: result, plan: plan, destination: destination)
        } catch is CancellationError {
            return Notice(message: L10n.text("Copying from “\(cameraName)” was stopped. Nothing was copied."), folder: nil)
        } catch {
            return Notice(message: L10n.text("Nothing was copied from “\(cameraName)”. \(error.localizedDescription)"), folder: nil)
        }
    }

    private func notice(for result: CameraCopyResult, plan: CameraCopyPlan, destination: URL) -> Notice? {
        let unusable = plan.unusable + result.tooLong
        if !result.isStopped, result.error == nil, unusable.isEmpty { return nil }
        let count = L10n.plural("%@ of %lld files", plan.steps.count + plan.alreadyThere + plan.unusable.count,
                                arguments: [L10n.number(result.copied + plan.alreadyThere)])
        let there = L10n.text("In the folder: \(count).")
        let again = L10n.text("Copy to the same folder again to get the rest.")
        var parts: [String] = []
        if result.isStopped {
            parts = [L10n.text("Copying from “\(cameraName)” was stopped."), there, again]
        } else if let error = result.error {
            let reason = result.failed.isEmpty ? L10n.text("Copying from “\(cameraName)” ended early. \(error.localizedDescription)")
                : L10n.text("Some files could not be copied from “\(cameraName)”: \(Self.list(result.failed)). \(error.localizedDescription)")
            parts = [reason, there, again]
        } else {
            parts = [there]
        }
        if !unusable.isEmpty {
            parts.append(L10n.text("Louppe can’t copy these from the camera: \(Self.list(unusable)). Copy them with a card reader."))
        }
        return Notice(message: parts.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " "),
                      folder: result.copied + plan.alreadyThere > 0 ? destination : nil)
    }

    private static func list(_ names: [String]) -> String {
        names.prefix(3).joined(separator: ", ") + (names.count > 3 ? "…" : "")
    }

    private final class LatestBytes: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes: Int64 = 0
        var value: Int64 {
            get { lock.withLock { bytes } }
            set { lock.withLock { bytes = newValue } }
        }
    }
}
