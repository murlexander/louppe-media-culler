import CryptoKit
import Darwin
import Foundation

extension FileOperationJournal {
    private enum ManipulatedPathRole {
        case source
        case readOnlySource
        case owned
    }

    enum PlannedPathRole {
        case source
        case destination
        case temporary
    }

    static func plannedURL(
        for file: PlannedFile,
        role: PlannedPathRole,
        planVersion: Int
    ) throws -> URL {
        let legacyPath: String?
        let exactBytes: Data?
        switch role {
        case .source:
            legacyPath = file.sourcePath
            exactBytes = file.sourcePathBytes
        case .destination:
            legacyPath = file.destinationPath
            exactBytes = file.destinationPathBytes
        case .temporary:
            legacyPath = file.temporaryPath
            exactBytes = file.temporaryPathBytes
        }
        if planVersion >= 3 {
            guard let exactBytes else {
                throw JournalError.invalidFileSystemPath
            }
            return try exactURL(fromFileSystemPathBytes: exactBytes)
        }
        guard let legacyPath else {
            throw JournalError.invalidFileSystemPath
        }
        return URL(fileURLWithPath: legacyPath)
    }

    static func temporaryURL(
        beside destination: URL,
        operationID: String,
        fileIndex: Int
    ) throws -> URL {
        let destinationBytes = try validatedPathBytes(for: destination)
        return try exactURL(
            fromFileSystemPathBytes: temporaryPathBytes(
                beside: destinationBytes,
                operationID: operationID,
                fileIndex: fileIndex
            )
        )
    }

    static func temporaryPathBytes(
        beside destinationBytes: Data,
        operationID: String,
        fileIndex: Int
    ) throws -> Data {
        guard rawPathIsLexicallyAbsoluteAndCanonical(destinationBytes),
              let separator = destinationBytes.lastIndex(
                of: UInt8(ascii: "/")
              ) else {
            throw JournalError.invalidFileSystemPath
        }
        var result = Data(destinationBytes[..<separator])
        if result.isEmpty { result.append(UInt8(ascii: "/")) }
        if result.count > 1 { result.append(UInt8(ascii: "/")) }
        result.append(contentsOf: Data(
            ".louppe-\(operationID)-\(fileIndex).partial".utf8
        ))
        guard rawPathIsLexicallyAbsoluteAndCanonical(result) else {
            throw JournalError.invalidFileSystemPath
        }
        return result
    }

    static func decodePlan(at operationURL: URL) throws -> Plan {
        let planURL = operationURL.appendingPathComponent("plan.json")
        do {
            guard isDirectoryWithoutFollowingSymlink(operationURL) else {
                throw JournalError.corruptPlan(operationURL)
            }
            let plan = try decoder.decode(
                Plan.self,
                from: DurableFileIO.readRegularFile(
                    at: planURL,
                    maximumBytes: maximumPlanBytes
                )
            )
            guard (1...4).contains(plan.version),
                  operationURL.lastPathComponent == "\(plan.operationID).operation" else {
                throw JournalError.corruptPlan(planURL)
            }
            let allowsEmptyLegacyCommit =
                plan.version == 1
                && plan.files.isEmpty
                && (try? DurableFileIO.readRegularFile(
                    at: operationURL.appendingPathComponent("committed"),
                    maximumBytes: maximumCommitBytes
                )) == legacyCommitMarker
            try validatePlan(
                plan,
                at: operationURL,
                allowsEmptyLegacyCommit: allowsEmptyLegacyCommit
            )
            return plan
        } catch {
            throw JournalError.corruptPlan(planURL)
        }
    }

    static func validatePlan(
        _ plan: Plan,
        at operationURL: URL,
        allowsEmptyLegacyCommit: Bool = false
    ) throws {
        guard (allowsEmptyLegacyCommit || !plan.files.isEmpty),
              UUID(uuidString: plan.operationID) != nil,
              plan.operationID == plan.operationID.lowercased() else {
            throw JournalError.corruptPlan(operationURL)
        }
        let journalRootURL = operationURL.deletingLastPathComponent()
        let journalRootPath = journalRootURL
            .resolvingSymlinksInPath()
            .standardizedFileURL.path
        let journalRootBytes = try resolvedFileSystemPathBytes(
            validatedPathBytes(for: journalRootURL)
        )
        var pathBytes = Set<Data>()
        var resolvedPathBytes = Set<Data>()
        var ownedPathBytes = Set<Data>()
        var ownedResolvedPathBytes = Set<Data>()
        var readOnlyPathBytes = Set<Data>()
        var readOnlyResolvedPathBytes = Set<Data>()
        var mutatingSourceFileIdentities = Set<String>()
        var readOnlySourceIdentities = Set<String>()
        var ownedFileIdentities = Set<String>()

        func isInJournalRoot(
            path: String,
            bytes: Data
        ) -> Bool {
            if plan.version >= 3 {
                return XMPExactFileSystemPath.relativeBytes(of: bytes, under: journalRootBytes) != nil
            }
            return path == journalRootPath
                || path.hasPrefix(journalRootPath + "/")
        }

        func registerManipulatedPath(
            _ path: String,
            exactBytes: Data?,
            role: ManipulatedPathRole
        ) -> Bool {
            let url: URL
            let registeredBytes: Data
            let registeredPath: String
            if plan.version >= 3 {
                guard let exactBytes,
                      let exactURL = try? exactURL(
                        fromFileSystemPathBytes: exactBytes
                      ),
                      Data(path.utf8) == Data(exactURL.path.utf8) else {
                    return false
                }
                url = exactURL
                registeredBytes = exactBytes
                registeredPath = path
            } else {
                guard (path as NSString).isAbsolutePath else { return false }
                let legacyURL = URL(fileURLWithPath: path)
                let standardizedPath = legacyURL.standardizedFileURL.path
                guard Data(path.utf8) == Data(standardizedPath.utf8) else {
                    return false
                }
                url = legacyURL
                registeredBytes = Data(standardizedPath.utf8)
                registeredPath = standardizedPath
            }
            guard !isInJournalRoot(
                path: registeredPath,
                bytes: registeredBytes
            ) else {
                return false
            }
            let pathWasInserted = pathBytes.insert(registeredBytes).inserted
            if role == .readOnlySource {
                guard !ownedPathBytes.contains(registeredBytes) else {
                    return false
                }
            } else if !pathWasInserted,
                      !(role == .source
                        && readOnlyPathBytes.contains(registeredBytes)) {
                return false
            }

            // Two names can also alias through a symlink. Version 3 resolves raw
            // bytes, so that NFC and NFD siblings stay apart.
            let resolvedBytes: Data
            let resolvedPath: String
            if plan.version >= 3 {
                guard let bytes = try? resolvedFileSystemPathBytes(
                    registeredBytes
                ), let resolvedURL = try? exactURL(
                    fromFileSystemPathBytes: bytes
                ) else {
                    return false
                }
                resolvedBytes = bytes
                resolvedPath = resolvedURL.path
            } else {
                resolvedPath = url
                    .resolvingSymlinksInPath()
                    .standardizedFileURL.path
                resolvedBytes = Data(resolvedPath.utf8)
            }
            guard !isInJournalRoot(
                path: resolvedPath,
                bytes: resolvedBytes
            ) else {
                return false
            }
            let resolvedWasInserted = resolvedPathBytes
                .insert(resolvedBytes).inserted
            if role == .readOnlySource {
                guard !ownedResolvedPathBytes.contains(resolvedBytes) else {
                    return false
                }
            } else if !resolvedWasInserted,
                      !(role == .source
                        && readOnlyResolvedPathBytes.contains(resolvedBytes)) {
                return false
            }

            // Case aliases and hard links still resolve to different strings, so
            // reject a shared inode too: recovery could remove through either name.
            let status: Darwin.stat?
            do { status = try DurableFileIO.status(of: url) } catch { return false }
            if let info = status {
                guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
                    return false
                }
                let identity = "\(UInt64(info.st_dev)):\(UInt64(info.st_ino))"
                switch role {
                case .source:
                    guard !ownedFileIdentities.contains(identity) else {
                        return false
                    }
                    // Copying two hard-linked directory entries is safe.
                    // Renaming or trashing either entry changes the shared
                    // inode's ctime, which would invalidate its sibling's
                    // checkpoint and make crash recovery ambiguous. Mutating
                    // batches therefore fail before their first file change.
                    guard plan.kind == .exportCopy
                            || !mutatingSourceFileIdentities.contains(identity) else {
                        return false
                    }
                    mutatingSourceFileIdentities.insert(identity)
                case .readOnlySource:
                    guard !ownedFileIdentities.contains(identity) else {
                        return false
                    }
                    readOnlySourceIdentities.insert(identity)
                case .owned:
                    guard !mutatingSourceFileIdentities.contains(identity),
                          !readOnlySourceIdentities.contains(identity),
                          ownedFileIdentities.insert(identity).inserted else {
                        return false
                    }
                }
            }
            if role == .owned {
                ownedPathBytes.insert(registeredBytes)
                ownedResolvedPathBytes.insert(resolvedBytes)
            } else if role == .readOnlySource {
                readOnlyPathBytes.insert(registeredBytes)
                readOnlyResolvedPathBytes.insert(resolvedBytes)
            }
            return true
        }

        for (index, file) in plan.files.enumerated() {
            let effectiveRole = file.effectiveRole
            guard plan.version >= 4 || effectiveRole == .media,
                  file.expectedSourceDigest == nil
                    || file.expectedSourceDigest?.count == 32,
                  (effectiveRole == .preparedXMP)
                    == (file.preparedContentDigest?.count == 32),
                  effectiveRole == .preparedXMP
                    || file.preparedContentDigest == nil else {
                throw JournalError.corruptPlan(operationURL)
            }
            guard !file.itemID.isEmpty,
                  (file.identity.volumeRootPath as NSString).isAbsolutePath,
                  registerManipulatedPath(
                    file.sourcePath,
                    exactBytes: file.sourcePathBytes,
                    role: effectiveRole == .preparedXMP
                        ? .readOnlySource
                        : .source
                  ) else {
                throw JournalError.corruptPlan(operationURL)
            }

            switch plan.kind {
            case .exportCopy, .exportMove, .organizeSource,
                 .restoreOrganization, .renameSource, .restoreRename:
                guard let destinationPath = file.destinationPath,
                      let temporaryPath = file.temporaryPath else {
                    throw JournalError.corruptPlan(operationURL)
                }
                let temporaryMatches: Bool
                if plan.version >= 3 {
                    guard let destinationBytes = file.destinationPathBytes,
                          let temporaryBytes = file.temporaryPathBytes,
                          let expectedTemporary = try? temporaryPathBytes(
                            beside: destinationBytes,
                            operationID: plan.operationID,
                            fileIndex: index
                          ) else {
                        throw JournalError.corruptPlan(operationURL)
                    }
                    temporaryMatches = temporaryBytes == expectedTemporary
                } else {
                    let destination = URL(
                        fileURLWithPath: destinationPath
                    )
                    let expectedTemporary = destination
                        .deletingLastPathComponent()
                        .appendingPathComponent(
                            ".louppe-\(plan.operationID)-\(index).partial"
                        )
                        .standardizedFileURL.path
                    temporaryMatches = Data(temporaryPath.utf8)
                        == Data(expectedTemporary.utf8)
                }
                guard temporaryMatches,
                      registerManipulatedPath(
                          destinationPath,
                          exactBytes: file.destinationPathBytes,
                          role: .owned
                      ),
                      registerManipulatedPath(
                          temporaryPath,
                          exactBytes: file.temporaryPathBytes,
                          role: .owned
                      ) else {
                    throw JournalError.corruptPlan(operationURL)
                }
            case .moveToTrash:
                guard file.destinationPath == nil,
                      file.temporaryPath == nil,
                      plan.version < 3
                        || (
                            file.destinationPathBytes == nil
                                && file.temporaryPathBytes == nil
                        ) else {
                    throw JournalError.corruptPlan(operationURL)
                }
            case .restoreFromTrash:
                guard let destinationPath = file.destinationPath,
                      file.temporaryPath == nil,
                      plan.version < 3
                        || file.temporaryPathBytes == nil,
                      registerManipulatedPath(
                          destinationPath,
                          exactBytes: file.destinationPathBytes,
                          role: .owned
                      ) else {
                    throw JournalError.corruptPlan(operationURL)
                }
            }
        }
    }

    static func validateCommit(
        at url: URL,
        for plan: Plan
    ) throws {
        do {
            let data = try DurableFileIO.readRegularFile(
                at: url,
                maximumBytes: maximumCommitBytes
            )
            // Version-1 journals used this exact marker. Later plans need the
            // digest record.
            if plan.version == 1,
               data == legacyCommitMarker {
                return
            }
            let record = try decoder.decode(
                CommitRecord.self,
                from: data
            )
            let rawDigest = try planDigest(
                at: url.deletingLastPathComponent()
                    .appendingPathComponent("plan.json")
            )
            let matchesLegacySemanticDigest: Bool
            if plan.version == 1 {
                matchesLegacySemanticDigest =
                    record.planDigest == (try semanticPlanDigest(plan))
            } else {
                matchesLegacySemanticDigest = false
            }
            guard record.version == 1,
                  record.operationID == plan.operationID,
                  record.planDigest == rawDigest
                    || matchesLegacySemanticDigest else {
                throw JournalError.corruptPlan(url)
            }
        } catch {
            throw JournalError.corruptPlan(url)
        }
    }

    static func planDigest(at planURL: URL) throws -> String {
        digest(try DurableFileIO.readRegularFile(
            at: planURL,
            maximumBytes: maximumPlanBytes
        ))
    }

    private static func semanticPlanDigest(_ plan: Plan) throws -> String {
        digest(try encoder.encode(plan))
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    // 100,000 files with long Unicode paths take well over 64 MiB.
    static let maximumPlanBytes = 512 * 1024 * 1024
    private static let maximumStateBytes = 64 * 1024
    private static let maximumCommitBytes = 64 * 1024
    private static let legacyCommitMarker = Data("committed\n".utf8)

    static func readState(
        at operationURL: URL,
        index: Int
    ) -> StateRecord? {
        let url = operationURL
            .appendingPathComponent("steps", isDirectory: true)
            .appendingPathComponent(String(format: "%08d.json", index))
        guard let data = try? DurableFileIO.readRegularFile(
            at: url,
            maximumBytes: maximumStateBytes
        ) else { return nil }
        return try? decoder.decode(StateRecord.self, from: data)
    }

    private static func isDirectoryWithoutFollowingSymlink(_ url: URL) -> Bool {
        guard let info = try? DurableFileIO.status(of: url) else { return false }
        return info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
    }
}
