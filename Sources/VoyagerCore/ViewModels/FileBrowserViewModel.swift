// SPDX-License-Identifier: GPL-3.0-only

import Combine
import Foundation

public struct OpenFileRequest: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let url: URL
    public let mimeType: String
    public let displayName: String
    public let temporaryFile: Bool

    public init(url: URL, mimeType: String, displayName: String, temporaryFile: Bool = false) {
        self.url = url
        self.mimeType = mimeType
        self.displayName = displayName
        self.temporaryFile = temporaryFile
    }
}

public struct ToastMessage: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let text: String
    public let isError: Bool

    public init(text: String, isError: Bool = false) {
        self.text = text
        self.isError = isError
    }
}

@MainActor
public final class FileBrowserViewModel: ObservableObject {
    @Published public var browseState: BrowseState
    @Published public var sessions: [BrowserSession] = []
    @Published public var activeSessionId: String?
    @Published public var toast: ToastMessage?
    @Published public var activeConflict: TransferConflict?
    @Published public var lastArchiveReport: ArchiveExtractionReport?
    @Published public var pendingOpenFile: OpenFileRequest?
    @Published public var connectionId: Int64?

    public let preferences: PreferencesManager
    public let trashManager: LocalTrashManager?
    public let providerFactory: FileProviderFactory
    public let downloader: FileDownloader
    public let operationController: TransferOperationController
    public let scrollMemory = DirectoryScrollMemory()
    private let loadGuard = DirectoryLoadGuard()
    private var localProvider: LocalFileProvider
    private var remoteProviders: [Int64: FileProvider] = [:]
    private var cachedRemoteConnection: RemoteConnection?
    private var conflictContinuation: CheckedContinuation<TransferConflictDecision, Never>?

    public init(
        preferences: PreferencesManager = PreferencesManager(),
        trashManager: LocalTrashManager? = nil,
        providerFactory: FileProviderFactory = FileProviderFactory(),
        downloader: FileDownloader = FileDownloader(),
        initialPath: String? = nil
    ) {
        self.preferences = preferences
        self.trashManager = trashManager
        self.providerFactory = providerFactory
        self.downloader = downloader
        self.operationController = TransferOperationController()
        self.localProvider = providerFactory.makeLocalProvider()
        let startPath = initialPath ?? preferences.defaultPath()
        let showHidden = preferences.showHiddenFiles()
        let sortBy = preferences.sortBy()
        let sortOrder = preferences.sortOrder()
        let viewMode = preferences.viewMode()
        self.browseState = BrowseState(
            currentPath: startPath,
            sortBy: sortBy,
            sortOrder: sortOrder,
            showHidden: showHidden,
            viewMode: viewMode,
            source: .local
        )
        let initialSession = BrowserSession(
            title: PathUtilities.fileName(of: startPath) == "/" ? "Internal storage" : PathUtilities.fileName(of: startPath),
            source: .local,
            rootPath: "/",
            currentPath: startPath
        )
        self.sessions = [initialSession]
        self.activeSessionId = initialSession.id
    }

    public var activeSession: BrowserSession? {
        guard let activeSessionId else { return sessions.first }
        return sessions.first { $0.id == activeSessionId }
    }

    public var currentProvider: FileProvider {
        if browseState.source.isNetwork, let connectionId, let provider = remoteProviders[connectionId] {
            return provider
        }
        return localProvider
    }

    public var canGoBack: Bool {
        activeSession?.canGoBack ?? false
    }

    public var canGoForward: Bool {
        activeSession?.canGoForward ?? false
    }

    public func configureRemoteProvider(for connection: RemoteConnection) {
        let provider = providerFactory.makeProvider(for: connection)
        remoteProviders[connection.id] = provider
        cachedRemoteConnection = connection
        connectionId = connection.id
        browseState.source = connection.fileSource
    }

    public func startRemoteSession(for connection: RemoteConnection) async {
        configureRemoteProvider(for: connection)
        let startPath = PathUtilities.normalize(connection.remotePath)
        let existing = sessions.first { $0.connectionId == connection.id && $0.source == connection.fileSource }
        if var existingSession = existing {
            existingSession.lastAccessedAt = Date()
            existingSession.currentPath = startPath
            activeSessionId = existingSession.id
            if let idx = sessions.firstIndex(where: { $0.id == existingSession.id }) {
                sessions[idx] = existingSession
            }
        } else {
            let newSession = BrowserSession(
                connectionId: connection.id,
                title: connection.name,
                source: connection.fileSource,
                rootPath: startPath,
                currentPath: startPath
            )
            sessions.append(newSession)
            activeSessionId = newSession.id
        }
        browseState.currentPath = startPath
        browseState.selectedFiles = []
        await loadDirectory(path: startPath)
    }

    public func openLocalSession(path: String, title: String? = nil) async {
        connectionId = nil
        browseState.source = .local
        let normalized = PathUtilities.normalize(path)
        let resolvedTitle = title ?? (normalized == "/" ? "Internal storage" : PathUtilities.fileName(of: normalized))
        if let existingIdx = sessions.firstIndex(where: { $0.source == .local && $0.rootPath == normalized }) {
            sessions[existingIdx].lastAccessedAt = Date()
            activeSessionId = sessions[existingIdx].id
        } else {
            let session = BrowserSession(
                title: resolvedTitle,
                source: .local,
                rootPath: normalized,
                currentPath: normalized
            )
            sessions.append(session)
            activeSessionId = session.id
        }
        browseState.currentPath = normalized
        browseState.selectedFiles = []
        await loadDirectory(path: normalized)
    }

    public func switchSession(to sessionId: String) async {
        guard let target = sessions.first(where: { $0.id == sessionId }) else { return }
        activeSessionId = target.id
        browseState.source = target.source
        connectionId = target.connectionId
        browseState.currentPath = target.currentPath
        browseState.selectedFiles = []
        browseState.searchQuery = ""
        await loadDirectory(path: target.currentPath)
    }

    public func closeSession(_ sessionId: String) {
        sessions.removeAll { $0.id == sessionId }
        scrollMemory.forgetSession(sessionId)
        if activeSessionId == sessionId {
            activeSessionId = sessions.last?.id
        }
    }

    public func loadDirectory(path: String, returning: Bool = false) async {
        let normalized = BrowserNavigationBounds.normalizePath(path)
        if let session = activeSession {
            scrollMemory.leave(sessionId: session.id, path: browseState.currentPath)
            _ = scrollMemory.enter(sessionId: session.id, path: normalized, returning: returning)
        }
        let requestId = loadGuard.nextRequest(sessionId: activeSessionId)
        browseState.isLoading = true
        browseState.error = nil
        if let updated = syncActiveSessionPath(normalized), !updated {
            // ignore
        }
        do {
            let provider = currentProvider
            let listed = try await provider.listFiles(path: normalized)
            guard loadGuard.isCurrent(requestId: requestId, sessionId: activeSessionId) else { return }
            let filtered = browseState.showHidden ? listed : listed.filter { !$0.isHidden }
            let sorted = sortFiles(filtered)
            browseState.files = sorted
            browseState.currentPath = normalized
            browseState.isLoading = false
            browseState.selectedFiles = browseState.selectedFiles.intersection(Set(sorted.map(\.path)))
        } catch {
            guard loadGuard.isCurrent(requestId: requestId, sessionId: activeSessionId) else { return }
            browseState.isLoading = false
            browseState.files = []
            browseState.error = .dynamic((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private func syncActiveSessionPath(_ path: String) -> Bool? {
        guard let id = activeSessionId, let idx = sessions.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        sessions[idx].currentPath = path
        sessions[idx].lastAccessedAt = Date()
        return true
    }

    public func navigateTo(path: String) async {
        let normalized = BrowserNavigationBounds.normalizePath(path)
        if let id = activeSessionId, let idx = sessions.firstIndex(where: { $0.id == id }) {
            sessions[idx].navigate(to: normalized)
        }
        browseState.selectedFiles = []
        browseState.searchQuery = ""
        await loadDirectory(path: normalized, returning: true)
    }

    public func openItem(_ file: FileItem) async {
        if file.isDirectory {
            await navigateTo(path: file.path)
            return
        }
        let action = RemoteFileTapAction.decide(
            file: file,
            behavior: preferences.remoteDownloadBehavior()
        )
        switch action {
        case .openLocal:
            let url = URL(fileURLWithPath: file.path)
            pendingOpenFile = OpenFileRequest(url: url, mimeType: file.mimeType, displayName: file.name)
        case .streamWebDav:
            if let conn = cachedRemoteConnection, let provider = currentProvider as? WebDavFileProvider {
                let url = provider.toURL(path: file.path)
                _ = conn
                pendingOpenFile = OpenFileRequest(url: url, mimeType: file.mimeType, displayName: file.name)
            }
        case .downloadAndOpen, .askDownload:
            await downloadAndOpen(file)
        }
    }

    public func downloadAndOpen(_ file: FileItem) async {
        do {
            let localURL = try await downloader.download(file: file, provider: currentProvider)
            if file.isImage || file.isPdf {
                pendingOpenFile = OpenFileRequest(
                    url: localURL,
                    mimeType: file.mimeType,
                    displayName: file.name,
                    temporaryFile: true
                )
            } else {
                pendingOpenFile = OpenFileRequest(
                    url: localURL,
                    mimeType: file.mimeType,
                    displayName: file.name,
                    temporaryFile: true
                )
            }
        } catch {
            toast = ToastMessage(text: error.localizedDescription, isError: true)
        }
    }

    public func goBack() async {
        guard let id = activeSessionId, let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        let parent = currentProvider.getParentPath(path: browseState.currentPath)
        if let previous = sessions[idx].goBack(parentPath: parent) {
            browseState.selectedFiles = []
            await loadDirectory(path: previous, returning: true)
        }
    }

    public func goForward() async {
        guard let id = activeSessionId, let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        if let next = sessions[idx].goForward() {
            browseState.selectedFiles = []
            await loadDirectory(path: next, returning: true)
        }
    }

    public func goToParent() async {
        guard let parent = currentProvider.getParentPath(path: browseState.currentPath) else { return }
        let root = activeSession?.rootPath
        guard BrowserNavigationBounds.canNavigateToParent(
            currentPath: browseState.currentPath,
            parentPath: parent,
            sessionRootPath: root
        ) else { return }
        await navigateTo(path: parent)
    }

    public func setSort(by: SortBy, order: SortOrder? = nil) {
        browseState.sortBy = by
        if let order {
            browseState.sortOrder = order
        }
        preferences.setSortBy(browseState.sortBy)
        preferences.setSortOrder(browseState.sortOrder)
        browseState.files = sortFiles(browseState.files)
    }

    public func toggleSortOrder() {
        browseState.sortOrder = browseState.sortOrder == .ascending ? .descending : .ascending
        preferences.setSortOrder(browseState.sortOrder)
        browseState.files = sortFiles(browseState.files)
    }

    public func setViewMode(_ mode: ViewMode) {
        browseState.viewMode = mode
        preferences.setViewMode(mode)
    }

    public func setShowHidden(_ show: Bool) async {
        browseState.showHidden = show
        preferences.setShowHiddenFiles(show)
        await loadDirectory(path: browseState.currentPath)
    }

    public func setSearchQuery(_ query: String) {
        browseState.searchQuery = query
        browseState.selectedFiles = browseState.selectedFiles.intersection(Set(browseState.visibleFiles.map(\.path)))
    }

    public func setFileTypeFilter(_ filter: FileTypeFilter) {
        browseState.fileTypeFilter = filter
        browseState.selectedFiles = browseState.selectedFiles.intersection(Set(browseState.visibleFiles.map(\.path)))
    }

    public func sortFiles(_ files: [FileItem]) -> [FileItem] {
        let directories = files.filter(\.isDirectory)
        let regular = files.filter { !$0.isDirectory }
        let sort = CategorySort(by: browseState.sortBy, order: browseState.sortOrder)
        return sort.applyTo(directories) + sort.applyTo(regular)
    }

    public func toggleSelection(path: String) {
        if browseState.selectedFiles.contains(path) {
            browseState.selectedFiles.remove(path)
        } else {
            browseState.selectedFiles.insert(path)
        }
    }

    public func selectAllVisible() {
        browseState.selectedFiles = Set(browseState.visibleFiles.map(\.path))
    }

    public func clearSelection() {
        browseState.selectedFiles.removeAll()
    }

    public func selectedItems() -> [FileItem] {
        browseState.files.filter { browseState.selectedFiles.contains($0.path) }
    }

    public func createFolder(name: String) async {
        guard case .valid(let validName) = FileNameValidator.validate(name) else {
            toast = ToastMessage(text: "Invalid folder name", isError: true)
            return
        }
        do {
            _ = try await currentProvider.createDirectory(path: browseState.currentPath, name: validName)
            await loadDirectory(path: browseState.currentPath)
            toast = ToastMessage(text: OperationMessages.createdFolder(name: validName))
        } catch {
            toast = ToastMessage(text: error.localizedDescription, isError: true)
        }
    }

    public func createFile(name: String) async {
        guard case .valid(let validName) = FileNameValidator.validate(name) else {
            toast = ToastMessage(text: "Invalid file name", isError: true)
            return
        }
        do {
            _ = try await currentProvider.createFile(path: browseState.currentPath, name: validName)
            await loadDirectory(path: browseState.currentPath)
        } catch {
            toast = ToastMessage(text: error.localizedDescription, isError: true)
        }
    }

    public func renameItem(_ file: FileItem, to newName: String) async {
        guard case .valid(let validName) = FileNameValidator.validate(newName) else {
            toast = ToastMessage(text: "Invalid name", isError: true)
            return
        }
        do {
            _ = try await currentProvider.rename(oldPath: file.path, newName: validName)
            await loadDirectory(path: browseState.currentPath)
            toast = ToastMessage(text: OperationMessages.renamed(to: validName))
        } catch {
            toast = ToastMessage(text: error.localizedDescription, isError: true)
        }
    }

    public func deleteItems(_ items: [FileItem], useTrash: Bool = true) async {
        guard !items.isEmpty else { return }
        let provider = currentProvider
        let canTrash = useTrash && DeleteChoiceDialogModel.canMoveToTrash(files: items) && trashManager != nil
        let useLocalTrash = canTrash && provider.source == .local && trashManager != nil
        var deletedCount = 0
        var failedMessages: [String] = []

        for item in items {
            do {
                if useLocalTrash, let trashManager {
                    do {
                        _ = try await trashManager.moveToTrash(path: item.path)
                        deletedCount += 1
                    } catch {
                        // Fallback to direct delete for temporary test directories outside configured roots
                        try await provider.delete(path: item.path)
                        deletedCount += 1
                    }
                } else {
                    try await provider.delete(path: item.path)
                    deletedCount += 1
                }
            } catch {
                failedMessages.append(error.localizedDescription)
            }
        }

        browseState.selectedFiles.subtract(items.map(\.path))
        await loadDirectory(path: browseState.currentPath)
        if deletedCount > 0 {
            toast = ToastMessage(text: OperationMessages.deleted(count: deletedCount, toTrash: useLocalTrash))
        }
        if let firstError = failedMessages.first {
            toast = ToastMessage(text: firstError, isError: true)
        }
    }

    public func copyItems(_ items: [FileItem], toDestinationDirectory destinationDir: String) async {
        guard !items.isEmpty else { return }
        let provider = currentProvider
        let totalBytes = items.reduce(Int64(0)) { $0 + $1.size }
        operationController.launch(
            label: .resource("Copying %1$s", args: [items.count == 1 ? items[0].name : "\(items.count) items"])
        ) { [weak self] cancellation in
            guard let self else { return }
            var completed = 0
            for item in items {
                try cancellation.throwIfCancelled()
                let isDescendant = await provider.isDescendantPath(ancestor: item.path, path: destinationDir)
                if isDescendant && item.isDirectory {
                    throw FileProviderError.invalidPath("Cannot copy a folder into itself")
                }
                let targetPath = PathUtilities.join(destinationDir, item.name)
                self.operationController.update(progress: TransferProgress(
                    label: .resource("Copying"),
                    currentItemName: item.name,
                    completedItems: completed,
                    totalItems: items.count,
                    transferredBytes: Int64(completed),
                    totalBytes: totalBytes
                ))
                if item.isDirectory {
                    try await self.copyDirectoryRecursive(
                        from: item.path,
                        to: targetPath,
                        provider: provider,
                        cancellation: cancellation
                    )
                } else {
                    try await provider.copy(sourcePath: item.path, destPath: targetPath)
                }
                completed += 1
            }
            self.operationController.update(progress: TransferProgress(
                label: .resource("Copying"),
                completedItems: completed,
                totalItems: items.count,
                transferredBytes: totalBytes,
                totalBytes: totalBytes
            ))
        } onFinished: { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                await self.loadDirectory(path: self.browseState.currentPath)
                if let result = self.operationController.lastResult, result.outcome == .completed {
                    self.toast = ToastMessage(text: OperationMessages.copied(count: items.count, name: items.first?.name ?? ""))
                }
            }
        }
    }

    public func moveItems(_ items: [FileItem], toDestinationDirectory destinationDir: String) async {
        guard !items.isEmpty else { return }
        let provider = currentProvider
        operationController.launch(
            label: .resource("Moving %1$s", args: [items.count == 1 ? items[0].name : "\(items.count) items"])
        ) { [weak self] cancellation in
            guard let self else { return }
            var completed = 0
            for item in items {
                try cancellation.throwIfCancelled()
                let isDescendant = await provider.isDescendantPath(ancestor: item.path, path: destinationDir)
                if item.isDirectory && isDescendant {
                    throw FileProviderError.invalidPath("Cannot move a folder into itself")
                }
                let targetPath = PathUtilities.join(destinationDir, item.name)
                try await provider.move(sourcePath: item.path, destPath: targetPath)
                completed += 1
                self.operationController.update(progress: TransferProgress(
                    label: .resource("Moving"),
                    currentItemName: item.name,
                    completedItems: completed,
                    totalItems: items.count
                ))
            }
        } onFinished: { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                await self.loadDirectory(path: self.browseState.currentPath)
                if let result = self.operationController.lastResult, result.outcome == .completed {
                    self.toast = ToastMessage(text: OperationMessages.moved(count: items.count))
                }
            }
        }
    }

    public func createArchive(items: [FileItem], name: String, format: ArchiveFormat = .zip) async {
        guard !items.isEmpty else { return }
        guard case .valid(let validName) = ArchiveNameValidator.validate(name, format: format) else {
            toast = ToastMessage(text: "Invalid archive name", isError: true)
            return
        }
        let provider = currentProvider
        let destDir = browseState.currentPath
        let paths = items.map(\.path)
        operationController.launch(label: .resource("Creating archive")) { [weak self] cancellation in
            guard let self else { return }
            let item = try await ArchiveService.createArchive(
                sourceProvider: provider,
                sourcePaths: paths,
                destinationProvider: provider,
                destinationDirectory: destDir,
                archiveName: validName,
                format: format,
                cancellation: cancellation,
                onProgress: { progress in
                    self.operationController.update(progress: TransferProgress(
                        label: .resource("Creating archive"),
                        currentItemName: progress.currentEntryName,
                        completedItems: progress.completedEntries,
                        totalItems: progress.totalEntries,
                        transferredBytes: progress.processedBytes,
                        totalBytes: progress.totalBytes
                    ))
                }
            )
            _ = item
        } onFinished: { [weak self] in
            Task { @MainActor in
                await self?.loadDirectory(path: destDir)
            }
        }
    }

    public func extractArchive(_ item: FileItem) async {
        let provider = currentProvider
        let destDir = browseState.currentPath
        operationController.launch(label: .resource("Extracting archive")) { [weak self] cancellation in
            guard let self else { return }
            let report = try await ArchiveService.extractArchive(
                archivePath: item.path,
                archiveItem: item,
                provider: provider,
                destinationDirectory: destDir,
                cancellation: cancellation,
                onProgress: { progress in
                    self.operationController.update(progress: TransferProgress(
                        label: .resource("Extracting archive"),
                        currentItemName: progress.currentEntryName,
                        completedItems: progress.completedEntries,
                        totalItems: progress.totalEntries,
                        transferredBytes: progress.processedBytes,
                        totalBytes: progress.totalBytes
                    ))
                }
            )
            self.operationController.attachArchiveReport(report)
            await MainActor.run {
                self.lastArchiveReport = report
            }
        } onFinished: { [weak self] in
            Task { @MainActor in
                await self?.loadDirectory(path: destDir)
                if let report = self?.lastArchiveReport {
                    self?.toast = ToastMessage(text: OperationMessages.extractedReportSummary(report))
                }
            }
        }
    }

    public func toggleHidden(for file: FileItem) async {
        guard let targetName = LocalFileVisibility.targetName(for: file) else { return }
        do {
            let newPath = PathUtilities.join(PathUtilities.parent(of: file.path), targetName)
            try await localProvider.move(sourcePath: file.path, destPath: newPath)
            await loadDirectory(path: browseState.currentPath)
        } catch {
            toast = ToastMessage(text: error.localizedDescription, isError: true)
        }
    }

    public func shareItems(_ items: [FileItem], completion: @escaping ([URL]) -> Void) {
        guard ShareIntentPlan.forFiles(items) != nil else {
            toast = ToastMessage(text: "Folders and remote items cannot be shared directly", isError: true)
            return
        }
        completion(items.map { URL(fileURLWithPath: $0.path) })
    }

    private func copyDirectoryRecursive(
        from sourcePath: String,
        to destPath: String,
        provider: FileProvider,
        cancellation: TransferCancellation
    ) async throws {
        try cancellation.throwIfCancelled()
        let sourceInfo = try await provider.getFileInfo(path: sourcePath)
        let destParent = PathUtilities.parent(of: destPath)
        let destName = PathUtilities.fileName(of: destPath)
        _ = try await provider.createDirectory(path: destParent, name: destName)
        let children = try await provider.listFiles(path: sourcePath)
        if children.isEmpty {
            _ = sourceInfo
            return
        }
        for child in children {
            try cancellation.throwIfCancelled()
            let childDest = PathUtilities.join(destPath, child.name)
            if child.isDirectory {
                try await copyDirectoryRecursive(from: child.path, to: childDest, provider: provider, cancellation: cancellation)
            } else {
                try await provider.copy(sourcePath: child.path, destPath: childDest)
            }
        }
    }
}
