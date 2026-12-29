// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public final class LocalTrashManager: @unchecked Sendable {
    public static let trashDirectoryName = ".VoyagerTrash"
    private static let pendingPrefix = ".pending-"
    private static let metadataName = "metadata.properties"
    private static let payloadName = "payload"

    private let roots: [URL]
    private let clock: () -> Int64
    private let idGenerator: () -> String
    private let fileManager: FileManager

    public init(
        volumeRoots: [URL],
        fileManager: FileManager = .default,
        clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        idGenerator: @escaping () -> String = { UUID().uuidString }
    ) {
        self.fileManager = fileManager
        self.clock = clock
        self.idGenerator = idGenerator
        let resolved = volumeRoots.compactMap { url -> URL? in
            guard let canonical = Self.realURL(url) else { return nil }
            return canonical
        }
        var seen = Set<String>()
        var unique: [URL] = []
        for url in resolved where seen.insert(url.path).inserted {
            unique.append(url)
        }
        self.roots = unique.sorted { $0.path.count > $1.path.count }
    }

    public func moveToTrash(path: String) async throws -> TrashEntry {
        try await moveToTrash(path: path, expected: nil)
    }

    public func moveFileToTrash(_ file: FileItem) async throws -> TrashEntry {
        try await moveToTrash(path: file.path, expected: file)
    }

    private func moveToTrash(path: String, expected: FileItem?) async throws -> TrashEntry {
        let source: URL
        if let expected {
            source = try requireCurrentLocalFile(expected)
        } else {
            guard let canonical = realURL(URL(fileURLWithPath: path)) else {
                throw FileProviderError.invalidPath("Path unavailable: \(path)")
            }
            source = canonical
        }
        if !fileManager.fileExists(atPath: source.path) {
            throw FileProviderError.notFound("Item no longer exists: \(path)")
        }
        guard let root = rootFor(source: source) else {
            throw FileProviderError.permissionDenied("Trash is not available for this location")
        }
        let trashRoot = self.trashRoot(for: root)
        if isAtOrInside(source, directory: trashRoot) {
            throw FileProviderError.invalidPath("Items already in Trash cannot be moved to Trash")
        }
        if !fileManager.fileExists(atPath: trashRoot.path) {
            do {
                try fileManager.createDirectory(at: trashRoot, withIntermediateDirectories: true)
            } catch {
                throw FileProviderError.ioError("Could not create Trash on \(root.path)")
            }
        }

        let id = idGenerator()
        let deletedAt = clock()
        let pendingDirectory = trashRoot.appendingPathComponent("\(Self.pendingPrefix)\(id)", isDirectory: true)
        let finalDirectory = trashRoot.appendingPathComponent(id, isDirectory: true)
        if fileManager.fileExists(atPath: pendingDirectory.path) || fileManager.fileExists(atPath: finalDirectory.path) {
            throw FileProviderError.ioError("Could not allocate a unique Trash entry")
        }

        let payload = pendingDirectory.appendingPathComponent(Self.payloadName)
        let metadata = pendingDirectory.appendingPathComponent(Self.metadataName)
        let displayName = source.lastPathComponent
        let isDirectory = (try? source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false

        do {
            try fileManager.createDirectory(at: pendingDirectory, withIntermediateDirectories: false)
            try writeMetadata(
                metadataURL: metadata,
                id: id,
                originalPath: source.path,
                displayName: displayName,
                isDirectory: isDirectory,
                deletedAt: deletedAt
            )
            if let expected {
                _ = try requireCurrentLocalFile(expected)
                do {
                    try fileManager.moveItem(at: source, to: payload)
                } catch {
                    throw FileProviderError.ioError("Could not move the selected file to Trash")
                }
            } else {
                try movePath(source: source, target: payload)
            }
            do {
                try fileManager.moveItem(at: pendingDirectory, to: finalDirectory)
            } catch {
                try? movePath(source: payload, target: source)
                throw FileProviderError.ioError("Could not finalize Trash entry")
            }
        } catch {
            if !fileManager.fileExists(atPath: payload.path) {
                try? fileManager.removeItem(at: pendingDirectory)
            }
            throw error
        }

        guard let entry = readEntry(entryDirectory: finalDirectory, root: root) else {
            throw FileProviderError.ioError("Trash metadata could not be verified")
        }
        return entry
    }

    public func listEntries() async -> [TrashEntry] {
        var entries: [TrashEntry] = []
        for root in roots {
            let trashRoot = self.trashRoot(for: root)
            guard fileManager.fileExists(atPath: trashRoot.path) else { continue }
            recoverPendingEntries(trashRoot: trashRoot)
            let children = (try? fileManager.contentsOfDirectory(at: trashRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [])) ?? []
            for child in children {
                if child.lastPathComponent.hasPrefix(Self.pendingPrefix) { continue }
                if let entry = readEntry(entryDirectory: child, root: root) {
                    entries.append(entry)
                }
            }
        }
        return entries.sorted { $0.deletedAt > $1.deletedAt }
    }

    public func restore(entry: TrashEntry) async throws {
        let root = try rootForEntry(entry)
        guard let verified = readEntry(entryDirectory: entry.entryDirectory, root: root) else {
            throw FileProviderError.notFound("Trash entry is missing or damaged")
        }
        if verified.id != entry.id {
            throw FileProviderError.invalidPath("Trash entry does not match")
        }
        let target = URL(fileURLWithPath: verified.originalPath)
        if fileManager.fileExists(atPath: target.path) {
            throw FileProviderError.alreadyExists("\(verified.displayName) already exists in the original folder")
        }
        let parent = target.deletingLastPathComponent()
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: parent.path, isDirectory: &isDir) {
            if !isDir.boolValue {
                throw FileProviderError.alreadyExists("Original folder is blocked by a file")
            }
        } else {
            try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        }

        try movePath(source: verified.payload, target: target)
        try? fileManager.removeItem(at: verified.entryDirectory)
    }

    public func deletePermanently(entry: TrashEntry) async throws {
        let root = try rootForEntry(entry)
        guard let verified = readEntry(entryDirectory: entry.entryDirectory, root: root) else {
            throw FileProviderError.notFound("Trash entry is missing or damaged")
        }
        if verified.id != entry.id {
            throw FileProviderError.invalidPath("Trash entry does not match")
        }
        do {
            if fileManager.fileExists(atPath: verified.payloadPath) {
                try fileManager.removeItem(at: verified.payload)
            }
            if fileManager.fileExists(atPath: verified.entryDirectoryPath) {
                try fileManager.removeItem(at: verified.entryDirectory)
            }
        } catch {
            throw FileProviderError.ioError("Could not permanently delete \(verified.displayName)")
        }
    }

    public func empty() async throws -> Int {
        var removed = 0
        for root in roots {
            let trashRoot = self.trashRoot(for: root)
            guard fileManager.fileExists(atPath: trashRoot.path) else { continue }
            let children = (try? fileManager.contentsOfDirectory(at: trashRoot, includingPropertiesForKeys: nil, options: [])) ?? []
            for entry in children {
                do {
                    try fileManager.removeItem(at: entry)
                    removed += 1
                } catch {
                    throw FileProviderError.ioError("Could not remove \(entry.lastPathComponent) from Trash")
                }
            }
        }
        return removed
    }

    private func rootFor(source: URL) -> URL? {
        roots.first { root in
            source.path != root.path && isAtOrInside(source, directory: root)
        }
    }

    private func rootForEntry(_ entry: TrashEntry) throws -> URL {
        let dir = entry.entryDirectory.standardizedFileURL
        if let root = roots.first(where: { isAtOrInside(dir, directory: trashRoot(for: $0)) }) {
            return root
        }
        throw FileProviderError.permissionDenied("Trash entry is outside configured storage")
    }

    private func trashRoot(for root: URL) -> URL {
        root.appendingPathComponent(Self.trashDirectoryName, isDirectory: true)
    }

    private func readEntry(entryDirectory: URL, root: URL) -> TrashEntry? {
        guard let canonicalDirectory = realURL(entryDirectory) else { return nil }
        guard isAtOrInside(canonicalDirectory, directory: trashRoot(for: root)) else { return nil }
        let metadata = canonicalDirectory.appendingPathComponent(Self.metadataName)
        let payload = canonicalDirectory.appendingPathComponent(Self.payloadName)
        guard fileManager.fileExists(atPath: metadata.path),
              fileManager.fileExists(atPath: payload.path),
              let raw = try? String(contentsOf: metadata, encoding: .utf8) else {
            return nil
        }
        let props = parseProperties(raw)
        guard let originalPath = props["originalPath"], !originalPath.isEmpty,
              let original = realURL(URL(fileURLWithPath: originalPath)),
              isAtOrInside(original, directory: root),
              !isAtOrInside(original, directory: trashRoot(for: root)),
              let id = props["id"], !id.isEmpty,
              id == canonicalDirectory.lastPathComponent,
              let displayName = props["displayName"], !displayName.isEmpty,
              let deletedAtStr = props["deletedAt"], let deletedAt = Int64(deletedAtStr),
              let isDirStr = props["isDirectory"] else {
            return nil
        }
        let isDirectory: Bool
        if isDirStr == "true" { isDirectory = true }
        else if isDirStr == "false" { isDirectory = false }
        else { return nil }

        let payloadIsDir = (try? payload.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        if payloadIsDir != isDirectory { return nil }

        return TrashEntry(
            id: id,
            originalPath: original.path,
            displayName: displayName,
            isDirectory: isDirectory,
            deletedAt: deletedAt,
            entryDirectoryPath: canonicalDirectory.path,
            payloadPath: realURL(payload)?.path ?? payload.path
        )
    }

    private func recoverPendingEntries(trashRoot: URL) {
        let children = (try? fileManager.contentsOfDirectory(at: trashRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [])) ?? []
        for pending in children where pending.lastPathComponent.hasPrefix(Self.pendingPrefix) {
            let id = String(pending.lastPathComponent.dropFirst(Self.pendingPrefix.count))
            let finalDir = trashRoot.appendingPathComponent(id, isDirectory: true)
            let metadata = pending.appendingPathComponent(Self.metadataName)
            let payload = pending.appendingPathComponent(Self.payloadName)
            if !fileManager.fileExists(atPath: finalDir.path),
               fileManager.fileExists(atPath: metadata.path),
               fileManager.fileExists(atPath: payload.path) {
                try? fileManager.moveItem(at: pending, to: finalDir)
            }
        }
    }

    private func writeMetadata(
        metadataURL: URL,
        id: String,
        originalPath: String,
        displayName: String,
        isDirectory: Bool,
        deletedAt: Int64
    ) throws {
        let escapedOriginal = escapePropertyValue(originalPath)
        let escapedDisplay = escapePropertyValue(displayName)
        let content = """
        id=\(id)
        originalPath=\(escapedOriginal)
        displayName=\(escapedDisplay)
        isDirectory=\(isDirectory ? "true" : "false")
        deletedAt=\(deletedAt)
        """
        try content.write(to: metadataURL, atomically: true, encoding: .utf8)
    }

    private func escapePropertyValue(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }

    private func unescapePropertyValue(_ value: String) -> String {
        var result = ""
        var iterator = value.makeIterator()
        while let ch = iterator.next() {
            if ch == "\\", let next = iterator.next() {
                switch next {
                case "n": result.append("\n")
                case "r": result.append("\r")
                case "\\": result.append("\\")
                default: result.append(next)
                }
            } else {
                result.append(ch)
            }
        }
        return result
    }

    private func parseProperties(_ content: String) -> [String: String] {
        var props: [String: String] = [:]
        for line in content.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            props[key] = unescapePropertyValue(value)
        }
        return props
    }

    private func movePath(source: URL, target: URL) throws {
        do {
            try fileManager.moveItem(at: source, to: target)
            return
        } catch {
            try copyPath(source: source, target: target)
            do {
                try fileManager.removeItem(at: source)
            } catch {
                try? fileManager.removeItem(at: target)
                throw FileProviderError.ioError("Could not remove the original after copying")
            }
        }
    }

    private func copyPath(source: URL, target: URL) throws {
        do {
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: source.path, isDirectory: &isDir) else { return }
            if isDir.boolValue {
                try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
                let children = try fileManager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil, options: [])
                for child in children {
                    try copyPath(source: child, target: target.appendingPathComponent(child.lastPathComponent))
                }
            } else {
                try fileManager.copyItem(at: source, to: target)
            }
        } catch {
            try? fileManager.removeItem(at: target)
            throw error
        }
    }

    private func isAtOrInside(_ file: URL, directory: URL) -> Bool {
        let filePath = file.standardizedFileURL.path
        let dirPath = directory.standardizedFileURL.path
        if filePath == dirPath { return true }
        let prefix = dirPath.hasSuffix("/") ? dirPath : dirPath + "/"
        return filePath.hasPrefix(prefix)
    }

    private func realURL(_ url: URL) -> URL? {
        Self.realURL(url)
    }

    private static func realURL(_ url: URL) -> URL? {
        let path = url.path
        let realPath = (path as NSString).resolvingSymlinksInPath
        return URL(fileURLWithPath: realPath)
    }

    private func requireCurrentLocalFile(_ file: FileItem) throws -> URL {
        let url = URL(fileURLWithPath: file.path)
        guard file.source == .local,
              !file.isDirectory,
              let expected = file.localIdentity else {
            throw FileProviderError.changedDuringOperation("The selected file changed. Refresh and select it again.")
        }
        guard let real = realURL(url),
              real.path == url.standardizedFileURL.path,
              fileManager.isReadableFile(atPath: real.path) else {
            throw FileProviderError.changedDuringOperation("The selected file changed. Refresh and select it again.")
        }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .fileResourceIdentifierKey])
        let size = Int64(values.fileSize ?? 0)
        let mod = values.contentModificationDate?.timeIntervalSince1970 ?? 0
        let key = (values.fileResourceIdentifier as? CustomStringConvertible)?.description
        let current = LocalFileIdentity(modifiedTimestamp: mod, fileSize: size, fileKey: key)
        guard values.isRegularFile == true,
              size == file.size,
              current == expected else {
            throw FileProviderError.changedDuringOperation("The selected file changed. Refresh and select it again.")
        }
        return real
    }
}
