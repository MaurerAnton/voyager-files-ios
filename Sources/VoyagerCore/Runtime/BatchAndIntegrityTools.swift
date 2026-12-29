// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public enum BatchRenameEngine {
    public struct Rule: Equatable, Codable, Sendable {
        public var findText: String
        public var replaceText: String
        public var useRegex: Bool
        public var caseSensitive: Bool
        public var addPrefix: String
        public var addSuffix: String
        public var newIndexStart: Int?
        public var zeroPadWidth: Int

        public init(
            findText: String = "",
            replaceText: String = "",
            useRegex: Bool = false,
            caseSensitive: Bool = true,
            addPrefix: String = "",
            addSuffix: String = "",
            newIndexStart: Int? = nil,
            zeroPadWidth: Int = 2
        ) {
            self.findText = findText
            self.replaceText = replaceText
            self.useRegex = useRegex
            self.caseSensitive = caseSensitive
            self.addPrefix = addPrefix
            self.addSuffix = addSuffix
            self.newIndexStart = newIndexStart
            self.zeroPadWidth = zeroPadWidth
        }
    }

    public struct RenamePreview: Identifiable, Equatable, Sendable {
        public var id: String { originalPath }
        public let originalPath: String
        public let originalName: String
        public let proposedName: String
        public let isValid: Bool
        public let validationMessage: String?

        public var willChange: Bool {
            originalName != proposedName && isValid
        }
    }

    public static func preview(files: [FileItem], rule: Rule) -> [RenamePreview] {
        files.enumerated().map { index, file in
            let nsName = file.name as NSString
            let ext = file.isDirectory ? "" : nsName.pathExtension
            let stem = file.isDirectory ? file.name : nsName.deletingPathExtension

            var transformedStem = stem
            if !rule.findText.isEmpty {
                transformedStem = applyReplacement(to: transformedStem, rule: rule)
            }
            if let start = rule.newIndexStart {
                let number = start + index
                let padded = String(format: "%0\(max(1, rule.zeroPadWidth))d", number)
                transformedStem = "\(transformedStem) \(padded)"
            }
            transformedStem = "\(rule.addPrefix)\(transformedStem)\(rule.addSuffix)"

            let proposed: String
            if ext.isEmpty || file.isDirectory {
                proposed = transformedStem
            } else {
                proposed = "\(transformedStem).\(ext)"
            }

            switch FileNameValidator.validate(proposed) {
            case .valid(let validName):
                return RenamePreview(
                    originalPath: file.path,
                    originalName: file.name,
                    proposedName: validName,
                    isValid: true,
                    validationMessage: nil
                )
            case .invalid(let message):
                return RenamePreview(
                    originalPath: file.path,
                    originalName: file.name,
                    proposedName: proposed,
                    isValid: false,
                    validationMessage: message
                )
            }
        }
    }

    private static func applyReplacement(to stem: String, rule: Rule) -> String {
        if rule.useRegex {
            let options: NSRegularExpression.Options = rule.caseSensitive ? [] : [.caseInsensitive]
            guard let regex = try? NSRegularExpression(pattern: rule.findText, options: options) else {
                return stem
            }
            let range = NSRange(stem.startIndex..<stem.endIndex, in: stem)
            return regex.stringByReplacingMatches(in: stem, options: [], range: range, withTemplate: rule.replaceText)
        }
        let options: String.CompareOptions = rule.caseSensitive ? [] : [.caseInsensitive]
        return stem.replacingOccurrences(of: rule.findText, with: rule.replaceText, options: options)
    }

    public static func detectCollisions(_ previews: [RenamePreview]) -> Set<String> {
        var counts: [String: Int] = [:]
        for item in previews where item.isValid {
            counts[item.proposedName.lowercased(), default: 0] += 1
        }
        return Set(previews.filter { counts[$0.proposedName.lowercased(), default: 0] > 1 }.map(\.originalPath))
    }
}

public struct BookmarkTransferBundle: Equatable, Codable, Sendable {
    public static let currentSchemaVersion = 1
    public let schemaVersion: Int
    public let exportedAt: Int64
    public let bookmarks: [Bookmark]

    public init(
        schemaVersion: Int = BookmarkTransferBundle.currentSchemaVersion,
        exportedAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        bookmarks: [Bookmark]
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.bookmarks = bookmarks
    }
}

public enum BookmarkImportExporter {
    public static func exportJSON(bookmarks: [Bookmark]) throws -> Data {
        let bundle = BookmarkTransferBundle(bookmarks: bookmarks)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(bundle)
    }

    public static func importJSON(_ data: Data) throws -> [Bookmark] {
        let bundle = try JSONDecoder().decode(BookmarkTransferBundle.self, from: data)
        guard bundle.schemaVersion >= 1 && bundle.schemaVersion <= BookmarkTransferBundle.currentSchemaVersion else {
            throw FileProviderError.protocolError("Unsupported bookmark bundle version \(bundle.schemaVersion)")
        }
        return bundle.bookmarks.map { item in
            Bookmark(
                id: 0,
                name: item.name,
                path: PathUtilities.normalize(item.path),
                source: item.source,
                connectionId: item.connectionId,
                createdAt: item.createdAt,
                lastUsedAt: 0
            )
        }
    }

    public static func mergeImported(_ imported: [Bookmark], into existing: [Bookmark]) -> (merged: [Bookmark], addedCount: Int) {
        var seen = Set(existing.map { "\($0.source.rawValue)|\($0.path)|\($0.connectionId ?? 0)" })
        var result = existing
        var added = 0
        for item in imported {
            let key = "\(item.source.rawValue)|\(item.path)|\(item.connectionId ?? 0)"
            if seen.insert(key).inserted {
                result.append(item)
                added += 1
            }
        }
        return (result, added)
    }
}

public struct IntegrityManifestEntry: Identifiable, Equatable, Codable, Sendable {
    public var id: String { relativePath }
    public let relativePath: String
    public let size: Int64
    public let modifiedTimestamp: TimeInterval
    public let sha256: String

    public init(relativePath: String, size: Int64, modifiedTimestamp: TimeInterval, sha256: String) {
        self.relativePath = relativePath
        self.size = size
        self.modifiedTimestamp = modifiedTimestamp
        self.sha256 = sha256
    }
}

public struct IntegrityManifest: Equatable, Codable, Sendable {
    public static let formatIdentifier = "voyager-integrity-manifest-v1"
    public let format: String
    public let createdAt: TimeInterval
    public let rootName: String
    public let entries: [IntegrityManifestEntry]

    public init(rootName: String, entries: [IntegrityManifestEntry], createdAt: TimeInterval = Date().timeIntervalSinceReferenceDate) {
        self.format = IntegrityManifest.formatIdentifier
        self.createdAt = createdAt
        self.rootName = rootName
        self.entries = entries.sorted { $0.relativePath < $1.relativePath }
    }

    public var totalBytes: Int64 {
        entries.reduce(0) { $0 + $1.size }
    }
}

public struct IntegrityVerificationReport: Equatable, Sendable {
    public let verifiedCount: Int
    public let modifiedPaths: [String]
    public let missingPaths: [String]
    public let unexpectedPaths: [String]

    public var isIntact: Bool {
        modifiedPaths.isEmpty && missingPaths.isEmpty
    }
}

public enum FileIntegrityManifestService {
    public static func buildManifest(provider: FileProvider, directory: String, rootName: String) async throws -> IntegrityManifest {
        var entries: [IntegrityManifestEntry] = []
        try await collectEntries(provider: provider, directory: directory, prefix: "", entries: &entries)
        return IntegrityManifest(rootName: rootName, entries: entries)
    }

    private static func collectEntries(
        provider: FileProvider,
        directory: String,
        prefix: String,
        entries: inout [IntegrityManifestEntry]
    ) async throws {
        let children = try await provider.listFiles(path: directory)
        for child in children.sorted(by: { $0.name < $1.name }) {
            let rel = prefix.isEmpty ? child.name : "\(prefix)/\(child.name)"
            if child.isDirectory {
                try await collectEntries(provider: provider, directory: child.path, prefix: rel, entries: &entries)
            } else {
                let data = try await provider.readData(path: child.path)
                entries.append(IntegrityManifestEntry(
                    relativePath: rel,
                    size: Int64(data.count),
                    modifiedTimestamp: child.lastModified.timeIntervalSince1970,
                    sha256: ChecksumVerificationEngine.sha256Hex(for: data)
                ))
            }
        }
    }

    public static func verifyManifest(
        _ manifest: IntegrityManifest,
        provider: FileProvider,
        directory: String
    ) async throws -> IntegrityVerificationReport {
        let current = try await buildManifest(provider: provider, directory: directory, rootName: manifest.rootName)
        let expectedByPath = Dictionary(uniqueKeysWithValues: manifest.entries.map { ($0.relativePath, $0) })
        let actualByPath = Dictionary(uniqueKeysWithValues: current.entries.map { ($0.relativePath, $0) })

        var verified = 0
        var modified: [String] = []
        var missing: [String] = []
        var unexpected: [String] = []

        for (path, expected) in expectedByPath {
            guard let actual = actualByPath[path] else {
                missing.append(path)
                continue
            }
            if actual.size == expected.size && actual.sha256 == expected.sha256 {
                verified += 1
            } else {
                modified.append(path)
            }
        }
        for path in actualByPath.keys where expectedByPath[path] == nil {
            unexpected.append(path)
        }
        return IntegrityVerificationReport(
            verifiedCount: verified,
            modifiedPaths: modified.sorted(),
            missingPaths: missing.sorted(),
            unexpectedPaths: unexpected.sorted()
        )
    }

    public static func encodeManifest(_ manifest: IntegrityManifest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(manifest)
    }

    public static func decodeManifest(_ data: Data) throws -> IntegrityManifest {
        let manifest = try JSONDecoder().decode(IntegrityManifest.self, from: data)
        guard manifest.format == IntegrityManifest.formatIdentifier else {
            throw FileProviderError.protocolError("Unsupported integrity manifest format")
        }
        return manifest
    }
}

public struct NavigationHistoryEntry: Identifiable, Equatable, Codable, Sendable {
    public var id: String { "\(source.rawValue)|\(connectionId ?? 0)|\(path)" }
    public let path: String
    public let source: FileSource
    public let connectionId: Int64?
    public var visitCount: Int
    public var lastVisitedAt: TimeInterval

    public init(path: String, source: FileSource, connectionId: Int64?, visitCount: Int = 1, lastVisitedAt: TimeInterval = Date().timeIntervalSinceReferenceDate) {
        self.path = path
        self.source = source
        self.connectionId = connectionId
        self.visitCount = visitCount
        self.lastVisitedAt = lastVisitedAt
    }
}

public final class NavigationHistoryStore: @unchecked Sendable {
    private let storageURL: URL
    private let maxEntries: Int
    private let lock = NSLock()
    private var entries: [NavigationHistoryEntry] = []

    public init(storageURL: URL, maxEntries: Int = 200) {
        self.storageURL = storageURL
        self.maxEntries = max(1, maxEntries)
        load()
    }

    public func recordVisit(path: String, source: FileSource, connectionId: Int64?, at time: TimeInterval = Date().timeIntervalSinceReferenceDate) {
        let normalized = BrowserNavigationBounds.normalizePath(path)
        lock.lock()
        defer { lock.unlock() }
        if let idx = entries.firstIndex(where: { $0.path == normalized && $0.source == source && $0.connectionId == connectionId }) {
            entries[idx].visitCount += 1
            entries[idx].lastVisitedAt = time
        } else {
            entries.append(NavigationHistoryEntry(
                path: normalized,
                source: source,
                connectionId: connectionId,
                visitCount: 1,
                lastVisitedAt: time
            ))
        }
        entries.sort { $0.lastVisitedAt > $1.lastVisitedAt }
        if entries.count > maxEntries {
            entries = Array(entries.prefix(maxEntries))
        }
        persistLocked()
    }

    public func recentEntries(limit: Int = 10) -> [NavigationHistoryEntry] {
        lock.lock()
        defer { lock.unlock() }
        return Array(entries.prefix(max(0, limit)))
    }

    public func frequentEntries(limit: Int = 10) -> [NavigationHistoryEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entries.sorted { lhs, rhs in
            if lhs.visitCount != rhs.visitCount { return lhs.visitCount > rhs.visitCount }
            return lhs.lastVisitedAt > rhs.lastVisitedAt
        }.prefix(max(0, limit)).map { $0 }
    }

    public func suggestions(for prefix: String, limit: Int = 8) -> [NavigationHistoryEntry] {
        let lower = prefix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        lock.lock()
        defer { lock.unlock() }
        let filtered = lower.isEmpty ? entries : entries.filter { $0.path.lowercased().contains(lower) }
        return Array(filtered.prefix(max(0, limit)))
    }

    public func clear() {
        lock.lock()
        entries.removeAll()
        persistLocked()
        lock.unlock()
    }

    private func load() {
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([NavigationHistoryEntry].self, from: data) else {
            entries = []
            return
        }
        entries = decoded
    }

    private func persistLocked() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: storageURL, options: .atomic)
    }
}

public enum StorageCleanupAdvisor {
    public struct Recommendation: Identifiable, Equatable, Sendable {
        public var id: String { "\(category)-\(path)" }
        public let category: String
        public let path: String
        public let reclaimableBytes: Int64
        public let reason: String
    }

    public static func recommend(from analysis: StorageAnalysis) -> [Recommendation] {
        var items: [Recommendation] = []
        for (review, files) in analysis.reviews {
            guard !files.isEmpty else { continue }
            let total = files.reduce(Int64(0)) { $0 + $1.size }
            items.append(Recommendation(
                category: review.label,
                path: files.first?.path ?? "/",
                reclaimableBytes: total,
                reason: "\(files.count) file(s) matched \(review.label.lowercased())"
            ))
        }
        return items.sorted { $0.reclaimableBytes > $1.reclaimableBytes }
    }
}

public enum PermissionsFormatter {
    public static func formatMode(_ octal: String) -> String {
        guard let value = Int(octal, radix: 8) else { return octal }
        let perms = ["---", "--x", "-w-", "-wx", "r--", "r-x", "rw-", "rwx"]
        let owner = perms[(value >> 6) & 7]
        let group = perms[(value >> 3) & 7]
        let other = perms[value & 7]
        return "\(owner)\(group)\(other)"
    }

    public static func describeOctal(_ permissions: String?) -> String {
        guard let permissions, !permissions.isEmpty else { return "Unknown permissions" }
        return "\(permissions) (\(formatMode(permissions)))"
    }
}
