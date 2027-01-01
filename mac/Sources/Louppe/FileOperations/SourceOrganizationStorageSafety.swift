import Darwin
import Foundation

struct SourceOrganizationStorageSafety: Equatable, Sendable {
    let fileSystemName: String?

    var usesReducedDirectoryDurability: Bool {
        fileSystemName?.lowercased() == "exfat"
    }

    var directorySyncPolicy: DurableFileIO.DirectorySyncPolicy {
        usesReducedDirectoryDurability ? .allowUnsupported : .required
    }

    var noOverwriteRenameStrategy: DurableFileIO.NoOverwriteRenameStrategy {
        usesReducedDirectoryDurability ? .foundation : .exclusivePOSIX
    }

    static func detect(at folder: URL) -> Self {
        Self(fileSystemName: DurableFileIO.fileSystemInfo(at: folder).map { info in
            withUnsafeBytes(of: info.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        })
    }
}
