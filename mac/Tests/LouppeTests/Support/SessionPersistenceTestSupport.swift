import Foundation
@testable import Louppe

/// Saves and reads without an access context; the app carries one from `read`
/// through every save.
extension SessionPersistence {
    func save(_ session: SessionFile, for folder: URL, sequence: UInt64) async -> SaveResult {
        guard let access = await read(for: folder).access else { return .sourceFolderChanged }
        await releaseKeptSnapshot()
        return await save(session, for: folder, sequence: sequence, access: access)
    }

    func read(for folder: URL) async -> ReadResult {
        guard let identity = try? SourceFolderIdentity.capture(at: folder) else {
            return ReadResult(session: nil, origin: nil, problems: [.sourceFolderChanged])
        }
        return await read(for: folder, folderIdentity: identity, legacySidecarRelocationAuthorization: nil)
    }
}
