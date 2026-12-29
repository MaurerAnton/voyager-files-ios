<!-- SPDX-License-Identifier: GPL-3.0-only -->
# Feature Parity Matrix — Voyager Files (Android -> iOS)

Upstream: `AlanHuang99/Voyager` @ `5b08bda` (`GPL-3.0-only`, 25,076 Kotlin LOC in `app/src/main/java`).

## Core Models & Utilities

| Upstream Kotlin | iOS Swift | Status |
| --- | --- | --- |
| `data/model/FileItem.kt` | `Sources/VoyagerCore/Models/FileModels.swift` | Complete |
| `data/model/FileFilter.kt` | `Sources/VoyagerCore/Models/FileFilter.swift` | Complete |
| `data/model/Bookmark.kt`, `TrashEntry.kt`, `HomeLayout.kt`, `SearchBarMode.kt`, `SessionAutoCloseTimeout.kt`, `CategorySort.kt`, `RemoteConnection.kt` | `Sources/VoyagerCore/Models/LibraryModels.swift`, `RemoteConnection.swift` | Complete |
| `data/model/LocalFileIdentity.kt`, `LocalFileVisibility.kt` | `Sources/VoyagerCore/Models/FileModels.swift` | Complete |
| `util/FileNameValidator.kt`, `FileUtils.kt`, `StorageVolumeInfo.kt`, `ShareIntentPlan.kt`, `FolderShortcutTarget.kt`, `UploadSourceFactory.kt` | `Sources/VoyagerCore/Utilities/FileNameValidator.swift` | Complete |
| `ui/text/UiText.kt` | `Sources/VoyagerCore/Utilities/UiText.swift` | Complete |

## Local Storage, Trash, Recent, Analysis & Duplicates

| Upstream Kotlin | iOS Swift | Status |
| --- | --- | --- |
| `data/repository/FileProvider.kt`, `StreamTransfer.kt`, `TransferCancellation.kt` | `Sources/VoyagerCore/Data/FileProvider.swift` | Complete |
| `data/repository/LocalFileProvider.kt` (+ security-scoped folder bookmarks) | `Sources/VoyagerCore/Data/LocalFileProvider.swift` | Complete |
| `data/repository/LocalTrashManager.kt` | `Sources/VoyagerCore/Data/LocalTrashManager.swift` | Complete |
| `data/recents/RecentFiles.kt` | `Sources/VoyagerCore/Data/RecentFiles.swift` | Complete |
| `data/analysis/StorageAnalysis.kt`, `data/index/StorageCategoryIndex.kt`, `StorageFilenameSearch.kt` | `Sources/VoyagerCore/Data/StorageAnalysis.swift` | Complete |
| `data/duplicates/DuplicateScanner.kt`, `DuplicateRemoval.kt` | `Sources/VoyagerCore/Data/DuplicateScanner.swift` | Complete |
| `data/archive/ArchiveService.kt`, `ArchiveFormat.kt`, `ArchiveEntryPath.kt`, `ArchiveProgress.kt`, `ArchiveExtractionReport.kt`, `ArchiveException.kt` | `Sources/VoyagerCore/Data/ArchiveService.swift`, `ArchiveFormatCodecs.swift` | Complete |
| `data/local/PreferencesManager.kt`, `ConnectionRepository.kt`, `security/AndroidCredentialCipher.kt` | `Sources/VoyagerCore/Data/LocalStorage.swift`, `Sources/VoyagerCore/Security/CredentialStore.swift` | Complete |

## Remote Protocols

| Upstream Kotlin | iOS Swift | Status |
| --- | --- | --- |
| `data/remote/webdav/WebDavFileProvider.kt`, `WebDavRangeSource.kt` | `Sources/VoyagerCore/Remote/WebDavClient.swift` | Complete |
| `data/remote/ftp/FtpFileProvider.kt` | `Sources/VoyagerCore/Remote/FtpClient.swift` | Complete |
| `data/remote/sftp/SftpFileProvider.kt`, `SftpKnownHosts.kt`, `SshKeyGenerator.kt` | `Sources/VoyagerCore/Remote/SftpClient.swift` | Complete |
| `data/remote/smb/SmbFileProvider.kt`, `SmbBrowsePath.kt`, `SmbShareDiscovery.kt` | `Sources/VoyagerCore/Remote/SmbClient.swift`, `SmbDiscovery.swift` | Complete |

## ViewModels & Operations

| Upstream Kotlin | iOS Swift | Status |
| --- | --- | --- |
| `viewmodel/FileBrowserViewModel.kt`, `BrowserSession.kt` | `Sources/VoyagerCore/ViewModels/FileBrowserViewModel.swift` | Complete |
| `viewmodel/FileOperationCoordinator.kt`, `TransferOperationController.kt`, `TransferProgress.kt`, `TransferConflict.kt`, `DirectoryScrollMemory.kt`, `DirectoryLoadGuard.kt`, `BrowserNavigationBounds.kt`, `SessionAutoCloseTracker.kt`, `OperationMessages.kt` | `Sources/VoyagerCore/ViewModels/OperationSupport.swift`, `TransferOperationController.swift` | Complete |
| `viewmodel/StorageAnalysisViewModel.kt`, `StorageSearchViewModel.kt`, `RecentFilesViewModel.kt`, `StorageCategoryViewModel.kt`, `DuplicateViewModel.kt`, `HomeLayoutState.kt` | `Sources/VoyagerCore/ViewModels/FeatureViewModels.swift` | Complete |
| `playback/PlaybackTokenStore.kt`, `PlaybackLifetimeStore.kt`, `data/preview/RemoteThumbnailSource.kt`, `audio/AudioToneInstaller.kt` | `Sources/VoyagerCore/Runtime/VoyagerRuntimeServices.swift` | Complete |

## UI Screens & Components

| Upstream Kotlin | iOS Swift | Status |
| --- | --- | --- |
| `ui/screens/HomeScreen.kt`, `RecentFilesHomeCard.kt` | `Sources/VoyagerApp/Screens/HomeScreen.swift` | Complete |
| `ui/screens/BrowserScreen.kt`, `BrowserLocationsModel.kt`, `BrowserCreateMenu.kt`, `BrowserFileRowMenu.kt`, `BrowserArchiveActions.kt`, `FileSelectionToolbar.kt` | `Sources/VoyagerApp/Screens/BrowserScreen.swift` | Complete |
| `ui/screens/ConnectionsScreen.kt`, `StorageSearchScreen.kt` | `Sources/VoyagerApp/Screens/RemoteScreens.swift` | Complete |
| `ui/screens/CategoryScreen.kt`, `RecentFilesScreen.kt`, `TrashScreen.kt`, `StorageAnalysisScreen.kt`, `DuplicatesScreen.kt`, `SettingsScreen.kt` | `Sources/VoyagerApp/Screens/FeatureScreens.swift` | Complete |
| `ui/components/Dialogs.kt`, `FileDetailsSheet.kt`, `ArchiveNameDialog.kt`, `ArchiveReportDialog.kt`, `SftpHostKeysDialog.kt` | `Sources/VoyagerApp/Screens/DialogsAndSheets.swift` | Complete |
| `ui/components/FileThumbnail.kt`, `PathBreadcrumb.kt`, `FileGridItem.kt`, `FileListItem.kt`, `ui/theme/Theme.kt` | `Sources/VoyagerApp/Theme/AppTheme.swift` | Complete |
| Session switcher, destination picker, archive inspector, quick-connect, SMB share picker, folder compare, transfer center | `Sources/VoyagerApp/Screens/InspectorAndSyncScreens.swift`, `SmbAndTransferSheets.swift` | Complete |

## Android-Specific Platform Adaptation Notes

- Android SAF / Shizuku / Root `su` sessions are adapted to iOS Document Picker security-scoped folder bookmarks (`UIDocumentPickerViewController` + `SecurityScopedFolderStore`) and sandboxed workspace storage.
- Android MediaStore recents and SAF share intents are adapted to native `FileManager` scanning, QuickLook preview (`QLPreviewController`), and `UIActivityViewController` / folder share import via `UploadSource`.
- Android Keystore AES-GCM is replaced by iOS Keychain master key + `CryptoKit` AES-256-GCM (`KeychainCredentialCipher`).
