import Foundation

/// Files the user picked in Finder, opened without the rest of their folder.
///
/// The session still belongs to the folder: decisions save in its
/// `.louppe_session.json`, beside those already saved for the other files.
/// Everything else (Clean Up, Export, filters) sees only these files, because
/// the scan never lists the others.
struct FileSelection: Equatable, Sendable {
    let folder: URL
    /// Exact file names in `folder`. String equality ignores only Unicode
    /// normalization, which Finder and the disk can spell differently.
    let names: Set<String>

    init(folder: URL, names: Set<String>) {
        self.folder = folder.standardizedFileURL
        self.names = names
    }

    /// Why a selection can't open although its folder could.
    enum OpeningError: LocalizedError {
        /// The folder was moved or its decisions come from an old version.
        /// Settling that needs every file: with only a few of them listed, the
        /// other files' decisions would look like leftovers.
        case needsWholeFolder(String)

        var errorDescription: String? {
            switch self {
            case .needsWholeFolder(let name):
                L10n.text("Louppe needs to check the decisions already saved in “\(name)”. Open the whole folder once, then open your selection again. Nothing was changed.")
            }
        }
    }

    /// Refuses a saved session that only a whole-folder opening can settle.
    func validate(_ saved: SessionPersistence.ReadResult) throws {
        let error = OpeningError.needsWholeFolder(folder.lastPathComponent)
        guard saved.legacySidecarRelocationAuthorization == nil else { throw error }
        guard saved.blockingMessage == nil, let session = saved.session, !session.entries.isEmpty else { return }
        let recorded = URL(fileURLWithPath: session.sourcePath).resolvingSymlinksInPath().standardizedFileURL
        let opened = folder.resolvingSymlinksInPath().standardizedFileURL
        guard session.version >= 4, session.fileIDEncoding == .percentEncodedFileSystemPath,
              !saved.requiresPhysicalIdentityProof, recorded.path == opened.path else { throw error }
    }

    /// Refuses files that took another saved file's decision or name. After a
    /// rename outside Louppe, the entry named like an open file can belong to a
    /// file that isn't listed here; saving would drop its decision. The whole
    /// folder matches every file to its own entry.
    func validate(_ restoration: SessionOpeningRestoration, saved: SessionPersistence.ReadResult) throws {
        let open = Set(restoration.items.flatMap(\.individualFiles).map(\.id))
        let unmatched = Set(restoration.retainedMissingSessionEntries.map(\.filename))
        let session = saved.session?.respellingNames(toMatch: restoration.items) ?? saved.session
        for entry in session?.entries ?? [] {
            let isUnmatched = unmatched.contains(entry.filename)
            // Matched under another name: a rename, unless another file has the old name.
            guard open.contains(entry.filename) ? isUnmatched : !isUnmatched && namesAnotherFile(entry) else { continue }
            throw OpeningError.needsWholeFolder(folder.lastPathComponent)
        }
    }

    /// False when nothing has the saved name, or when the disk ignores case or
    /// Unicode spelling and finds the renamed file itself. A hard link is a
    /// second listed name, so it counts as another file.
    private func namesAnotherFile(_ entry: SessionEntry) -> Bool {
        guard let url = FolderScanner.directoryURL(of: entry.filename, under: folder) else { return true }
        var info = stat()
        guard url.withUnsafeFileSystemRepresentation({ $0.map { lstat($0, &info) } ?? -1 }) == 0 else { return false }
        return info.st_nlink > 1 || UInt64(info.st_ino) != entry.fileIdentity?.fileNumber
    }
}
