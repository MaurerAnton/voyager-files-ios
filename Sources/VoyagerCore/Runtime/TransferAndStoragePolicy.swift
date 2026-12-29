// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public enum TransferPlanner {
    public struct ItemPlan: Equatable, Sendable {
        public let sourcePath: String
        public let destinationPath: String
        public let size: Int64
        public let isDirectory: Bool

        public init(sourcePath: String, destinationPath: String, size: Int64, isDirectory: Bool) {
            self.sourcePath = sourcePath
            self.destinationPath = destinationPath
            self.size = size
            self.isDirectory = isDirectory
        }
    }

    public static func buildPlan(
        items: [FileItem],
        destinationDirectory: String,
        replaceExisting: Bool
    ) -> [ItemPlan] {
        items.map { item in
            ItemPlan(
                sourcePath: item.path,
                destinationPath: PathUtilities.join(destinationDirectory, item.name),
                size: item.size,
                isDirectory: item.isDirectory
            )
        }
    }

    public static func conflicts(
        incomingItems: [FileItem],
        existingItems: [FileItem]
    ) -> [TransferConflict] {
        let existingByName = Dictionary(uniqueKeysWithValues: existingItems.map { ($0.name.lowercased(), $0) })
        return incomingItems.compactMap { incoming in
            guard let existing = existingByName[incoming.name.lowercased()] else { return nil }
            return TransferConflict(
                existingItem: existing,
                incomingName: incoming.name,
                destinationPath: existing.path
            )
        }
    }

    public static func uniqueName(
        for incomingName: String,
        existingNames: Set<String>
    ) -> String {
        let lowerExisting = Set(existingNames.map { $0.lowercased() })
        if !lowerExisting.contains(incomingName.lowercased()) {
            return incomingName
        }
        let ns = incomingName as NSString
        let ext = ns.pathExtension
        let stem = ns.deletingPathExtension
        var index = 1
        while index < 10_000 {
            let candidate = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            if !lowerExisting.contains(candidate.lowercased()) {
                return candidate
            }
            index += 1
        }
        return "\(stem)-\(UUID().uuidString).\(ext)"
    }
}

public enum ArchiveExtractionValidator {
    public static func shouldSkipOverwrite(
        entryPath: String,
        existingNamesInDirectory: Set<String>,
        caseInsensitiveFileSystem: Bool
    ) -> String? {
        let leaf = PathUtilities.fileName(of: entryPath)
        if caseInsensitiveFileSystem {
            let lower = existingNamesInDirectory.map { $0.lowercased() }
            if lower.contains(leaf.lowercased()) {
                return leaf
            }
        } else if existingNamesInDirectory.contains(leaf) {
            return leaf
        }
        return nil
    }

    public static func computeTotalEntriesRequired(_ entries: [String]) -> Int {
        entries.reduce(0) { count, raw in
            if (try? ArchiveEntryPath.parse(raw)) != nil { return count + 1 }
            return count
        }
    }
}

public final class ConnectionHealthTracker: @unchecked Sendable {
    private struct Entry {
        var consecutiveFailures: Int
        var lastFailureAt: Date?
        var lastSuccessAt: Date?
    }

    private let lock = NSLock()
    private var entries: [Int64: Entry] = [:]

    public init() {}

    public func recordSuccess(connectionId: Int64, at date: Date = Date()) {
        lock.lock()
        var entry = entries[connectionId] ?? Entry(consecutiveFailures: 0, lastFailureAt: nil, lastSuccessAt: nil)
        entry.consecutiveFailures = 0
        entry.lastSuccessAt = date
        entries[connectionId] = entry
        lock.unlock()
    }

    public func recordFailure(connectionId: Int64, at date: Date = Date()) {
        lock.lock()
        var entry = entries[connectionId] ?? Entry(consecutiveFailures: 0, lastFailureAt: nil, lastSuccessAt: nil)
        entry.consecutiveFailures += 1
        entry.lastFailureAt = date
        entries[connectionId] = entry
        lock.unlock()
    }

    public func consecutiveFailures(connectionId: Int64) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return entries[connectionId]?.consecutiveFailures ?? 0
    }

    public func shouldSuggestRetry(connectionId: Int64) -> Bool {
        consecutiveFailures(connectionId: connectionId) >= 3
    }

    public func reset(connectionId: Int64) {
        lock.lock()
        entries.removeValue(forKey: connectionId)
        lock.unlock()
    }
}

public enum WebDavSupportedMethods {
    public static let requiredReadMethods: Set<String> = ["PROPFIND", "GET"]
    public static let requiredWriteMethods: Set<String> = ["MKCOL", "PUT", "DELETE", "MOVE"]

    public static func supportsDirectStreaming(probe: WebDavRangeMetadata) -> Bool {
        probe.supportsRange && probe.contentLength >= 0
    }

    public static func buildMultistatusPropertyRequest() -> String {
        """
        <?xml version="1.0" encoding="utf-8" ?>
        <d:propfind xmlns:d="DAV:">
          <d:prop>
            <d:resourcename/>
            <d:displayname/>
            <d:getcontentlength/>
            <d:getlastmodified/>
            <d:getcontenttype/>
            <d:getetag/>
            <d:resourcetype/>
          </d:prop>
        </d:propfind>
        """
    }
}

public enum DuplicateScanLimits {
    public static let defaultMaximumFiles = 100_000
    public static let defaultChunkSize = 64 * 1024

    public static func shouldSkipDirectory(name: String, excludedKeywords: Set<String>) -> Bool {
        if name == LocalTrashManager.trashDirectoryName { return true }
        return excludedKeywords.contains { keyword in
            let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return false }
            return name.range(of: trimmed, options: .caseInsensitive) != nil
        }
    }
}

public enum TrashRetentionPolicy {
    public static func isExpired(entry: TrashEntry, nowMillis: Int64, retentionDays: Int = 30) -> Bool {
        let maxAgeMs = Int64(retentionDays) * 24 * 60 * 60 * 1000
        return (nowMillis - entry.deletedAt) > maxAgeMs
    }

    public static func totalPayloadSize(entries: [TrashEntry]) -> Int64 {
        let fm = FileManager.default
        return entries.reduce(0) { sum, entry in
            sum + LocalFileProvider().totalSize(ofDirectory: entry.payload)
        }
    }
}

public enum SessionAutoClosePolicy {
    public static func expiredSessions(
        sessions: [BrowserSession],
        now: Date,
        timeout: SessionAutoCloseTimeout,
        activeSessionId: String?
    ) -> [BrowserSession] {
        let cutoff = now.addingTimeInterval(-Double(timeout.minutes) * 60.0)
        return sessions.filter { session in
            session.id != activeSessionId && session.lastAccessedAt < cutoff
        }
    }
}

public enum RemoteDownloadPolicy {
    public static func shouldRequireConfirmation(
        file: FileItem,
        behavior: RemoteDownloadBehavior,
        webDavSupportsRange: Bool
    ) -> Bool {
        let action = RemoteFileTapAction.decide(
            file: file,
            behavior: behavior,
            webDavSupportsRange: webDavSupportsRange
        )
        return action == .askDownload || (action == .downloadAndOpen && file.source != .webdav)
    }

    public static func effectiveBehavior(
        configured: RemoteDownloadBehavior,
        file: FileItem,
        webDavSupportsRange: Bool
    ) -> RemoteFileTapAction {
        RemoteFileTapAction.decide(
            file: file,
            behavior: configured,
            webDavSupportsRange: webDavSupportsRange
        )
    }
}

public enum FileTypeGrouping {
    public static func primaryCategory(for file: FileItem) -> FileTypeFilter {
        if file.isDirectory { return .folders }
        if file.isImage { return .images }
        if file.isVideo { return .videos }
        if file.isAudio { return .audio }
        if file.isArchive { return .archives }
        if file.isApk { return .apps }
        if file.isText || FileMimeTypes.documentExtensions.contains(file.extensionName) {
            return .documents
        }
        return .all
    }

    public static func counts(in files: [FileItem]) -> [FileTypeFilter: Int] {
        var map: [FileTypeFilter: Int] = [:]
        for file in files {
            let category = primaryCategory(for: file)
            map[category, default: 0] += 1
        }
        return map
    }
}

public struct BreadcrumbSegment: Identifiable, Equatable, Sendable {
    public var id: String { path }
    public let title: String
    public let path: String
    public let isRoot: Bool

    public static func build(for path: String) -> [BreadcrumbSegment] {
        let crumbs = PathUtilities.breadcrumbs(for: path)
        return crumbs.enumerated().map { index, item in
            BreadcrumbSegment(
                title: item.title,
                path: item.path,
                isRoot: index == 0 && item.path == "/"
            )
        }
    }
}

public enum FileRowMetadataFormatter {
    public static func summary(for file: FileItem) -> String {
        if file.isDirectory {
            return "Folder"
        }
        let size = file.formattedSize
        let ext = file.extensionName.uppercased()
        if ext.isEmpty {
            return size
        }
        return "\(ext) · \(size)"
    }
}

public enum ConnectionQuickConnectParser {
    public static func parse(_ rawURI: String) -> RemoteConnection? {
        let trimmed = rawURI.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased() else {
            return nil
        }
        let proto: ConnectionProtocol
        switch scheme {
        case "sftp", "ssh": proto = .sftp
        case "ftp", "ftps": proto = .ftp
        case "smb": proto = .smb
        case "webdav", "dav", "http", "https": proto = .webdav
        default: return nil
        }
        guard let host = components.host, !host.isEmpty else { return nil }
        let port = components.port ?? proto.defaultPort
        let user = components.user ?? ""
        let pass = components.password ?? ""
        let path = components.path.isEmpty ? "/" : components.path
        let useTls = scheme == "ftps" || scheme == "https" || port == 443
        let name = host
        return RemoteConnection(
            name: name,
            connectionProtocol: proto,
            host: host,
            port: port,
            useTls: useTls,
            username: user,
            password: pass,
            remotePath: PathUtilities.normalize(path)
        )
    }
}

public enum StorageAnalysisHighlights {
    public static func topLargestFiles(_ analysis: StorageAnalysis, limit: Int = 10) -> [FileItem] {
        Array(analysis.files.prefix(max(0, limit)))
    }

    public static func totalReclaimableFromReviews(_ analysis: StorageAnalysis) -> Int64 {
        var seen = Set<String>()
        var total: Int64 = 0
        for items in analysis.reviews.values {
            for item in items where seen.insert(item.path).inserted {
                total += item.size
            }
        }
        return total
    }
}
