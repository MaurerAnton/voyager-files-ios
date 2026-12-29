// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public enum StorageReview: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case oldMedia = "OLD_MEDIA"
    case archives = "ARCHIVES"
    case installers = "INSTALLERS"
    case oldDownloads = "OLD_DOWNLOADS"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .oldMedia: return "Old media"
        case .archives: return "Archives"
        case .installers: return "Installers"
        case .oldDownloads: return "Old downloads"
        }
    }
}

public struct StorageAnalysis: Equatable, Sendable {
    public let files: [FileItem]
    public let directories: [FileItem]
    public let reviews: [StorageReview: [FileItem]]
    private var cachedDirectoryTotals: [FileItem]?

    public init(
        files: [FileItem] = [],
        directories: [FileItem] = [],
        reviews: [StorageReview: [FileItem]] = [:]
    ) {
        self.files = files
        self.directories = directories
        self.reviews = reviews
        self.cachedDirectoryTotals = nil
    }

    public var largeFiles: [FileItem] {
        files.filter { $0.size >= 100 * 1024 * 1024 }
    }

    public var totalFileBytes: Int64 {
        files.reduce(0) { $0 + $1.size }
    }

    public mutating func computeLargestDirectories() -> [FileItem] {
        if let cached = cachedDirectoryTotals { return cached }
        var sizes: [String: Int64] = [:]
        for dir in directories {
            sizes[dir.path] = 0
        }
        for file in files {
            let parent = PathUtilities.parent(of: file.path)
            if sizes[parent] != nil {
                sizes[parent, default: 0] += file.size
            }
        }
        let sortedDirs = directories.sorted { $0.path.count > $1.path.count }
        for dir in sortedDirs {
            let parent = PathUtilities.parent(of: dir.path)
            if sizes[parent] != nil, let dirSize = sizes[dir.path] {
                sizes[parent, default: 0] += dirSize
            }
        }
        let result = directories.map { dir -> FileItem in
            FileItem(
                name: dir.name,
                path: dir.path,
                isDirectory: true,
                size: sizes[dir.path] ?? 0,
                lastModified: dir.lastModified,
                isHidden: dir.isHidden,
                permissions: dir.permissions,
                owner: dir.owner,
                source: dir.source,
                localIdentity: dir.localIdentity
            )
        }.sorted { lhs, rhs in
            if lhs.size != rhs.size { return lhs.size > rhs.size }
            return lhs.path < rhs.path
        }
        cachedDirectoryTotals = result
        return result
    }

    public func largestDirectories() -> [FileItem] {
        var copy = self
        return copy.computeLargestDirectories()
    }
}

public enum StorageAnalyzer {
    public static func summarize(entries: [FileItem], now: Date = Date()) -> StorageAnalysis {
        let directories = entries.filter(\.isDirectory)
        let files = entries.filter { !$0.isDirectory }.sorted { lhs, rhs in
            if lhs.size != rhs.size { return lhs.size > rhs.size }
            return lhs.path < rhs.path
        }
        let nowMillis = Int64(now.timeIntervalSince1970 * 1000)
        let ninetyDaysMs: Int64 = 90 * 24 * 60 * 60 * 1000
        let thirtyDaysMs: Int64 = 30 * 24 * 60 * 60 * 1000

        var reviews: [StorageReview: [FileItem]] = [:]
        for review in StorageReview.allCases {
            reviews[review] = files.filter { file in
                let modifiedMs = Int64(file.lastModified.timeIntervalSince1970 * 1000)
                switch review {
                case .oldMedia:
                    return modifiedMs < nowMillis - ninetyDaysMs && (file.isImage || file.isVideo || file.isAudio)
                case .archives:
                    return file.isArchive
                case .installers:
                    return file.isApk
                case .oldDownloads:
                    guard modifiedMs < nowMillis - thirtyDaysMs else { return false }
                    let components = URL(fileURLWithPath: file.path).deletingLastPathComponent().pathComponents
                    return components.contains { part in
                        let lower = part.lowercased()
                        return lower == "download" || lower == "downloads"
                    }
                }
            }
        }
        return StorageAnalysis(files: files, directories: directories, reviews: reviews)
    }
}

public struct CategoryBucket: Identifiable, Equatable, Sendable {
    public var id: FileTypeFilter { filter }
    public let filter: FileTypeFilter
    public let files: [FileItem]
    public let totalBytes: Int64

    public init(filter: FileTypeFilter, files: [FileItem]) {
        self.filter = filter
        self.files = files
        self.totalBytes = files.reduce(0) { $0 + $1.size }
    }
}

public enum StorageCategoryIndex {
    public static func categories(from files: [FileItem], sort: CategorySort = CategorySort()) -> [CategoryBucket] {
        let filters: [FileTypeFilter] = [.images, .videos, .audio, .documents, .archives, .apps]
        return filters.compactMap { filter in
            let matched = files.filter { filter.matches($0) }
            guard !matched.isEmpty else { return nil }
            return CategoryBucket(filter: filter, files: sort.applyTo(matched))
        }
    }

    public static func indexFiles(in rootURL: URL, showHidden: Bool = false, limit: Int = 100_000) -> [FileItem] {
        let fileManager = FileManager.default
        let keys: [URLResourceKey] = [
            .isDirectoryKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .isHiddenKey,
            .fileResourceIdentifierKey,
        ]
        guard let enumerator = fileManager.enumerator(at: rootURL, includingPropertiesForKeys: keys, options: []) else {
            return []
        }
        var items: [FileItem] = []
        while let url = enumerator.nextObject() as? URL {
            let name = url.lastPathComponent
            if name == LocalTrashManager.trashDirectoryName {
                enumerator.skipDescendants()
                continue
            }
            if name.hasPrefix(".") && !showHidden { continue }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            let isDir = values.isDirectory ?? false
            let size = isDir ? 0 : Int64(values.fileSize ?? 0)
            let modDate = values.contentModificationDate ?? Date()
            let hidden = values.isHidden ?? name.hasPrefix(".")
            if hidden && !showHidden { continue }
            let identity = LocalFileIdentity(
                modifiedTimestamp: modDate.timeIntervalSince1970,
                fileSize: size,
                fileKey: (values.fileResourceIdentifier as? CustomStringConvertible)?.description
            )
            items.append(FileItem(
                name: name,
                path: url.standardizedFileURL.path,
                isDirectory: isDir,
                size: size,
                lastModified: modDate,
                isHidden: hidden,
                source: .local,
                localIdentity: identity
            ))
            if items.count >= limit { break }
        }
        return items
    }
}

public struct SearchResultItem: Identifiable, Equatable, Sendable {
    public var id: String { file.path }
    public let file: FileItem
    public let parentDirectory: String

    public init(file: FileItem) {
        self.file = file
        self.parentDirectory = PathUtilities.parent(of: file.path)
    }
}

public enum SharedStorageSearch {
    public static func search(
        roots: [URL],
        query: String,
        showHidden: Bool = false,
        fileTypeFilter: FileTypeFilter = .all,
        sortBy: SortBy = .name,
        sortOrder: SortOrder = .ascending,
        limit: Int = 500
    ) -> [SearchResultItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let fileManager = FileManager.default
        let keys: [URLResourceKey] = [
            .isDirectoryKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .isHiddenKey,
            .fileResourceIdentifierKey,
        ]
        var results: [FileItem] = []
        for root in roots {
            guard let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: keys, options: []) else {
                continue
            }
            while let url = enumerator.nextObject() as? URL {
                let name = url.lastPathComponent
                if name == LocalTrashManager.trashDirectoryName {
                    enumerator.skipDescendants()
                    continue
                }
                if name.hasPrefix(".") && !showHidden { continue }
                guard name.range(of: trimmed, options: .caseInsensitive) != nil else { continue }
                guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
                let isDir = values.isDirectory ?? false
                let hidden = values.isHidden ?? name.hasPrefix(".")
                if hidden && !showHidden { continue }
                let size = isDir ? 0 : Int64(values.fileSize ?? 0)
                let modDate = values.contentModificationDate ?? Date()
                let item = FileItem(
                    name: name,
                    path: url.standardizedFileURL.path,
                    isDirectory: isDir,
                    size: size,
                    lastModified: modDate,
                    isHidden: hidden,
                    source: .local
                )
                if fileTypeFilter.matches(item) {
                    results.append(item)
                }
                if results.count >= limit { break }
            }
            if results.count >= limit { break }
        }
        let sorted = CategorySort(by: sortBy, order: sortOrder).applyTo(results)
        return sorted.map(SearchResultItem.init(file:))
    }
}
