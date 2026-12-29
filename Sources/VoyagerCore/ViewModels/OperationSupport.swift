// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public struct ScrollPosition: Equatable, Sendable {
    public var index: Int
    public var offset: Int

    public static let top = ScrollPosition(index: 0, offset: 0)

    public init(index: Int = 0, offset: Int = 0) {
        self.index = max(0, index)
        self.offset = offset
    }
}

public final class DirectoryScrollMemory: @unchecked Sendable {
    private struct Key: Hashable {
        let sessionId: String?
        let path: String
    }

    private var remembered: [Key: ScrollPosition] = [:]
    public private(set) var current: ScrollPosition = .top

    public init() {}

    public func update(_ position: ScrollPosition) {
        current = position
    }

    public func leave(sessionId: String?, path: String) {
        remembered[Key(sessionId: sessionId, path: path)] = current
    }

    public func enter(sessionId: String?, path: String, returning: Bool) -> ScrollPosition {
        let stored = remembered.removeValue(forKey: Key(sessionId: sessionId, path: path))
        current = returning ? (stored ?? .top) : .top
        return current
    }

    public func forgetSession(_ sessionId: String) {
        remembered = remembered.filter { $0.key.sessionId != sessionId }
    }
}

public final class DirectoryLoadGuard: @unchecked Sendable {
    private var latestRequestId: Int64 = 0
    private var latestSessionId: String?
    private let lock = NSLock()

    public init() {}

    public func nextRequest(sessionId: String?) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        latestSessionId = sessionId
        latestRequestId += 1
        return latestRequestId
    }

    public func isCurrent(requestId: Int64, sessionId: String?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return requestId == latestRequestId && sessionId == latestSessionId
    }
}

public enum BrowserNavigationBounds {
    public static func normalizePath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "/" }
        if trimmed.contains("://") {
            return trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        }
        var withSlash = trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)"
        while withSlash.contains("//") {
            withSlash = withSlash.replacingOccurrences(of: "//", with: "/")
        }
        while withSlash.count > 1 && withSlash.hasSuffix("/") {
            withSlash.removeLast()
        }
        return withSlash.isEmpty ? "/" : withSlash
    }

    public static func canNavigateToParent(
        currentPath: String,
        parentPath: String?,
        sessionRootPath: String?
    ) -> Bool {
        guard let parentPath else { return false }
        guard let sessionRootPath else { return true }
        if isAtSessionRoot(currentPath: currentPath, sessionRootPath: sessionRootPath) { return false }
        return isPathAtOrInsideRoot(path: parentPath, rootPath: sessionRootPath)
    }

    public static func isAtSessionRoot(currentPath: String, sessionRootPath: String) -> Bool {
        normalizePath(currentPath) == normalizePath(sessionRootPath)
    }

    public static func isPathAtOrInsideRoot(path: String, rootPath: String) -> Bool {
        let normalizedPath = normalizePath(path)
        let normalizedRoot = normalizePath(rootPath)
        if normalizedRoot == "/" { return true }
        return normalizedPath == normalizedRoot || normalizedPath.hasPrefix(normalizedRoot + "/")
    }

    public static func isSameOrAncestor(
        candidate: String,
        path: String,
        parentOf: (String) -> String?
    ) -> Bool {
        let target = normalizePath(candidate)
        var current: String? = path
        var visited = Set<String>()
        while let candidatePath = current, visited.insert(candidatePath).inserted {
            if normalizePath(candidatePath) == target { return true }
            let parent = parentOf(candidatePath)
            current = parent == candidatePath ? nil : parent
        }
        return false
    }
}

public enum SessionAutoCloseDecision: Equatable, Sendable {
    case keepOpen
    case closeExpiredSessions
}

public final class SessionAutoCloseTracker: @unchecked Sendable {
    private var backgroundedAtMillis: Int64?

    public init() {}

    public func onBackgrounded(nowMillis: Int64) {
        backgroundedAtMillis = nowMillis
    }

    public func onForegrounded(
        nowMillis: Int64,
        enabled: Bool,
        timeoutMillis: Int64,
        operationRunning: Bool
    ) -> SessionAutoCloseDecision {
        guard let backgroundedAt = backgroundedAtMillis else { return .keepOpen }
        backgroundedAtMillis = nil
        if !enabled || operationRunning { return .keepOpen }
        let elapsed = nowMillis - backgroundedAt
        return elapsed >= timeoutMillis ? .closeExpiredSessions : .keepOpen
    }

    public func reset() {
        backgroundedAtMillis = nil
    }
}

public struct TransferProgress: Equatable, Sendable {
    public var label: UiText
    public var currentItemName: String?
    public var completedItems: Int
    public var totalItems: Int?
    public var transferredBytes: Int64
    public var totalBytes: Int64?
    public var bytesPerSecond: Double
    public var isScanning: Bool

    public init(
        label: UiText,
        currentItemName: String? = nil,
        completedItems: Int = 0,
        totalItems: Int? = nil,
        transferredBytes: Int64 = 0,
        totalBytes: Int64? = nil,
        bytesPerSecond: Double = 0,
        isScanning: Bool = false
    ) {
        self.label = label
        self.currentItemName = currentItemName
        self.completedItems = max(0, completedItems)
        self.totalItems = totalItems.map { max(0, $0) }
        self.transferredBytes = max(0, transferredBytes)
        self.totalBytes = totalBytes.map { max(0, $0) }
        self.bytesPerSecond = max(0, bytesPerSecond)
        self.isScanning = isScanning
    }

    public var fractionCompleted: Double? {
        if let totalBytes, totalBytes > 0 {
            return min(1.0, max(0.0, Double(transferredBytes) / Double(totalBytes)))
        }
        if let totalItems, totalItems > 0 {
            return min(1.0, max(0.0, Double(completedItems) / Double(totalItems)))
        }
        return nil
    }
}

public enum OperationOutcome: String, Equatable, Sendable {
    case completed = "COMPLETED"
    case cancelled = "CANCELLED"
    case failed = "FAILED"
}

public struct OperationResult: Equatable, Sendable {
    public let progress: TransferProgress
    public let outcome: OperationOutcome
    public let archiveReport: ArchiveExtractionReport?

    public init(progress: TransferProgress, outcome: OperationOutcome, archiveReport: ArchiveExtractionReport? = nil) {
        self.progress = progress
        self.outcome = outcome
        self.archiveReport = archiveReport
    }
}

public enum OperationState: Equatable, Sendable {
    case idle
    case running(progress: TransferProgress, id: Int64, cancellable: Bool, cancelling: Bool)

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    public var progress: TransferProgress? {
        if case .running(let progress, _, _, _) = self { return progress }
        return nil
    }

    public var id: Int64? {
        if case .running(_, let id, _, _) = self { return id }
        return nil
    }

    public var canCancel: Bool {
        if case .running(_, _, let cancellable, let cancelling) = self {
            return cancellable && !cancelling
        }
        return false
    }
}

public enum OperationMessages {
    public static func copied(count: Int, name: String) -> String {
        count == 1 ? "Copied \(name)" : "Copied \(count) items"
    }

    public static func moved(count: Int) -> String {
        count == 1 ? "Moved 1 item" : "Moved \(count) items"
    }

    public static func deleted(count: Int, toTrash: Bool) -> String {
        let dest = toTrash ? "to Trash" : "permanently"
        return count == 1 ? "Deleted 1 item \(dest)" : "Deleted \(count) items \(dest)"
    }

    public static func createdFolder(name: String) -> String {
        "Created folder \(name)"
    }

    public static func renamed(to newName: String) -> String {
        "Renamed to \(newName)"
    }

    public static func extractedReportSummary(_ report: ArchiveExtractionReport) -> String {
        var parts = ["Extracted \(report.extractedFiles) files into \(report.root.name)"]
        if report.renamedCount > 0 {
            parts.append("\(report.renamedCount) renamed")
        }
        if report.notExtractedCount > 0 {
            parts.append("\(report.notExtractedCount) skipped")
        }
        if !report.complete {
            parts.append("incomplete")
        }
        return parts.joined(separator: ", ")
    }
}

public struct UploadSource: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let size: Int64?
    public let lastModified: Date?
    public let localURL: URL?

    public init(id: String = UUID().uuidString, name: String, size: Int64? = nil, lastModified: Date? = nil, localURL: URL? = nil) {
        self.id = id
        self.name = name
        self.size = size
        self.lastModified = lastModified
        self.localURL = localURL
    }

    public func readData() throws -> Data {
        if let localURL {
            return try Data(contentsOf: localURL)
        }
        return Data()
    }
}

public struct BrowserSession: Identifiable, Equatable, Sendable {
    public let id: String
    public var connectionId: Int64?
    public var title: String
    public var source: FileSource
    public var rootPath: String
    public var currentPath: String
    public var backStack: [String]
    public var forwardStack: [String]
    public var lastAccessedAt: Date

    public init(
        id: String = UUID().uuidString,
        connectionId: Int64? = nil,
        title: String,
        source: FileSource = .local,
        rootPath: String = "/",
        currentPath: String = "/",
        lastAccessedAt: Date = Date()
    ) {
        self.id = id
        self.connectionId = connectionId
        self.title = title
        self.source = source
        self.rootPath = rootPath
        self.currentPath = currentPath
        self.backStack = []
        self.forwardStack = []
        self.lastAccessedAt = lastAccessedAt
    }

    public var canGoBack: Bool {
        !backStack.isEmpty || !BrowserNavigationBounds.isAtSessionRoot(currentPath: currentPath, sessionRootPath: rootPath)
    }

    public var canGoForward: Bool {
        !forwardStack.isEmpty
    }

    public mutating func navigate(to newPath: String) {
        let normalized = BrowserNavigationBounds.normalizePath(newPath)
        guard normalized != currentPath else { return }
        backStack.append(currentPath)
        forwardStack.removeAll()
        currentPath = normalized
        lastAccessedAt = Date()
    }

    public mutating func goBack(parentPath: String?) -> String? {
        if let previous = backStack.popLast() {
            forwardStack.append(currentPath)
            currentPath = previous
            lastAccessedAt = Date()
            return previous
        }
        if let parentPath,
           BrowserNavigationBounds.canNavigateToParent(currentPath: currentPath, parentPath: parentPath, sessionRootPath: rootPath) {
            forwardStack.append(currentPath)
            currentPath = parentPath
            lastAccessedAt = Date()
            return parentPath
        }
        return nil
    }

    public mutating func goForward() -> String? {
        guard let next = forwardStack.popLast() else { return nil }
        backStack.append(currentPath)
        currentPath = next
        lastAccessedAt = Date()
        return next
    }
}

public struct BrowserLocation: Identifiable, Equatable, Sendable {
    public var id: String { "\(source.rawValue):\(path)" }
    public let title: String
    public let subtitle: String
    public let path: String
    public let source: FileSource
    public let connectionId: Int64?

    public init(title: String, subtitle: String = "", path: String, source: FileSource = .local, connectionId: Int64? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.path = path
        self.source = source
        self.connectionId = connectionId
    }
}

public enum BrowserLocationsBuilder {
    public static func build(
        volumes: [StorageVolumeInfo],
        connections: [RemoteConnection],
        bookmarks: [Bookmark]
    ) -> [BrowserLocation] {
        var locations: [BrowserLocation] = []
        for volume in volumes where volume.isAvailable {
            guard let path = volume.path else { continue }
            locations.append(BrowserLocation(
                title: volume.description,
                subtitle: volume.isReadOnly ? "Read-only" : "Local storage",
                path: path,
                source: .local
            ))
        }
        for conn in connections {
            locations.append(BrowserLocation(
                title: conn.name,
                subtitle: conn.displaySummary,
                path: conn.remotePath,
                source: conn.fileSource,
                connectionId: conn.id
            ))
        }
        for bookmark in bookmarks {
            locations.append(BrowserLocation(
                title: bookmark.name,
                subtitle: bookmark.path,
                path: bookmark.path,
                source: bookmark.source,
                connectionId: bookmark.connectionId
            ))
        }
        return locations
    }
}

public enum BrowserCreateMenuAction: String, CaseIterable, Sendable {
    case newFolder = "New folder"
    case newFile = "New file"
    case createZip = "Create ZIP archive"
}

public enum BrowserArchiveAction: String, CaseIterable, Sendable {
    case extract
    case createZip
    case createTar
    case createTarGz
}

public enum RemoteFileTapAction: Equatable, Sendable {
    case openLocal
    case streamWebDav
    case downloadAndOpen
    case askDownload

    public static func decide(
        file: FileItem,
        behavior: RemoteDownloadBehavior,
        webDavSupportsRange: Bool = true
    ) -> RemoteFileTapAction {
        if !file.source.isNetwork {
            return .openLocal
        }
        switch behavior {
        case .alwaysDownload:
            return .downloadAndOpen
        case .ask:
            return .askDownload
        case .alwaysStream:
            if file.source == .webdav && webDavSupportsRange {
                return .streamWebDav
            }
            return .downloadAndOpen
        }
    }
}

public enum StorageAccessMode: String, CaseIterable, Equatable, Sendable {
    case fullAccess = "FULL_ACCESS"
    case limitedFolderPicker = "LIMITED_FOLDER_PICKER"

    public static func current(hasFullAccess: Bool) -> StorageAccessMode {
        hasFullAccess ? .fullAccess : .limitedFolderPicker
    }
}

public enum BrowserToolbarModel {
    public static func title(sessionTitle: String, currentPath: String, fileName: String) -> String {
        let norm = PathUtilities.normalize(currentPath)
        if norm == "/" { return sessionTitle }
        return fileName.isEmpty ? sessionTitle : fileName
    }

    public static func subtitle(path: String, fileCount: Int, selectedCount: Int) -> String {
        if selectedCount > 0 {
            return selectedCount == 1 ? "1 selected" : "\(selectedCount) selected"
        }
        let norm = PathUtilities.normalize(path)
        let countLabel = fileCount == 1 ? "1 item" : "\(fileCount) items"
        return norm == "/" ? countLabel : "\(norm) · \(countLabel)"
    }
}

public enum FileRowMenuAction: String, CaseIterable, Sendable {
    case open = "Open"
    case share = "Share"
    case rename = "Rename"
    case copy = "Copy"
    case move = "Move"
    case delete = "Delete"
    case toggleHidden = "Toggle hidden"
    case addBookmark = "Add bookmark"
    case extractArchive = "Extract"
    case createArchive = "Create archive"
    case details = "Details"
}

public enum SelectionFeedback {
    public static func shouldEnterSelectionMode(currentCount: Int, togglingPath path: String, selected: Set<String>) -> Bool {
        if currentCount > 0 { return true }
        if !selected.contains(path) { return true }
        return false
    }
}

public enum DeleteMode: String, CaseIterable, Equatable, Sendable {
    case trash = "TRASH"
    case permanent = "PERMANENT"
    case choose = "CHOOSE"
}

public enum DeleteChoiceDialogModel {
    public static func canMoveToTrash(files: [FileItem]) -> Bool {
        guard !files.isEmpty else { return false }
        return files.allSatisfy { file in
            file.source == .local && !file.path.contains(LocalTrashManager.trashDirectoryName)
        }
    }

    public static func primaryActionTitle(files: [FileItem], allowsTrash: Bool) -> String {
        if allowsTrash && canMoveToTrash(files: files) {
            return files.count == 1 ? "Move to Trash" : "Move \(files.count) items to Trash"
        }
        return files.count == 1 ? "Delete permanently" : "Delete \(files.count) items permanently"
    }
}

public enum DeleteDialogModel {
    public static func title(fileNames: [String]) -> String {
        guard let first = fileNames.first else { return "Delete" }
        if fileNames.count == 1 { return "Delete \(first)?" }
        return "Delete \(fileNames.count) items?"
    }

    public static func message(fileNames: [String], toTrash: Bool) -> String {
        if toTrash {
            return "You can restore deleted items from Trash."
        }
        if fileNames.count == 1 {
            return "\(fileNames[0]) will be permanently deleted. This action cannot be undone."
        }
        return "These \(fileNames.count) items will be permanently deleted. This action cannot be undone."
    }
}

public enum DragSelectionRange {
    public static func rangeBetween(startIndex: Int, endIndex: Int, itemCount: Int) -> ClosedRange<Int>? {
        guard itemCount > 0 else { return nil }
        let low = max(0, min(startIndex, endIndex))
        let high = min(itemCount - 1, max(startIndex, endIndex))
        guard low <= high else { return nil }
        return low...high
    }
}
