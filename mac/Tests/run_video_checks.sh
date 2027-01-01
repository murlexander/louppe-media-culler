#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

SDK="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
mkdir -p .build/video-checks/module-cache

swiftc \
    -sdk "$SDK" \
    -module-cache-path .build/video-checks/module-cache \
    -D LOUPPE_TESTING \
    -parse-as-library \
    Sources/Louppe/XMP/XMPExactFileSystemPath.swift \
    Sources/Louppe/XMP/ExportXMPInclusionChoice.swift \
    Tests/PerformanceChecks/XMPPublicationStubs.swift \
    Sources/Louppe/XMP/XMPSidecarResolver.swift \
    Sources/Louppe/DurableFileIO.swift \
    Sources/Louppe/SourceOrganizationStorageSafety.swift \
    Sources/Louppe/FileOperationJournal.swift \
    Sources/Louppe/Localization.swift \
    Sources/Louppe/Models.swift \
    Tests/VideoChecks/PhotosMediaStub.swift \
    Sources/Louppe/AppDateFormat.swift \
    Sources/Louppe/SessionOpeningMetrics.swift \
    Sources/Louppe/SessionPersistence.swift \
    Sources/Louppe/CancelFlag.swift \
    Sources/Louppe/ForegroundWorkCoordinator.swift \
    Sources/Louppe/ArchiveMetadataIndex.swift \
    Sources/Louppe/SessionOpeningMetadata.swift \
    Sources/Louppe/LeftOutItems.swift \
    Sources/Louppe/FolderScanner.swift \
    Sources/Louppe/QualityCueWorkPolicy.swift \
    Sources/Louppe/PinnedFolders.swift \
    Sources/Louppe/PinnedFolderPreparation.swift \
    Sources/Louppe/ArchiveFolderIndex.swift \
    Sources/Louppe/MetadataExtractor.swift \
    Sources/Louppe/FujiFilmSimulation.swift \
    Sources/Louppe/PhotoPlaces.swift \
    Sources/Louppe/VideoSupport.swift \
    Sources/Louppe/MovieCameraDetails.swift \
    Sources/Louppe/MovieCameraDetailsReader.swift \
    Sources/Louppe/NativeMediaHeaderRead.swift \
    Sources/Louppe/RawDisplay.swift \
    Sources/Louppe/SecurityScopedAccess.swift \
    Sources/Louppe/MediaReadAccess.swift \
    Sources/Louppe/FitPreviewCache.swift \
    Sources/Louppe/ImagePipeline.swift \
    Sources/Louppe/JPEGDecoder.swift \
    Sources/Louppe/JPEGXLHeaderPreview.swift \
    Sources/Louppe/ExportDestinationValidator.swift \
    Sources/Louppe/CameraSource.swift \
    Sources/Louppe/CameraMovies.swift \
    Sources/Louppe/CameraFileLayout.swift \
    Sources/Louppe/RAWEngine.swift \
    Sources/Louppe/CameraFolder.swift \
    Sources/Louppe/VideoPlaybackController.swift \
    Tests/VideoChecks/main.swift \
    -o .build/video-checks/LouppeVideoChecks

.build/video-checks/LouppeVideoChecks
