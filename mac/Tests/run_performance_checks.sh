#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
# CI selects its own Xcode (not /Applications/Xcode.app); locally, pin full Xcode.
[[ -n "${CI:-}" ]] || source "$PWD/Scripts/lib/xcode_env.sh"
optimization=()
snapshot_only=0
for option in "$@"; do
    case "$option" in
        --optimized) optimization=(-O -D LOUPPE_PERFORMANCE_OPTIMIZED) ;;
        --snapshot-only) snapshot_only=1 ;;
        *) echo "Usage: $0 [--optimized] [--snapshot-only]" >&2; exit 2 ;;
    esac
done

SDK="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"

mkdir -p .build/performance-checks/module-cache

swiftc "${optimization[@]}" \
    -sdk "$SDK" \
    -module-cache-path .build/performance-checks/module-cache \
    -D LOUPPE_TESTING \
    -enable-upcoming-feature IsolatedDefaultValues \
    -parse-as-library \
    Sources/Louppe/Localization.swift \
    Sources/Louppe/Models.swift \
    Sources/Louppe/XMP/XMPExactFileSystemPath.swift \
    Sources/Louppe/PreparedSessionIndex.swift \
    Sources/Louppe/SelectionState.swift \
    Sources/Louppe/AppDateFormat.swift \
    Sources/Louppe/CancelFlag.swift \
    Sources/Louppe/ForegroundWorkCoordinator.swift \
    Sources/Louppe/ArchiveMetadataIndex.swift \
    Sources/Louppe/PinnedFolders.swift \
    Sources/Louppe/PinnedFolderPreparation.swift \
    Sources/Louppe/SessionOpeningMetadata.swift \
    Sources/Louppe/FileSelection.swift \
    Sources/Louppe/FolderScanner.swift \
    Sources/Louppe/LeftOutItems.swift \
    Sources/Louppe/ArchiveFolderIndex.swift \
    Sources/Louppe/ArchiveFolderProgress.swift \
    Sources/Louppe/MetadataExtractor.swift \
    Sources/Louppe/FujiFilmSimulation.swift \
    Sources/Louppe/PhotoPlaces.swift \
    Sources/Louppe/VideoSupport.swift \
    Sources/Louppe/MovieCameraDetails.swift \
    Sources/Louppe/MovieCameraDetailsReader.swift \
    Sources/Louppe/NativeMediaHeaderRead.swift \
    Sources/Louppe/RawDisplay.swift \
    Sources/Louppe/MediaReadAccess.swift \
    Sources/Louppe/FitPreviewCache.swift \
    Sources/Louppe/ImagePipeline.swift \
    Sources/Louppe/JPEGDecoder.swift \
    Sources/Louppe/JPEGXLHeaderPreview.swift \
    Sources/Louppe/HistogramPipeline.swift \
    Sources/Louppe/CameraQualityWarnings.swift \
    Sources/Louppe/QualityCueAnalysis.swift \
    Sources/Louppe/QualityCueEvidenceCache.swift \
    Sources/Louppe/QualityCueWorkPolicy.swift \
    Sources/Louppe/HighResolutionImagePipeline.swift \
    Sources/Louppe/FocusPeaking.swift \
    Sources/Louppe/ZoomViewport.swift \
    Sources/Louppe/VideoPlaybackController.swift \
    Sources/Louppe/DurableFileIO.swift \
    Sources/Louppe/SourceOrganizationStorageSafety.swift \
    Sources/Louppe/FileOperationJournal.swift \
    Sources/Louppe/DuplicateBurstAnalysis.swift \
    Sources/Louppe/CleanUpWorker.swift \
    Sources/Louppe/ExportWorker.swift \
    Sources/Louppe/ExportDestinationValidator.swift \
    Sources/Louppe/FileRenaming.swift \
    Sources/Louppe/SourceOrganization.swift \
    Sources/Louppe/SourceOrganizationWorker.swift \
    Sources/Louppe/SecurityScopedAccess.swift \
    Sources/Louppe/SessionPersistence.swift \
    Sources/Louppe/SessionRatingRecovery.swift \
    Sources/Louppe/SessionStore+Map.swift \
    Tests/PerformanceChecks/MapReviewStub.swift \
    Tests/PerformanceChecks/XMPPublicationStubs.swift \
    Sources/Louppe/XMP/XMPSidecarResolver.swift \
    Sources/Louppe/ReviewPreferences.swift \
    Sources/Louppe/SessionOpeningMetrics.swift \
    Sources/Louppe/OpeningSessionState.swift \
    Sources/Louppe/SessionOpeningFacets.swift \
    Sources/Louppe/SessionOpeningRestoration.swift \
    Sources/Louppe/NestedSessionMerge.swift \
    Sources/Louppe/PhotosReviewDecisions.swift \
    Sources/Louppe/PhotosLibrary.swift \
    Sources/Louppe/PhotosMedia.swift \
    Sources/Louppe/PhotosDownloadPermission.swift \
    Sources/Louppe/PhotosLibraryBrowser.swift \
    Sources/Louppe/PhotosLibraryOrganization.swift \
    Sources/Louppe/PhotosLibraryDeletion.swift \
    Sources/Louppe/SessionStore+PhotosDeletion.swift \
    Sources/Louppe/PhotosOrganizationPresentation.swift \
    Sources/Louppe/SessionOpeningWorker.swift \
    Sources/Louppe/OriginalFileHandoff.swift \
    Sources/Louppe/OpenWith.swift \
    Sources/Louppe/CameraSource.swift \
    Sources/Louppe/CameraFileLayout.swift \
    Sources/Louppe/RAWEngine.swift \
    Sources/Louppe/CameraFolder.swift \
    Sources/Louppe/CameraStandIns.swift \
    Sources/Louppe/CameraSession.swift \
    Sources/Louppe/CameraMovies.swift \
    Sources/Louppe/ConnectedCameras.swift \
    Sources/Louppe/ConnectionSpeed.swift \
    Sources/Louppe/ProgressFlow.swift \
    Sources/Louppe/ExportFlowOwner.swift \
    Sources/Louppe/ExportCompletionNotice.swift \
    Sources/Louppe/ReviewPromptPolicy.swift \
    Sources/Louppe/AppBuildInfo.swift \
    Sources/Louppe/SupportAsks.swift \
    Sources/Louppe/UsageCounts.swift \
    Sources/Louppe/ExportManager.swift \
    Sources/Louppe/MultiDestinationExport.swift \
    Sources/Louppe/XMP/ExportXMPInclusionChoice.swift \
    Sources/Louppe/ExportXMPInspectionState.swift \
    Sources/Louppe/PhotosCopyWorker.swift \
    Sources/Louppe/Announced.swift \
    Sources/Louppe/SessionStore.swift \
    Sources/Louppe/SessionStore+Camera.swift \
    Sources/Louppe/CameraCleanUp.swift \
    Sources/Louppe/SessionStore+ArchiveNavigation.swift \
    Sources/Louppe/SessionStore+ArchiveFolderCommands.swift \
    Sources/Louppe/ArchiveNavigationMemory.swift \
    Tests/PerformanceChecks/main.swift \
    -o .build/performance-checks/LouppePerformanceChecks

if (( snapshot_only )); then
    lock="$HOME/.louppe-perf/measure.lock"
    mkdir -p "$(dirname "$lock")"
    if [[ -e "$lock" ]]; then echo "Waiting for snapshot measurement lock: $lock"; fi
    until mkdir "$lock" 2>/dev/null; do sleep 1; done
    trap 'rmdir "$lock"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    export LOUPPE_SNAPSHOT_REPETITIONS="${LOUPPE_SNAPSHOT_REPETITIONS:-7}"
    [[ "$LOUPPE_SNAPSHOT_REPETITIONS" == <-> ]] \
        && (( LOUPPE_SNAPSHOT_REPETITIONS >= 1 && LOUPPE_SNAPSHOT_REPETITIONS <= 30 )) \
        || { echo 'Snapshot repetitions must be 1–30.' >&2; exit 2; }
fi
.build/performance-checks/LouppePerformanceChecks
