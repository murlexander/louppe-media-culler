import SwiftUI

extension MetadataPanel {
    var filenameControl: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isEditingFilename {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    TextField(L10n.text("Filename"), text: $filenameDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.title3.weight(.semibold))
                        .focused($filenameIsFocused)
                        .onSubmit { submitFilenameRename() }
                        .onExitCommand { cancelFilenameEditing() }
                        .accessibilityLabel(L10n.text("Filename without extension"))
                        .accessibilityHint(
                            L10n.text("Edit the name without its extension. Matching RAW, JPEG, and XMP files are renamed together.")
                        )
                    Text(filenameExtension)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Button {
                        cancelFilenameEditing()
                    } label: {
                        Image(systemName: "xmark")
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(L10n.text("Cancel filename editing"))
                    .help(L10n.text("Cancel filename editing"))
                }

                if isPlanningFilename {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(L10n.text("Checking filename…"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if let filenamePlanningError {
                    filenameWarning(filenamePlanningError)
                } else if let filenamePlan,
                          !filenamePlan.collisions.isEmpty {
                    filenameWarning(filenamePlan.collisions[0].message)
                }
            } else if store.isRenamingSource {
                HStack(spacing: 7) {
                    Text(item.displayName)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                        .truncationMode(.middle)
                    ProgressView()
                        .controlSize(.small)
                }
                .foregroundStyle(.secondary)
                .accessibilityLabel(L10n.text("Renaming \(item.displayName)"))
            } else {
                Button {
                    beginFilenameEditing()
                } label: {
                    Text(item.displayName)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .disabled(!store.canRenameSource)
                // Lead with the full name: the heading truncates in the middle.
                .help("\(item.displayName)\n\(store.wholeFolderToolsUnavailableReason ?? L10n.text("Click to edit filename"))")
                .accessibilityLabel(item.displayName)
                .accessibilityHint(store.wholeFolderToolsUnavailableReason ?? L10n.text("Click to edit the filename in place."))
            }

            if let operationError = store.organizationError,
               !isEditingFilename,
               !store.isRenamingSource {
                filenameWarning(operationError)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func filenameWarning(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func beginFilenameEditing() {
        guard store.canRenameSource else { return }
        filenamePlanningTask?.cancel()
        filenameDraft = (item.displayName as NSString).deletingPathExtension
        filenamePlan = nil
        filenamePlanningError = nil
        isEditingFilename = true
        DispatchQueue.main.async {
            filenameIsFocused = true
        }
        refreshFilenamePlan()
    }

    func cancelFilenameEditing() {
        filenamePlanningCancelFlag?.set()
        filenamePlanningTask?.cancel()
        filenamePlanningCancelFlag = nil
        filenamePlanningTask = nil
        isPlanningFilename = false
        filenameSubmissionPending = false
        isEditingFilename = false
        filenameIsFocused = false
        filenamePlan = nil
        filenamePlanningError = nil
    }

    func refreshFilenamePlan() {
        filenameSubmissionPending = false
        filenamePlanningCancelFlag?.set()
        filenamePlanningTask?.cancel()
        filenamePlanningTask = nil
        filenamePlanningCancelFlag = nil
        filenamePlan = nil
        filenamePlanningError = nil
        guard isEditingFilename else {
            isPlanningFilename = false
            return
        }
        let requestedItemID = item.id
        let configuration = FileRenamingPlanner.sourceConfiguration(
            customBaseName: filenameDraft
        )
        let cancelFlag = CancelFlag()
        filenamePlanningCancelFlag = cancelFlag
        isPlanningFilename = true
        filenamePlanningTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            guard let snapshot = store.sourceFileRenamingPlanningSnapshot(
                itemID: requestedItemID
            ) else {
                isPlanningFilename = false
                filenamePlanningError = L10n.text("This filename can no longer be edited.")
                return
            }
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    try SourceOrganizationPlanner.makePlan(
                        sourceFolder: snapshot.sourceFolder,
                        selectedItems: snapshot.selectedItems,
                        familyContextItems: snapshot.familyContextItems,
                        configuration: configuration,
                        knownOriginFolderPathBytesByFileID:
                            snapshot.knownOriginFolderPathBytesByFileID,
                        pairedFiles: snapshot.pairedFiles,
                        isCancelled: { cancelFlag.isSet }
                    )
                }
            }.value
            guard !Task.isCancelled, isEditingFilename else { return }
            filenamePlanningCancelFlag = nil
            isPlanningFilename = false
            switch result {
            case .success(let prepared):
                filenamePlan = prepared
            case .failure(let error):
                filenamePlanningError = error.localizedDescription
            }
            if filenameSubmissionPending {
                filenameSubmissionPending = false
                submitFilenameRename()
            }
        }
    }

    private func submitFilenameRename() {
        // Return may arrive while the debounced preflight is still running.
        // Apply that exact draft when it is ready; editing or cancelling clears
        // the request so a stale result can never rename a different draft.
        if isPlanningFilename {
            filenameSubmissionPending = true
            return
        }
        guard let filenamePlan, filenamePlan.canExecute else {
            filenameIsFocused = true
            return
        }
        filenamePlanningCancelFlag?.set()
        filenamePlanningTask?.cancel()
        filenameIsFocused = false
        isEditingFilename = false
        store.startSourceRename(filenamePlan, presentsSheet: false)
    }
}
