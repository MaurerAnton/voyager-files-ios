// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public struct Bookmark: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: Int64
    public var name: String
    public var path: String
    public var source: FileSource
    public var connectionId: Int64?
    public var createdAt: Int64
    public var lastUsedAt: Int64

    public init(
        id: Int64 = 0,
        name: String,
        path: String,
        source: FileSource = .local,
        connectionId: Int64? = nil,
        createdAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        lastUsedAt: Int64 = 0
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.source = source
        self.connectionId = connectionId
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
    }
}

public struct TrashEntry: Identifiable, Equatable, Hashable, Codable, Sendable {
    public let id: String
    public let originalPath: String
    public let displayName: String
    public let isDirectory: Bool
    public let deletedAt: Int64
    public let entryDirectoryPath: String
    public let payloadPath: String

    public init(
        id: String,
        originalPath: String,
        displayName: String,
        isDirectory: Bool,
        deletedAt: Int64,
        entryDirectoryPath: String,
        payloadPath: String
    ) {
        self.id = id
        self.originalPath = originalPath
        self.displayName = displayName
        self.isDirectory = isDirectory
        self.deletedAt = deletedAt
        self.entryDirectoryPath = entryDirectoryPath
        self.payloadPath = payloadPath
    }

    public var entryDirectory: URL {
        URL(fileURLWithPath: entryDirectoryPath)
    }

    public var payload: URL {
        URL(fileURLWithPath: payloadPath)
    }

    public func previewFile() -> FileItem {
        let attrs = try? FileManager.default.attributesOfItem(atPath: payloadPath)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let modDate = (attrs?[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: Double(deletedAt) / 1000.0)
        return FileItem(
            name: displayName,
            path: payloadPath,
            isDirectory: isDirectory,
            size: size,
            lastModified: modDate,
            source: .local
        )
    }
}

public enum HomeSection: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case storage = "STORAGE"
    case storageAnalysis = "STORAGE_ANALYSIS"
    case activeSessions = "ACTIVE_SESSIONS"
    case quickAccess = "QUICK_ACCESS"
    case recentFiles = "RECENT_FILES"
    case remoteConnections = "REMOTE_CONNECTIONS"
    case bookmarks = "BOOKMARKS"
    case folders = "FOLDERS"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .storage: return "Storage"
        case .storageAnalysis: return "Manage storage"
        case .activeSessions: return "Active sessions"
        case .quickAccess: return "Quick access"
        case .recentFiles: return "Recent files"
        case .remoteConnections: return "Remote connections"
        case .bookmarks: return "Bookmarks"
        case .folders: return "Folders"
        }
    }
}

public struct HomeLayout: Equatable, Codable, Sendable {
    public var sectionOrder: [HomeSection]
    public var hiddenSections: Set<HomeSection>

    public init(
        sectionOrder: [HomeSection] = HomeSection.allCases,
        hiddenSections: Set<HomeSection> = []
    ) {
        let normalized = HomeLayout.normalizeOrder(sectionOrder)
        self.sectionOrder = normalized
        self.hiddenSections = hiddenSections.intersection(Set(normalized))
    }

    public static let defaultLayout = HomeLayout()

    public var visibleSections: [HomeSection] {
        sectionOrder.filter { !hiddenSections.contains($0) }
    }

    public var persistedOrder: String {
        sectionOrder.map(\.rawValue).joined(separator: ",")
    }

    public var persistedHidden: String {
        sectionOrder.filter { hiddenSections.contains($0) }.map(\.rawValue).joined(separator: ",")
    }

    public func withVisibility(section: HomeSection, visible: Bool) -> HomeLayout {
        var nextHidden = hiddenSections
        if visible {
            nextHidden.remove(section)
        } else {
            nextHidden.insert(section)
        }
        return HomeLayout(sectionOrder: sectionOrder, hiddenSections: nextHidden)
    }

    public func move(section: HomeSection, offset: Int) -> HomeLayout {
        guard let currentIndex = sectionOrder.firstIndex(of: section) else { return self }
        let targetIndex = max(0, min(sectionOrder.count - 1, currentIndex + offset))
        if targetIndex == currentIndex { return self }
        var reordered = sectionOrder
        reordered.remove(at: currentIndex)
        reordered.insert(section, at: targetIndex)
        return HomeLayout(sectionOrder: reordered, hiddenSections: hiddenSections)
    }

    public static func fromPersisted(order: String?, hidden: String?) -> HomeLayout {
        let parsedOrder = parseSections(order)
        let normalized = normalizeOrder(parsedOrder)
        let hiddenSet = Set(parseSections(hidden))
        return HomeLayout(sectionOrder: normalized, hiddenSections: hiddenSet)
    }

    private static func normalizeOrder(_ order: [HomeSection]) -> [HomeSection] {
        var result: [HomeSection] = []
        for section in order where !result.contains(section) {
            result.append(section)
        }
        for section in HomeSection.allCases where !result.contains(section) {
            result.append(section)
        }
        return result
    }

    private static func parseSections(_ value: String?) -> [HomeSection] {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }
        return value.split(separator: ",").compactMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return HomeSection(rawValue: trimmed)
        }
    }
}

public enum SearchBarMode: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case top = "TOP"
    case compact = "COMPACT"
    case bottom = "BOTTOM"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .top: return "Top bar"
        case .compact: return "Compact"
        case .bottom: return "Bottom bar"
        }
    }

    public static func fromName(_ name: String?) -> SearchBarMode {
        guard let name, let mode = SearchBarMode(rawValue: name) else {
            return .top
        }
        return mode
    }
}

public enum SessionAutoCloseTimeout: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case fiveMinutes = "FIVE_MINUTES"
    case fifteenMinutes = "FIFTEEN_MINUTES"
    case thirtyMinutes = "THIRTY_MINUTES"
    case oneHour = "ONE_HOUR"

    public var id: String { rawValue }

    public var minutes: Int {
        switch self {
        case .fiveMinutes: return 5
        case .fifteenMinutes: return 15
        case .thirtyMinutes: return 30
        case .oneHour: return 60
        }
    }

    public var durationMillis: Int64 {
        Int64(minutes) * 60_000
    }

    public var label: String {
        switch self {
        case .fiveMinutes: return "5 minutes"
        case .fifteenMinutes: return "15 minutes"
        case .thirtyMinutes: return "30 minutes"
        case .oneHour: return "1 hour"
        }
    }

    public static func fromName(_ name: String?) -> SessionAutoCloseTimeout {
        guard let name, let option = SessionAutoCloseTimeout(rawValue: name) else {
            return .fifteenMinutes
        }
        return option
    }
}

public struct StorageInfo: Equatable, Codable, Sendable {
    public let totalBytes: Int64
    public let usedBytes: Int64
    public let availableBytes: Int64

    public init(totalBytes: Int64, usedBytes: Int64, availableBytes: Int64) {
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.availableBytes = availableBytes
    }

    public var usageFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))
    }
}

public struct StorageVolumeInfo: Equatable, Hashable, Codable, Sendable, Identifiable {
    public static let stateMounted = "mounted"
    public static let stateMountedReadOnly = "mounted_ro"
    public static let stateUnmounted = "unmounted"

    public var id: String { path ?? description }
    public let description: String
    public let path: String?
    public let isPrimary: Bool
    public let isRemovable: Bool
    public let state: String

    public init(
        description: String,
        path: String?,
        isPrimary: Bool,
        isRemovable: Bool,
        state: String
    ) {
        self.description = description
        self.path = path
        self.isPrimary = isPrimary
        self.isRemovable = isRemovable
        self.state = state
    }

    public var isAvailable: Bool {
        guard let path, !path.isEmpty else { return false }
        return state == StorageVolumeInfo.stateMounted || state == StorageVolumeInfo.stateMountedReadOnly
    }

    public var isReadOnly: Bool {
        state == StorageVolumeInfo.stateMountedReadOnly
    }

    public var statusLabel: String? {
        if !isAvailable { return "Unavailable" }
        if isReadOnly { return "Read-only" }
        return nil
    }
}

public struct StorageDirectory: Equatable, Hashable, Sendable, Identifiable {
    public var id: String { path }
    public let name: String
    public let path: String

    public init(name: String, path: String) {
        self.name = name
        self.path = path
    }
}

public enum StorageVolumeMerger {
    public static func merge(
        platformVolumes: [StorageVolumeInfo],
        fallbackPaths: [String],
        primaryPath: String,
        internalLabel: String = "Internal storage",
        externalLabel: (Int) -> String = { "External storage \($0)" }
    ) -> [StorageVolumeInfo] {
        let normalizedPrimary = normalizePath(primaryPath)
        var byPath: [String: StorageVolumeInfo] = [:]
        var pathOrder: [String] = []
        var withoutPath: [StorageVolumeInfo] = []

        for volume in platformVolumes {
            if let path = volume.path {
                let norm = normalizePath(path)
                if byPath[norm] == nil {
                    byPath[norm] = volume
                    pathOrder.append(norm)
                }
            } else {
                withoutPath.append(volume)
            }
        }

        var externalIndex = byPath.values.filter { !$0.isPrimary }.count
        var seenFallback = Set<String>()
        for raw in fallbackPaths {
            let path = normalizePath(raw)
            if path.isEmpty || seenFallback.contains(path) { continue }
            seenFallback.insert(path)
            if byPath[path] != nil { continue }
            let isPrimary = path == normalizedPrimary
            if !isPrimary { externalIndex += 1 }
            byPath[path] = StorageVolumeInfo(
                description: isPrimary ? internalLabel : externalLabel(externalIndex),
                path: path,
                isPrimary: isPrimary,
                isRemovable: !isPrimary,
                state: StorageVolumeInfo.stateMounted
            )
            pathOrder.append(path)
        }

        let withPaths = pathOrder.compactMap { byPath[$0] }
        return (withPaths + withoutPath).sorted { lhs, rhs in
            if lhs.isPrimary != rhs.isPrimary {
                return lhs.isPrimary
            }
            return lhs.description.lowercased() < rhs.description.lowercased()
        }
    }

    private static func normalizePath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var stripped = trimmed
        while stripped.count > 1 && stripped.hasSuffix("/") {
            stripped.removeLast()
        }
        return stripped.isEmpty ? "/" : stripped
    }
}

public enum ThemePalette: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case system = "SYSTEM"
    case light = "LIGHT"
    case dark = "DARK"
    case blue = "BLUE"
    case teal = "TEAL"
    case green = "GREEN"
    case amber = "AMBER"
    case crimson = "CRIMSON"
    case violet = "VIOLET"
    case slate = "SLATE"
    case ocean = "OCEAN"
    case forest = "FOREST"
    case sunset = "SUNSET"
    case rose = "ROSE"
    case indigo = "INDIGO"
    case cyan = "CYAN"
    case lime = "LIME"
    case coral = "CORAL"
    case plum = "PLUM"
    case midnight = "MIDNIGHT"
    case sand = "SAND"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .system: return "System default"
        case .light: return "Light"
        case .dark: return "Dark"
        case .blue: return "Blue"
        case .teal: return "Teal"
        case .green: return "Green"
        case .amber: return "Amber"
        case .crimson: return "Crimson"
        case .violet: return "Violet"
        case .slate: return "Slate"
        case .ocean: return "Ocean"
        case .forest: return "Forest"
        case .sunset: return "Sunset"
        case .rose: return "Rose"
        case .indigo: return "Indigo"
        case .cyan: return "Cyan"
        case .lime: return "Lime"
        case .coral: return "Coral"
        case .plum: return "Plum"
        case .midnight: return "Midnight"
        case .sand: return "Sand"
        }
    }

    public var isDarkPreferred: Bool {
        switch self {
        case .dark, .violet, .slate, .ocean, .forest, .indigo, .midnight, .plum:
            return true
        default:
            return false
        }
    }
}

public enum RemoteDownloadBehavior: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case ask = "ASK"
    case alwaysStream = "STREAM"
    case alwaysDownload = "DOWNLOAD"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .ask: return "Ask before downloading"
        case .alwaysStream: return "Open directly when supported"
        case .alwaysDownload: return "Always download locally"
        }
    }
}

public struct AppSettings: Equatable, Codable, Sendable {
    public var searchBarMode: SearchBarMode
    public var themePalette: ThemePalette
    public var homeLayout: HomeLayout
    public var remoteDownloadBehavior: RemoteDownloadBehavior
    public var showHiddenFiles: Bool
    public var duplicateExcludedFolders: [String]
    public var sessionAutoCloseTimeout: SessionAutoCloseTimeout
    public var autoCloseIdleSessions: Bool

    public init(
        searchBarMode: SearchBarMode = .top,
        themePalette: ThemePalette = .system,
        homeLayout: HomeLayout = .defaultLayout,
        remoteDownloadBehavior: RemoteDownloadBehavior = .ask,
        showHiddenFiles: Bool = false,
        duplicateExcludedFolders: [String] = [],
        sessionAutoCloseTimeout: SessionAutoCloseTimeout = .fifteenMinutes,
        autoCloseIdleSessions: Bool = false
    ) {
        self.searchBarMode = searchBarMode
        self.themePalette = themePalette
        self.homeLayout = homeLayout
        self.remoteDownloadBehavior = remoteDownloadBehavior
        self.showHiddenFiles = showHiddenFiles
        self.duplicateExcludedFolders = duplicateExcludedFolders
        self.sessionAutoCloseTimeout = sessionAutoCloseTimeout
        self.autoCloseIdleSessions = autoCloseIdleSessions
    }
}
