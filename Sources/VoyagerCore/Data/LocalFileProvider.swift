// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public struct LocalFileAccessInfo: Equatable, Sendable {
    public let totalBytes: Int64
    public let usedBytes: Int64
    public let availableBytes: Int64

    public var storageInfo: StorageInfo {
        StorageInfo(totalBytes: totalBytes, usedBytes: usedBytes, availableBytes: availableBytes)
    }
}

public final class LocalFileProvider: FileProvider, @unchecked Sendable {
    public let source: FileSource = .local
    private let fileManager: FileManager
    private let knownSecurityScopedURLs: [URL]

    public init(fileManager: FileManager = .default, securityScopedURLs: [URL] = []) {
        self.fileManager = fileManager
        self.knownSecurityScopedURLs = securityScopedURLs
    }

    private func resolveURL(for path: String) -> URL {
        let normalized = PathUtilities.normalize(path)
        return URL(fileURLWithPath: normalized, isDirectory: false)
    }

    private func startAccessIfNeeded(for url: URL) {
        if let scoped = knownSecurityScopedURLs.first(where: { url.path.hasPrefix($0.path) }) {
            _ = scoped.startAccessingSecurityScopedResource()
        }
    }

    public func listFiles(path: String) async throws -> [FileItem] {
        let url = resolveURL(for: path)
        startAccessIfNeeded(for: url)
        do {
            let keys: [URLResourceKey] = [
                .isDirectoryKey,
                .fileSizeKey,
                .contentModificationDateKey,
                .isHiddenKey,
                .isSymbolicLinkKey,
                .volumeIdentifierKey,
                .fileResourceIdentifierKey,
                .posixPermissionsKey,
            ]
            let contents = try fileManager.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: keys,
                options: []
            )
            return contents.compactMap { itemURL -> FileItem? in
                guard let values = try? itemURL.resourceValues(forKeys: Set(keys)) else { return nil }
                let isDir = values.isDirectory ?? false
                let size = isDir ? 0 : Int64(values.fileSize ?? 0)
                let modDate = values.contentModificationDate ?? Date()
                let hidden = values.isHidden ?? itemURL.lastPathComponent.hasPrefix(".")
                let attrs = try? fileManager.attributesOfItem(atPath: itemURL.path)
                let permsNum = attrs?[.posixPermissions] as? NSNumber
                let permsString = permsNum.map { String(format: "%03o", $0.intValue) }
                let owner = attrs?[.ownerAccountName] as? String
                let identity = LocalFileIdentity(
                    modifiedTimestamp: modDate.timeIntervalSince1970,
                    fileSize: size,
                    fileKey: (values.fileResourceIdentifier as? CustomStringConvertible)?.description
                )
                return FileItem(
                    name: itemURL.lastPathComponent,
                    path: itemURL.path,
                    isDirectory: isDir,
                    size: size,
                    lastModified: modDate,
                    isHidden: hidden,
                    permissions: permsString,
                    owner: owner,
                    source: .local,
                    localIdentity: identity
                )
            }
        } catch {
            throw mapError(error, path: path)
        }
    }

    public func createDirectory(path: String, name: String) async throws -> FileItem {
        guard case .valid(let validName) = FileNameValidator.validate(name) else {
            throw FileProviderError.invalidPath("Invalid directory name")
        }
        let parentURL = resolveURL(for: path)
        let targetURL = parentURL.appendingPathComponent(validName, isDirectory: true)
        if fileManager.fileExists(atPath: targetURL.path) {
            throw FileProviderError.alreadyExists("A file or folder named '\(validName)' already exists")
        }
        do {
            try fileManager.createDirectory(at: targetURL, withIntermediateDirectories: false)
            return try await getFileInfo(path: targetURL.path)
        } catch {
            throw mapError(error, path: targetURL.path)
        }
    }

    public func createFile(path: String, name: String) async throws -> FileItem {
        guard case .valid(let validName) = FileNameValidator.validate(name) else {
            throw FileProviderError.invalidPath("Invalid file name")
        }
        let parentURL = resolveURL(for: path)
        let targetURL = parentURL.appendingPathComponent(validName, isDirectory: false)
        if fileManager.fileExists(atPath: targetURL.path) {
            throw FileProviderError.alreadyExists("A file or folder named '\(validName)' already exists")
        }
        do {
            let created = fileManager.createFile(atPath: targetURL.path, contents: Data())
            if !created {
                throw FileProviderError.ioError("Could not create file '\(validName)'")
            }
            return try await getFileInfo(path: targetURL.path)
        } catch {
            throw mapError(error, path: targetURL.path)
        }
    }

    public func delete(path: String) async throws {
        let url = resolveURL(for: path)
        startAccessIfNeeded(for: url)
        guard fileManager.fileExists(atPath: url.path) else {
            throw FileProviderError.notFound("Item no longer exists: \(path)")
        }
        do {
            try fileManager.removeItem(at: url)
        } catch {
            throw mapError(error, path: path)
        }
    }

    public func rename(oldPath: String, newName: String) async throws -> FileItem {
        guard case .valid(let validName) = FileNameValidator.validate(newName) else {
            throw FileProviderError.invalidPath("Invalid name")
        }
        let oldURL = resolveURL(for: oldPath)
        guard fileManager.fileExists(atPath: oldURL.path) else {
            throw FileProviderError.notFound("Item no longer exists: \(oldPath)")
        }
        let parent = oldURL.deletingLastPathComponent()
        let newURL = parent.appendingPathComponent(validName, isDirectory: oldURL.hasDirectoryPath)
        if newURL.path == oldURL.path {
            return try await getFileInfo(path: oldURL.path)
        }
        if fileManager.fileExists(atPath: newURL.path) {
            throw FileProviderError.alreadyExists("An item named '\(validName)' already exists")
        }
        do {
            try fileManager.moveItem(at: oldURL, to: newURL)
            return try await getFileInfo(path: newURL.path)
        } catch {
            throw mapError(error, path: oldPath)
        }
    }

    public func copy(sourcePath: String, destPath: String) async throws {
        let src = resolveURL(for: sourcePath)
        let dst = resolveURL(for: destPath)
        guard fileManager.fileExists(atPath: src.path) else {
            throw FileProviderError.notFound("Source no longer exists: \(sourcePath)")
        }
        if src.path == dst.path {
            throw FileProviderError.invalidPath("Source and destination are the same")
        }
        if fileManager.fileExists(atPath: dst.path) {
            try? fileManager.removeItem(at: dst)
        }
        do {
            let parent = dst.deletingLastPathComponent()
            if !fileManager.fileExists(atPath: parent.path) {
                try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            try copyRecursively(from: src, to: dst)
        } catch {
            try? fileManager.removeItem(at: dst)
            throw mapError(error, path: sourcePath)
        }
    }

    public func move(sourcePath: String, destPath: String) async throws {
        let src = resolveURL(for: sourcePath)
        let dst = resolveURL(for: destPath)
        guard fileManager.fileExists(atPath: src.path) else {
            throw FileProviderError.notFound("Source no longer exists: \(sourcePath)")
        }
        if src.path == dst.path { return }
        do {
            let parent = dst.deletingLastPathComponent()
            if !fileManager.fileExists(atPath: parent.path) {
                try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            if fileManager.fileExists(atPath: dst.path) {
                try fileManager.removeItem(at: dst)
            }
            do {
                try fileManager.moveItem(at: src, to: dst)
            } catch {
                try copyRecursively(from: src, to: dst)
                try fileManager.removeItem(at: src)
            }
        } catch {
            throw mapError(error, path: sourcePath)
        }
    }

    public func readData(path: String) async throws -> Data {
        let url = resolveURL(for: path)
        startAccessIfNeeded(for: url)
        guard fileManager.fileExists(atPath: url.path) else {
            throw FileProviderError.notFound("File no longer exists: \(path)")
        }
        do {
            return try Data(contentsOf: url)
        } catch {
            throw mapError(error, path: path)
        }
    }

    public func writeData(path: String, data: Data, progress: ((StreamTransferProgress) -> Void)?) async throws {
        let url = resolveURL(for: path)
        do {
            let parent = url.deletingLastPathComponent()
            if !fileManager.fileExists(atPath: parent.path) {
                try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            try data.write(to: url, options: .atomic)
            progress?(StreamTransferProgress(
                path: path,
                bytesTransferred: Int64(data.count),
                totalBytes: Int64(data.count),
                elapsedSeconds: 0
            ))
        } catch {
            throw mapError(error, path: path)
        }
    }

    public func writeStream(
        path: String,
        totalBytes: Int64?,
        cancellation: TransferCancellation? = nil,
        onProgress: ((StreamTransferProgress) -> Void)? = nil,
        body: (FileStreamWriter) throws -> Void
    ) async throws {
        let url = resolveURL(for: path)
        let parent = url.deletingLastPathComponent()
        do {
            if !fileManager.fileExists(atPath: parent.path) {
                try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            fileManager.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            let writer = FileStreamWriter(path: path, handle: handle)
            defer { writer.close() }
            try body(writer)
        } catch {
            throw mapError(error, path: path)
        }
    }

    public func exists(path: String) async throws -> Bool {
        fileManager.fileExists(atPath: resolveURL(for: path).path)
    }

    public func getFileInfo(path: String) async throws -> FileItem {
        let url = resolveURL(for: path)
        startAccessIfNeeded(for: url)
        guard fileManager.fileExists(atPath: url.path) else {
            throw FileProviderError.notFound("Item not found: \(path)")
        }
        do {
            let keys: Set<URLResourceKey> = [
                .isDirectoryKey,
                .fileSizeKey,
                .contentModificationDateKey,
                .isHiddenKey,
                .fileResourceIdentifierKey,
            ]
            let values = try url.resourceValues(forKeys: keys)
            let isDir = values.isDirectory ?? false
            let size = isDir ? 0 : Int64(values.fileSize ?? 0)
            let modDate = values.contentModificationDate ?? Date()
            let attrs = try? fileManager.attributesOfItem(atPath: url.path)
            let permsNum = attrs?[.posixPermissions] as? NSNumber
            let permsString = permsNum.map { String(format: "%03o", $0.intValue) }
            let owner = attrs?[.ownerAccountName] as? String
            let identity = LocalFileIdentity(
                modifiedTimestamp: modDate.timeIntervalSince1970,
                fileSize: size,
                fileKey: (values.fileResourceIdentifier as? CustomStringConvertible)?.description
            )
            return FileItem(
                name: url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent,
                path: url.path,
                isDirectory: isDir,
                size: size,
                lastModified: modDate,
                isHidden: values.isHidden ?? url.lastPathComponent.hasPrefix("."),
                permissions: permsString,
                owner: owner,
                source: .local,
                localIdentity: identity
            )
        } catch {
            throw mapError(error, path: path)
        }
    }

    public func getParentPath(path: String) -> String? {
        let norm = PathUtilities.normalize(path)
        if norm == "/" { return nil }
        return PathUtilities.parent(of: norm)
    }

    public func ignoresNameCase(path: String) -> Bool? {
        false
    }

    public func totalSize(ofDirectory url: URL) -> Int64 {
        var total: Int64 = 0
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: []
        ) else { return 0 }
        while let fileURL = enumerator.nextObject() as? URL {
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }

    private func copyRecursively(from src: URL, to dst: URL) throws {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: src.path, isDirectory: &isDir) else { return }
        if isDir.boolValue {
            try fileManager.createDirectory(at: dst, withIntermediateDirectories: true)
            let children = try fileManager.contentsOfDirectory(at: src, includingPropertiesForKeys: nil, options: [])
            for child in children {
                try copyRecursively(from: child, to: dst.appendingPathComponent(child.lastPathComponent))
            }
        } else {
            try fileManager.copyItem(at: src, to: dst)
        }
    }

    private func mapError(_ error: Error, path: String) -> FileProviderError {
        if let fpError = error as? FileProviderError {
            return fpError
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            switch nsError.code {
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError:
                return .notFound("Item not found: \(path)")
            case NSFileWriteFileExistsError:
                return .alreadyExists("Item already exists: \(path)")
            case NSFileReadNoPermissionError, NSFileWriteNoPermissionError:
                return .permissionDenied("Permission denied: \(path)")
            default:
                break
            }
        }
        return .ioError(nsError.localizedDescription)
    }
}

public enum StorageVolumeDiscovery {
    public static func currentLocalVolumes() -> [StorageVolumeInfo] {
        let important: [FileManager.SearchPathDirectory] = [.documentDirectory, .cachesDirectory]
        var paths: [String] = []
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        let containerPath = docs?.path ?? NSHomeDirectory()
        paths.append(containerPath)
        _ = important
        return [
            StorageVolumeInfo(
                description: "Internal storage",
                path: containerPath,
                isPrimary: true,
                isRemovable: false,
                state: StorageVolumeInfo.stateMounted
            )
        ]
    }

    public static func storageInfo(forPath path: String) -> StorageInfo {
        guard let attrs = try? FileManager.default.attributesOfFileSystem(forPath: path),
              let total = (attrs[.systemSize] as? NSNumber)?.int64Value,
              let free = (attrs[.systemFreeSize] as? NSNumber)?.int64Value else {
            return StorageInfo(totalBytes: 0, usedBytes: 0, availableBytes: 0)
        }
        let used = max(0, total - free)
        return StorageInfo(totalBytes: total, usedBytes: used, availableBytes: max(0, free))
    }
}

public struct SecurityScopedBookmarkRecord: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public var bookmarkData: Data
    public var createdAt: Int64

    public init(id: UUID = UUID(), name: String, bookmarkData: Data, createdAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
        self.id = id
        self.name = name
        self.bookmarkData = bookmarkData
        self.createdAt = createdAt
    }
}

public final class SecurityScopedFolderStore: @unchecked Sendable {
    private let storageURL: URL
    public private(set) var records: [SecurityScopedBookmarkRecord] = []

    public init(storageURL: URL) {
        self.storageURL = storageURL
        load()
    }

    public func addFolder(url: URL, name: String) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #if os(iOS)
        let data = try url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        let data = Data(url.path.utf8)
        #endif
        let record = SecurityScopedBookmarkRecord(name: name.isEmpty ? url.lastPathComponent : name, bookmarkData: data)
        records.removeAll { $0.name == record.name }
        records.append(record)
        save()
    }

    public func resolveURL(for record: SecurityScopedBookmarkRecord) -> URL? {
        var stale = false
        #if os(iOS)
        if let url = try? URL(resolvingBookmarkData: record.bookmarkData, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) {
            return url
        }
        #endif
        return nil
    }

    public func remove(id: UUID) {
        records.removeAll { $0.id == id }
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([SecurityScopedBookmarkRecord].self, from: data) else {
            records = []
            return
        }
        records = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: storageURL, options: .atomic)
    }
}
