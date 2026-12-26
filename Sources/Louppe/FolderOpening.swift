import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// All external folder and file requests share validation and the session's
/// safe save-before-switch path. Errors stay visible without interrupting review.
@MainActor
final class FolderOpening: ObservableObject {
    @Published var error: String?
    weak var store: SessionStore?

    private var requestID = UUID()
    private var requestFolderGeneration: UInt64?
    private var requestSourceGeneration: UInt64?
    private(set) var validationTask: Task<Void, Never>?
    private let readDirectory: @Sendable (URL) throws -> Bool
    private let resourceAccess: SecurityScopedResourceAccess
    private let canListFolder: @Sendable (URL) -> Bool
    /// Gets the folder to ask for and, after a wrong choice, what to say about it.
    private let chooseFolder: @MainActor (URL, String?) -> URL?

    init(
        readDirectory: @escaping @Sendable (URL) throws -> Bool = {
            try $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        },
        resourceAccess: SecurityScopedResourceAccess = .live,
        canListFolder: @escaping @Sendable (URL) -> Bool = FolderOpening.canListFolder,
        chooseFolder: @escaping @MainActor (URL, String?) -> URL? = FolderOpening.askForFolder
    ) {
        self.readDirectory = readDirectory
        self.resourceAccess = resourceAccess
        self.canListFolder = canListFolder
        self.chooseFolder = chooseFolder
    }

    /// What a validated request opens.
    private enum Target: Sendable {
        case folder(URL)
        /// Some files of one folder. Without access to that folder, macOS
        /// shared only the files, and decisions couldn't be saved.
        case files(FileSelection, canOpenFolder: Bool)
        case refused(String)
    }

    static func requestError(for urls: [URL]) -> String? {
        guard !urls.isEmpty else { return L10n.text("Open one folder at a time.") }
        guard urls.allSatisfy(\.isFileURL) else { return unsupportedFilesMessage }
        guard urls.count > 1 else { return nil }
        guard !urls.contains(where: \.hasDirectoryPath) else { return L10n.text("Open one folder at a time.") }
        guard Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL.path }).count == 1 else {
            return L10n.text("Select files from one folder at a time.")
        }
        return nil
    }

    private nonisolated static var unsupportedFilesMessage: String {
        L10n.text("Louppe can’t open these files. Select a folder, or photos, videos, audio or text files.")
    }

    @discardableResult
    func open(_ urls: [URL]) -> String? {
        let closesLetter = store?.supportLetter != nil
        let id = beginRequest()
        if let message = Self.requestError(for: urls) ?? (closesLetter ? nil : openingGateError()) {
            error = message
            return message
        }
        if closesLetter {
            Task {
                await letterSheetDidClose()
                guard requestID == id else { return }
                error = openingGateError()
                if error == nil { validateAndOpen(urls, requestID: id) }
            }
            return nil
        }
        validateAndOpen(urls, requestID: id)
        return nil
    }

    /// Beginning a request closes Alex's letter; its sheet takes a moment to go.
    private func letterSheetDidClose() async {
        let deadline = ContinuousClock.now + .seconds(2)
        while NSApplication.shared.mainWindow?.attachedSheet != nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func beginRequest() -> UUID {
        requestID = UUID()
        requestFolderGeneration = store?.folderOpenGeneration
        requestSourceGeneration = store?.beginExternalFolderRequest()
        validationTask?.cancel()
        validationTask = nil
        error = nil
        return requestID
    }

    private func validateAndOpen(_ urls: [URL], requestID: UUID) {
        guard let store else { return }
        let sourceFolder = store.sourceFolder
        let folderGeneration = store.folderOpenGeneration
        let sourceGeneration = store.sourceOpenRequestGeneration
        let readDirectory = readDirectory
        let resourceAccess = resourceAccess
        let canListFolder = canListFolder
        validationTask = Task { [weak self, weak store] in
            // This worker owns access until the filesystem call exits, even
            // when a newer request retires its result during a slow read.
            let target = await Task.detached(priority: .userInitiated) {
                Self.target(for: urls, readDirectory: readDirectory, access: resourceAccess, canListFolder: canListFolder)
            }.value
            // A recent folder may hold the grant, and a sleeping drive can keep
            // that list loading after launch.
            if case .files(let selection, let canOpenFolder) = target, let store,
               Self.needsGrant(for: selection.folder, canOpenFolder: canOpenFolder, in: store) {
                await store.waitForRecents()
            }
            guard let self, let store, !Task.isCancelled,
                  self.requestID == requestID, self.store === store,
                  store.sourceFolder == sourceFolder,
                  store.folderOpenGeneration == folderGeneration,
                  store.sourceOpenRequestGeneration == sourceGeneration else { return }
            if case .refused(let message) = target { self.error = message } else { self.error = self.openingGateError() }
            guard self.error == nil else { return }
            switch target {
            case .refused: break
            case .folder(let url): store.openFolder(url)
            case .files(let selection, let canOpenFolder):
                self.open(selection, canOpenFolder: canOpenFolder, in: store, requestID: requestID)
            }
        }
    }

    private nonisolated static func target(
        for urls: [URL], readDirectory: (URL) throws -> Bool,
        access: SecurityScopedResourceAccess, canListFolder: (URL) -> Bool
    ) -> Target {
        var names: Set<String> = []
        for url in urls {
            let hasAccess = access.start(url)
            defer { if hasAccess { access.stop(url) } }
            do {
                if try readDirectory(url) {
                    return urls.count == 1 ? .folder(url) : .refused(L10n.text("Open one folder at a time."))
                }
            } catch {
                return .refused(L10n.text("Louppe couldn’t read the folder or files. Please try again."))
            }
            if FolderScanner.isRecognizedExtension(url.pathExtension.lowercased()) { names.insert(url.lastPathComponent) }
        }
        guard let folder = urls.first?.deletingLastPathComponent(), !names.isEmpty else {
            return .refused(unsupportedFilesMessage)
        }
        return .files(FileSelection(folder: folder, names: names), canOpenFolder: canListFolder(folder))
    }

    /// Decisions save in the files' folder. The App Store build may hold a
    /// grant for the files alone, so it asks for the folder once per launch.
    private func open(_ selection: FileSelection, canOpenFolder: Bool, in store: SessionStore, requestID: UUID) {
        let folder = selection.folder
        if let authorized = store.authorizedURL(forFolder: folder) {
            return store.openFolder(authorized, selection: selection)
        }
        if !Self.needsGrant(for: folder, canOpenFolder: canOpenFolder, in: store) {
            return store.openFolder(folder, selection: selection)
        }
        var correction: String?
        while true {
            let chosenFolder = chooseFolder(folder, correction)
            // A newer Finder request can arrive while the panel is open.
            guard self.requestID == requestID, let chosen = chosenFolder else { return }
            if chosen.standardizedFileURL.path == folder.path {
                return store.openFolder(chosen, selection: selection)
            }
            correction = L10n.text("Choose “\(folder.lastPathComponent)”, the folder that holds the selected files.")
        }
    }

    private static func needsGrant(for folder: URL, canOpenFolder: Bool, in store: SessionStore) -> Bool {
        // In App Sandbox a subfolder is listable only through the open
        // session's grant, which ends when this selection replaces it.
        let dependsOnOpenSession = isSandboxed
            && store.sourceFolder.map { folder.path.hasPrefix($0.standardizedFileURL.path + "/") } == true
        return store.authorizedURL(forFolder: folder) == nil && (!canOpenFolder || dependsOnOpenSession)
    }

    private static var isSandboxed: Bool {
        #if APP_STORE
        true
        #else
        false
        #endif
    }

    nonisolated static func canListFolder(_ folder: URL) -> Bool {
        folder.withUnsafeFileSystemRepresentation { path in
            guard let path, let stream = opendir(path) else { return false }
            closedir(stream)
            return true
        }
    }

    static func askForFolder(_ folder: URL, correction: String?) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        panel.message = correction ?? L10n.text("Louppe saves your decisions in “\(folder.lastPathComponent)”. Allow access to that folder to review the selected files.")
        panel.prompt = L10n.text("Allow Access")
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func openingGateError() -> String? {
        guard let store else { return nil }
        // Startup recovery already owns a deferred-open slot. Let it keep the
        // requested folder until recovery reaches its safe boundary.
        let canDeferForLaunchRecovery = store.isRecoveringInterruptedOperations
            && store.sourceFolder == nil
        let application = NSApplication.shared
        let message: String?
        // A job's progress panel (`progressFlow`) counts as the operation.
        if (store.isFileOperationRunning || store.isProgressFlowLocking) && !canDeferForLaunchRecovery {
            message = L10n.text("Wait for Louppe to finish its current operation, then try again.")
        } else if !canDeferForLaunchRecovery && (store.isSessionCommandPresentationActive
            || application.modalWindow != nil
            || application.mainWindow?.attachedSheet != nil) {
            message = L10n.text("Close the current dialog or popover, then open the folder.")
        } else {
            message = nil
        }
        return message
    }

    func openDroppedFolder(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty,
              providers.allSatisfy({ $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        // Refuse before loading: a drop made while Louppe is busy must not
        // open its folder later, once the provider resolves.
        let closesLetter = store?.supportLetter != nil
        if !closesLetter, let message = openingGateError() {
            error = message
            return true
        }
        let id = beginRequest()
        Task { @MainActor in
            if closesLetter { await letterSheetDidClose() }
            var urls: [URL] = []
            for provider in providers {
                guard let url = await Self.fileURL(from: provider) else { continue }
                urls.append(url)
            }
            guard self.requestID == id,
                  self.store?.folderOpenGeneration == self.requestFolderGeneration,
                  self.store?.sourceOpenRequestGeneration == self.requestSourceGeneration else { return }
            guard urls.count == providers.count else {
                self.error = L10n.text("Louppe couldn't read the dropped folder. Please try again.")
                return
            }
            if let message = Self.requestError(for: urls) ?? self.openingGateError() {
                self.error = message
                return
            }
            self.validateAndOpen(urls, requestID: id)
        }
        return true
    }

    private static func fileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let value = item as? URL {
                    continuation.resume(returning: value)
                } else if let data = item as? Data {
                    continuation.resume(returning: URL(dataRepresentation: data, relativeTo: nil))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
