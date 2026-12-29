// SPDX-License-Identifier: GPL-3.0-only

import CryptoKit
import Foundation

public struct DuplicateFile: Equatable, Hashable, Codable, Sendable {
    public let path: String
    public let size: Int64
    public let modifiedTimestamp: TimeInterval
    public let fileKey: String?

    public init(path: String, size: Int64, modifiedTimestamp: TimeInterval, fileKey: String?) {
        self.path = path
        self.size = size
        self.modifiedTimestamp = modifiedTimestamp
        self.fileKey = fileKey
    }

    public func snapshot() -> FileItem {
        FileItem(
            name: URL(fileURLWithPath: path).lastPathComponent,
            path: path,
            isDirectory: false,
            size: size,
            lastModified: Date(timeIntervalSince1970: modifiedTimestamp),
            source: .local,
            localIdentity: LocalFileIdentity(
                modifiedTimestamp: modifiedTimestamp,
                fileSize: size,
                fileKey: fileKey
            )
        )
    }
}

public struct DuplicateGroup: Identifiable, Equatable, Hashable, Codable, Sendable {
    public let hash: String
    public let files: [DuplicateFile]

    public var id: String {
        "\(files.first?.size ?? 0):\(hash)"
    }

    public var wastedBytes: Int64 {
        guard let first = files.first else { return 0 }
        return first.size * Int64(max(0, files.count - 1))
    }

    public init(hash: String, files: [DuplicateFile]) {
        self.hash = hash
        self.files = files.sorted { $0.path < $1.path }
    }
}

public struct DuplicateScan: Equatable, Sendable {
    public var groups: [DuplicateGroup] = []
    public var filesExamined: Int = 0
    public var unreadable: Int = 0
    public var missing: Int = 0
    public var changed: Int = 0
    public var linksSkipped: Int = 0
    public var excludedDirectories: Int = 0
    public var limited: Bool = false

    public init(
        groups: [DuplicateGroup] = [],
        filesExamined: Int = 0,
        unreadable: Int = 0,
        missing: Int = 0,
        changed: Int = 0,
        linksSkipped: Int = 0,
        excludedDirectories: Int = 0,
        limited: Bool = false
    ) {
        self.groups = groups
        self.filesExamined = filesExamined
        self.unreadable = unreadable
        self.missing = missing
        self.changed = changed
        self.linksSkipped = linksSkipped
        self.excludedDirectories = excludedDirectories
        self.limited = limited
    }

    public var totalReclaimableBytes: Int64 {
        groups.reduce(0) { $0 + $1.wastedBytes }
    }
}

public struct DuplicateScanProgress: Equatable, Sendable {
    public let examined: Int
    public let hashingPath: String?

    public init(examined: Int, hashingPath: String? = nil) {
        self.examined = examined
        self.hashingPath = hashingPath
    }
}

public struct DuplicateRemovalResult: Equatable, Sendable {
    public let removed: Set<String>
    public let failures: [String: String]

    public init(removed: Set<String>, failures: [String: String]) {
        self.removed = removed
        self.failures = failures
    }
}

public final class DuplicateScanner: @unchecked Sendable {
    public static let defaultExcludedDirectoryKeywords: Set<String> = [".trash", ".recycle"]
    private let maximumFiles: Int

    public init(maximumFiles: Int = 100_000) {
        self.maximumFiles = max(1, maximumFiles)
    }

    public func scan(
        root: URL,
        excludedDirectoryKeywords: Set<String> = DuplicateScanner.defaultExcludedDirectoryKeywords,
        cancellation: TransferCancellation? = nil,
        onProgress: (DuplicateScanProgress) -> Void = { _ in }
    ) async throws -> DuplicateScan {
        let fileManager = FileManager.default
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDir),
              isDir.boolValue,
              fileManager.isReadableFile(atPath: root.path) else {
            throw FileProviderError.permissionDenied("The selected folder is no longer readable.")
        }
        let canonicalRoot = (root.path as NSString).resolvingSymlinksInPath
        if canonicalRoot.split(separator: "/").contains(where: { $0 == LocalTrashManager.trashDirectoryName }) {
            throw FileProviderError.invalidPath("Restore files from Trash before scanning them.")
        }
        let exclusions = excludedDirectoryKeywords.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        func isExcluded(_ name: String) -> Bool {
            exclusions.contains { name.range(of: $0, options: .caseInsensitive) != nil }
        }
        if isExcluded(root.lastPathComponent) {
            return DuplicateScan(excludedDirectories: 1)
        }

        var pending: [String] = [canonicalRoot]
        var candidates: [DuplicateFile] = []
        var seenKeys = Set<String>()
        var result = DuplicateScan()
        var entriesExamined: Int64 = 0

        while let dirPath = pending.popLast(), !result.limited {
            try cancellation?.throwIfCancelled()
            let dirURL = URL(fileURLWithPath: dirPath)
            do {
                let values = try dirURL.resourceValues(forKeys: [.isSymbolicLinkKey])
                if values.isSymbolicLink == true {
                    result.linksSkipped += 1
                    continue
                }
                let names = try fileManager.contentsOfDirectory(atPath: dirPath)
                for name in names {
                    try cancellation?.throwIfCancelled()
                    entriesExamined += 1
                    if entriesExamined > Int64(maximumFiles) * 2 {
                        result.limited = true
                        break
                    }
                    let childPath = URL(fileURLWithPath: dirPath).appendingPathComponent(name).path
                    let childURL = URL(fileURLWithPath: childPath)
                    do {
                        let attrs = try fileManager.attributesOfItem(atPath: childPath)
                        if let type = attrs[.type] as? FileAttributeType, type == .typeSymbolicLink {
                            result.linksSkipped += 1
                            continue
                        }
                        let resourceVals = try childURL.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .fileResourceIdentifierKey])
                        if resourceVals.isDirectory == true {
                            if name == LocalTrashManager.trashDirectoryName || isExcluded(name) {
                                result.excludedDirectories += 1
                            } else {
                                pending.append(childPath)
                            }
                        } else {
                            if candidates.count >= maximumFiles {
                                result.limited = true
                                break
                            }
                            let key = (resourceVals.fileResourceIdentifier as? CustomStringConvertible)?.description
                            if let key, !seenKeys.insert(key).inserted {
                                result.linksSkipped += 1
                            } else {
                                let size = Int64(resourceVals.fileSize ?? 0)
                                let mod = resourceVals.contentModificationDate?.timeIntervalSince1970 ?? 0
                                candidates.append(DuplicateFile(path: childPath, size: size, modifiedTimestamp: mod, fileKey: key))
                            }
                        }
                    } catch let err as NSError where err.domain == NSCocoaErrorDomain && err.code == NSFileReadNoSuchFileError {
                        result.missing += 1
                    } catch {
                        result.unreadable += 1
                    }
                }
            } catch let err as NSError where err.domain == NSCocoaErrorDomain && err.code == NSFileReadNoSuchFileError {
                result.missing += 1
            } catch {
                result.unreadable += 1
            }
            onProgress(DuplicateScanProgress(examined: candidates.count))
        }

        return try hashCandidates(candidates, initial: result, cancellation: cancellation, onProgress: onProgress)
    }

    public func scanIndexed(
        files: [FileItem],
        excludedDirectoryKeywords: Set<String> = DuplicateScanner.defaultExcludedDirectoryKeywords,
        sourceLimited: Bool = false,
        cancellation: TransferCancellation? = nil,
        onProgress: (DuplicateScanProgress) -> Void = { _ in }
    ) async throws -> DuplicateScan {
        let exclusions = excludedDirectoryKeywords.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var excludedDirs = Set<String>()
        var seenPaths = Set<String>()
        var eligible: [FileItem] = []

        for file in files {
            try cancellation?.throwIfCancelled()
            guard !file.isDirectory else { continue }
            let parentPath = PathUtilities.parent(of: file.path)
            let parts = parentPath.split(separator: "/").map(String.init)
            var matchIndex: Int?
            for (idx, part) in parts.enumerated() {
                if part == LocalTrashManager.trashDirectoryName
                    || exclusions.contains(where: { part.range(of: $0, options: .caseInsensitive) != nil }) {
                    matchIndex = idx
                    break
                }
            }
            if let matchIndex {
                excludedDirs.insert("/" + parts.prefix(matchIndex + 1).joined(separator: "/"))
                continue
            }
            if seenPaths.insert(file.path).inserted {
                eligible.append(file)
            }
        }

        var sizeCounts: [Int64: Int] = [:]
        for file in eligible { sizeCounts[file.size, default: 0] += 1 }
        let matchingSizes = Set(sizeCounts.filter { $0.value > 1 }.map(\.key))

        var candidates: [DuplicateFile] = []
        var seenKeys = Set<String>()
        var result = DuplicateScan(
            excludedDirectories: excludedDirs.count,
            limited: sourceLimited || eligible.count > maximumFiles
        )

        for file in eligible.prefix(maximumFiles) {
            try cancellation?.throwIfCancelled()
            guard matchingSizes.contains(file.size) else { continue }
            let url = URL(fileURLWithPath: file.path)
            do {
                let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .fileResourceIdentifierKey])
                if values.isSymbolicLink == true {
                    result.linksSkipped += 1
                    continue
                }
                let actualSize = Int64(values.fileSize ?? 0)
                let mod = values.contentModificationDate?.timeIntervalSince1970 ?? 0
                let key = (values.fileResourceIdentifier as? CustomStringConvertible)?.description
                let currentId = LocalFileIdentity(modifiedTimestamp: mod, fileSize: actualSize, fileKey: key)
                if values.isRegularFile != true || actualSize != file.size
                    || abs(file.lastModified.timeIntervalSince1970 - mod) > 0.001
                    || (file.localIdentity != nil && currentId != file.localIdentity) {
                    result.changed += 1
                    continue
                }
                if let key {
                    if seenKeys.insert(key).inserted {
                        candidates.append(DuplicateFile(path: file.path, size: file.size, modifiedTimestamp: mod, fileKey: key))
                    } else {
                        result.linksSkipped += 1
                    }
                } else {
                    candidates.append(DuplicateFile(path: file.path, size: file.size, modifiedTimestamp: mod, fileKey: nil))
                }
            } catch let err as NSError where err.domain == NSCocoaErrorDomain && err.code == NSFileReadNoSuchFileError {
                result.missing += 1
            } catch {
                result.unreadable += 1
            }
        }

        var hashed = try hashCandidates(candidates, initial: result, cancellation: cancellation, onProgress: onProgress)
        hashed.filesExamined = min(eligible.count, maximumFiles)
        return hashed
    }

    private func hashCandidates(
        _ candidates: [DuplicateFile],
        initial: DuplicateScan,
        cancellation: TransferCancellation?,
        onProgress: (DuplicateScanProgress) -> Void
    ) throws -> DuplicateScan {
        var result = initial
        var groups: [DuplicateGroup] = []
        let groupedBySize = Dictionary(grouping: candidates, by: \.size).filter { $0.value.count > 1 }
        for (_, sameSize) in groupedBySize.sorted(by: { $0.key < $1.key }) {
            var hashes: [String: [DuplicateFile]] = [:]
            for file in sameSize {
                try cancellation?.throwIfCancelled()
                onProgress(DuplicateScanProgress(examined: candidates.count, hashingPath: file.path))
                do {
                    let digest = try hashUnchanged(file)
                    hashes[digest, default: []].append(file)
                } catch let error as DuplicateScanError {
                    switch error {
                    case .missing: result.missing += 1
                    case .changed: result.changed += 1
                    case .unreadable: result.unreadable += 1
                    }
                } catch {
                    result.unreadable += 1
                }
            }
            for (hash, files) in hashes where files.count > 1 {
                groups.append(DuplicateGroup(hash: hash, files: files))
            }
        }
        result.groups = groups.sorted { lhs, rhs in
            let lSize = lhs.files.first?.size ?? 0
            let rSize = rhs.files.first?.size ?? 0
            if lSize != rSize { return lSize > rSize }
            return lhs.hash < rhs.hash
        }
        result.filesExamined = candidates.count
        return result
    }

    public func verifyRemoval(group: DuplicateGroup, selected: Set<String>, candidate: DuplicateFile) throws {
        guard group.files.contains(candidate), selected.contains(candidate.path) else {
            throw FileProviderError.invalidPath("Select an item from the duplicate results.")
        }
        let keepers = group.files.filter { !selected.contains($0.path) }
        guard !keepers.isEmpty else {
            throw FileProviderError.invalidPath("Keep at least one copy of each file.")
        }
        var keeperFound = false
        for keeper in keepers {
            if let digest = try? hashUnchanged(keeper), digest == group.hash {
                keeperFound = true
                break
            }
        }
        if !keeperFound {
            throw FileProviderError.changedDuringOperation("The copy to keep changed or is unavailable. Scan again before removing files.")
        }
        guard (try? hashUnchanged(candidate)) == group.hash else {
            throw FileProviderError.changedDuringOperation("This file changed. Scan again before removing it.")
        }
    }

    public func hashFile(at path: String) throws -> String {
        let url = URL(fileURLWithPath: path)
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let mod = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = (attrs[.systemFileNumber] as? NSNumber)?.stringValue
        return try hashUnchanged(DuplicateFile(path: path, size: size, modifiedTimestamp: mod, fileKey: key))
    }

    private func hashUnchanged(_ file: DuplicateFile) throws -> String {
        let url = URL(fileURLWithPath: file.path)
        let attrs: [FileAttributeKey: Any]
        do {
            attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        } catch let err as NSError where err.domain == NSCocoaErrorDomain && (err.code == NSFileReadNoSuchFileError || err.code == NSFileNoSuchFileError) {
            throw DuplicateScanError.missing
        } catch {
            throw DuplicateScanError.unreadable
        }
        guard let type = attrs[.type] as? FileAttributeType, type == .typeRegular else {
            throw DuplicateScanError.changed
        }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let mod = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        if size != file.size || abs(mod - file.modifiedTimestamp) > 0.001 {
            throw DuplicateScanError.changed
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw DuplicateScanError.unreadable
        }
        defer { try? handle.close() }

        var hasher = SHA256()
        var bytesRead: Int64 = 0
        while true {
            let chunk = try handle.read(upToCount: 64 * 1024) ?? Data()
            if chunk.isEmpty { break }
            bytesRead += Int64(chunk.count)
            if bytesRead > file.size { throw DuplicateScanError.changed }
            hasher.update(data: chunk)
        }
        if bytesRead != file.size { throw DuplicateScanError.changed }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

private enum DuplicateScanError: Error {
    case missing
    case changed
    case unreadable
}

public enum DuplicateRemoval {
    public static func removeVerified(
        groups: [DuplicateGroup],
        selected: Set<String>,
        scanner: DuplicateScanner = DuplicateScanner(),
        cancellation: TransferCancellation? = nil,
        remove: (String) async throws -> Void
    ) async throws -> DuplicateRemovalResult {
        guard !selected.isEmpty else {
            throw FileProviderError.invalidPath("Select duplicate files to remove.")
        }
        let allPaths = Set(groups.flatMap { $0.files.map(\.path) })
        guard selected.isSubset(of: allPaths) else {
            throw FileProviderError.invalidPath("The selection no longer matches the scan. Scan again.")
        }
        if groups.contains(where: { group in group.files.allSatisfy { selected.contains($0.path) } }) {
            throw FileProviderError.invalidPath("Keep at least one copy of each file.")
        }
        var removed = Set<String>()
        var failures: [String: String] = [:]
        for group in groups {
            for file in group.files where selected.contains(file.path) {
                if let cancellation { try cancellation.throwIfCancelled() }
                do {
                    try scanner.verifyRemoval(group: group, selected: selected, candidate: file)
                    try await remove(file.path)
                    removed.insert(file.path)
                } catch {
                    failures[file.path] = (error as? LocalizedError)?.errorDescription ?? "File could not be removed."
                }
            }
        }
        return DuplicateRemovalResult(removed: removed, failures: failures)
    }
}
