// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public enum RecentPeriod: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case today = "TODAY"
    case yesterday = "YESTERDAY"
    case thisWeek = "THIS_WEEK"
    case older = "OLDER"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .thisWeek: return "This week"
        case .older: return "Older"
        }
    }
}

public enum RecentFileDateGrouping {
    public static func period(
        for modified: Date,
        today: Date = Date(),
        calendar: Calendar = Calendar.current
    ) -> RecentPeriod {
        let modifiedDay = calendar.startOfDay(for: modified)
        let todayDay = calendar.startOfDay(for: today)
        if modifiedDay >= todayDay {
            return .today
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: todayDay),
           calendar.isDate(modifiedDay, inSameDayAs: yesterday) {
            return .yesterday
        }
        let weekday = calendar.component(.weekday, from: todayDay)
        let daysFromMonday = (weekday + 5) % 7
        if let monday = calendar.date(byAdding: .day, value: -daysFromMonday, to: todayDay),
           modifiedDay >= monday {
            return .thisWeek
        }
        return .older
    }

    public static func group(
        files: [FileItem],
        today: Date = Date(),
        calendar: Calendar = Calendar.current
    ) -> [(period: RecentPeriod, files: [FileItem])] {
        var buckets: [RecentPeriod: [FileItem]] = [:]
        for file in files {
            let p = period(for: file.lastModified, today: today, calendar: calendar)
            buckets[p, default: []].append(file)
        }
        return RecentPeriod.allCases.compactMap { period in
            guard let items = buckets[period], !items.isEmpty else { return nil }
            let sorted = items.sorted { lhs, rhs in
                if lhs.lastModified != rhs.lastModified {
                    return lhs.lastModified > rhs.lastModified
                }
                return lhs.path < rhs.path
            }
            return (period, sorted)
        }
    }

    public static func filter(files: [FileItem], query: String, folder: String?) -> [FileItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return files.filter { file in
            let matchesFolder: Bool
            if let folder {
                matchesFolder = URL(fileURLWithPath: file.path).deletingLastPathComponent().path == folder
            } else {
                matchesFolder = true
            }
            guard matchesFolder else { return false }
            if trimmed.isEmpty { return true }
            return file.name.range(of: trimmed, options: .caseInsensitive) != nil
        }
    }
}

public final class RecentFilesLoader: @unchecked Sendable {
    private let fileManager: FileManager

    public init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    public func loadRecentFiles(
        roots: [URL],
        showHidden: Bool,
        limit: Int = 5_000
    ) async -> [FileItem] {
        let resolvedRoots = roots.compactMap { url -> URL? in
            let real = (url.path as NSString).resolvingSymlinksInPath
            return URL(fileURLWithPath: real)
        }
        if resolvedRoots.isEmpty { return [] }

        var files: [FileItem] = []
        var seenPaths = Set<String>()
        let keys: [URLResourceKey] = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isHiddenKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .fileResourceIdentifierKey,
        ]

        for root in resolvedRoots {
            guard let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: keys,
                options: []
            ) else { continue }

            while let url = enumerator.nextObject() as? URL {
                let name = url.lastPathComponent
                if name == LocalTrashManager.trashDirectoryName {
                    enumerator.skipDescendants()
                    continue
                }
                let isHiddenSegment = url.pathComponents.contains { $0.hasPrefix(".") && $0 != "/" }
                if isHiddenSegment && !showHidden {
                    continue
                }
                guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
                if values.isRegularFile != true { continue }
                if !fileManager.isReadableFile(atPath: url.path) { continue }
                let normalizedPath = url.standardizedFileURL.path
                if seenPaths.contains(normalizedPath) { continue }
                if files.count >= limit { break }

                let size = Int64(values.fileSize ?? 0)
                let modDate = values.contentModificationDate ?? Date()
                let identity = LocalFileIdentity(
                    modifiedTimestamp: modDate.timeIntervalSince1970,
                    fileSize: size,
                    fileKey: (values.fileResourceIdentifier as? CustomStringConvertible)?.description
                )
                seenPaths.insert(normalizedPath)
                files.append(FileItem(
                    name: name,
                    path: normalizedPath,
                    isDirectory: false,
                    size: size,
                    lastModified: modDate,
                    isHidden: values.isHidden ?? isHiddenSegment,
                    source: .local,
                    localIdentity: identity
                ))
            }
        }

        return files.sorted { lhs, rhs in
            if lhs.lastModified != rhs.lastModified {
                return lhs.lastModified > rhs.lastModified
            }
            return lhs.path < rhs.path
        }
    }
}
