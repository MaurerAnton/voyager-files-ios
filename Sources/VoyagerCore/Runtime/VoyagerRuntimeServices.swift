// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public enum ArchiveProgressThrottle {
    public static let defaultMinimumInterval: TimeInterval = 0.05

    public static func shouldEmit(
        previousTime: TimeInterval?,
        currentTime: TimeInterval,
        fractionDelta: Double,
        minimumInterval: TimeInterval = defaultMinimumInterval,
        force: Bool = false
    ) -> Bool {
        if force { return true }
        guard let previous = previousTime else { return true }
        if abs(fractionDelta) >= 0.01 { return true }
        return (currentTime - previous) >= minimumInterval
    }
}

public enum StreamProgressThrottle {
    public static let defaultByteInterval: Int64 = 256 * 1024
    public static let defaultTimeInterval: TimeInterval = 0.1

    public static func shouldEmit(
        previousBytes: Int64,
        currentBytes: Int64,
        previousTime: TimeInterval,
        currentTime: TimeInterval,
        byteInterval: Int64 = defaultByteInterval,
        timeInterval: TimeInterval = defaultTimeInterval
    ) -> Bool {
        if currentBytes - previousBytes >= byteInterval { return true }
        return (currentTime - previousTime) >= timeInterval
    }
}

public struct PlaybackResourceIdentity: Equatable, Hashable, Codable, Sendable {
    public let connectionId: Int64
    public let url: String
    public let username: String

    public init(connectionId: Int64, url: String, username: String) {
        self.connectionId = connectionId
        self.url = url
        self.username = username
    }
}

public struct PlaybackTokenRecord: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let identity: PlaybackResourceIdentity
    public let createdAt: TimeInterval
    public var accessCount: Int

    public init(id: String = UUID().uuidString, identity: PlaybackResourceIdentity, createdAt: TimeInterval = Date().timeIntervalSinceReferenceDate) {
        self.id = id
        self.identity = identity
        self.createdAt = createdAt
        self.accessCount = 0
    }
}

public final class PlaybackTokenStore: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: PlaybackTokenRecord] = [:]
    private let maxTokens: Int

    public init(maxTokens: Int = 16) {
        self.maxTokens = max(1, maxTokens)
    }

    public func issueToken(for identity: PlaybackResourceIdentity) -> String {
        lock.lock()
        defer { lock.unlock() }
        if let existing = tokens.values.first(where: { $0.identity == identity }) {
            return existing.id
        }
        if tokens.count >= maxTokens {
            if let oldest = tokens.values.min(by: { $0.createdAt < $1.createdAt }) {
                tokens.removeValue(forKey: oldest.id)
            }
        }
        let record = PlaybackTokenRecord(identity: identity)
        tokens[record.id] = record
        return record.id
    }

    public func lookup(_ token: String) -> PlaybackTokenRecord? {
        lock.lock()
        defer { lock.unlock() }
        guard var record = tokens[token] else { return nil }
        record.accessCount += 1
        tokens[token] = record
        return record
    }

    public func revoke(_ token: String) {
        lock.lock()
        tokens.removeValue(forKey: token)
        lock.unlock()
    }

    public func revokeAll() {
        lock.lock()
        tokens.removeAll()
        lock.unlock()
    }

    public var activeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return tokens.count
    }
}

public final class PlaybackLifetimeStore: @unchecked Sendable {
    private let lock = NSLock()
    private var activePlayers: Set<String> = []

    public init() {}

    public func retain(_ id: String) {
        lock.lock()
        activePlayers.insert(id)
        lock.unlock()
    }

    public func release(_ id: String) {
        lock.lock()
        activePlayers.remove(id)
        lock.unlock()
    }

    public var activePlayerCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return activePlayers.count
    }

    public var hasActivePlayers: Bool {
        activePlayerCount > 0
    }
}

public final class RemoteThumbnailLoader: @unchecked Sendable {
    public static let maxSourceBytes: Int = 8 * 1024 * 1024
    private let requestTimeoutSeconds: TimeInterval
    private let providerFactory: () -> FileProvider
    private let lock = NSLock()
    private var closed = false

    public init(
        requestTimeoutSeconds: TimeInterval = 15.0,
        providerFactory: @escaping () -> FileProvider
    ) {
        self.requestTimeoutSeconds = requestTimeoutSeconds
        self.providerFactory = providerFactory
    }

    public func loadImageData(for file: FileItem) async throws -> Data {
        lock.lock()
        let isClosed = closed
        lock.unlock()
        if isClosed {
            throw FileProviderError.cancelled
        }
        guard file.source.isNetwork, !file.isDirectory, file.isImage else {
            throw FileProviderError.unsupported("Remote previews require a remote image file")
        }
        guard file.size <= Int64(Self.maxSourceBytes) else {
            throw FileProviderError.invalidPath("Image exceeds the thumbnail transfer limit")
        }
        let provider = providerFactory()
        let data = try await withTimeout(seconds: requestTimeoutSeconds) {
            try await provider.readData(path: file.path)
        }
        if data.count > Self.maxSourceBytes {
            throw FileProviderError.invalidPath("Image exceeds the thumbnail transfer limit")
        }
        return data
    }

    public func close() {
        lock.lock()
        closed = true
        lock.unlock()
    }

    private func withTimeout<T: Sendable>(seconds: TimeInterval, operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(0.01, seconds) * 1_000_000_000))
                throw FileProviderError.networkError("Thumbnail request timed out")
            }
            guard let result = try await group.next() else {
                throw FileProviderError.networkError("Thumbnail request failed")
            }
            group.cancelAll()
            return result
        }
    }
}

public struct AudioToneSpec: Equatable, Codable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let frequencyHz: Double
    public let durationSeconds: Double
    public let description: String

    public static let builtInTones: [AudioToneSpec] = [
        AudioToneSpec(id: "chime", name: "Chime", frequencyHz: 880, durationSeconds: 0.25, description: "Soft notification chime"),
        AudioToneSpec(id: "alert", name: "Alert", frequencyHz: 660, durationSeconds: 0.4, description: "Error or confirmation alert"),
        AudioToneSpec(id: "complete", name: "Complete", frequencyHz: 1046.5, durationSeconds: 0.3, description: "Transfer completed tone"),
        AudioToneSpec(id: "sync", name: "Sync", frequencyHz: 523.25, durationSeconds: 0.2, description: "Folder refresh tone"),
    ]

    public static func synthesizePCM16WAV(frequencyHz: Double, durationSeconds: Double, sampleRate: Int = 44_100) -> Data {
        let sampleCount = max(1, Int(Double(sampleRate) * durationSeconds))
        let pcmSize = sampleCount * 2
        var data = Data(capacity: 44 + pcmSize)
        data.append(contentsOf: Array("RIFF".utf8))
        data.appendUInt32LE(UInt32(36 + pcmSize))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        data.appendUInt32LE(16)
        data.appendUInt16LE(1) // PCM
        data.appendUInt16LE(1) // Mono
        data.appendUInt32LE(UInt32(sampleRate))
        data.appendUInt32LE(UInt32(sampleRate * 2))
        data.appendUInt16LE(2)
        data.appendUInt16LE(16)
        data.append(contentsOf: Array("data".utf8))
        data.appendUInt32LE(UInt32(pcmSize))

        let twoPiF = 2.0 * Double.pi * frequencyHz / Double(sampleRate)
        for i in 0..<sampleCount {
            let t = Double(i) / Double(sampleRate)
            let envelope = min(1.0, t / 0.01) * min(1.0, max(0.0, (durationSeconds - t) / 0.02))
            let sample = sin(twoPiF * Double(i)) * envelope * 0.4
            let intVal = Int16(max(-32767, min(32767, sample * 32767.0)))
            let bits = UInt16(bitPattern: intVal)
            data.append(UInt8(bits & 0xFF))
            data.append(UInt8((bits >> 8) & 0xFF))
        }
        return data
    }
}

public struct FolderShortcutTarget: Equatable, Codable, Sendable {
    public let path: String
    public let source: FileSource
    public let connectionId: Int64?

    public static func parse(url: URL) -> FolderShortcutTarget? {
        guard url.scheme == "voyager" else { return nil }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let queryItems = components?.queryItems ?? []
        let path = queryItems.first(where: { $0.name == "path" })?.value ?? "/"
        let sourceRaw = queryItems.first(where: { $0.name == "source" })?.value ?? "LOCAL"
        let connRaw = queryItems.first(where: { $0.name == "connectionId" })?.value
        return FolderShortcutTarget(
            path: PathUtilities.normalize(path),
            source: FileSource(rawValue: sourceRaw) ?? .local,
            connectionId: connRaw.flatMap(Int64.init)
        )
    }

    public func toURL() -> URL? {
        var components = URLComponents()
        components.scheme = "voyager"
        components.host = "open"
        var items: [URLQueryItem] = [
            URLQueryItem(name: "path", value: path),
            URLQueryItem(name: "source", value: source.rawValue),
        ]
        if let connectionId {
            items.append(URLQueryItem(name: "connectionId", value: "\(connectionId)"))
        }
        components.queryItems = items
        return components.url
    }
}

public enum IncomingSharePlanner {
    public static func extractFileURLs(from urls: [URL]) -> [UploadSource] {
        var sources: [UploadSource] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = values?.fileSize.map { Int64($0) }
            let mod = values?.contentModificationDate
            sources.append(UploadSource(
                name: url.lastPathComponent,
                size: size,
                lastModified: mod,
                localURL: url
            ))
        }
        return sources
    }
}

public struct CategoryIndexCacheEntry: Codable, Equatable, Sendable {
    public let scannedAt: TimeInterval
    public let items: [FileItem]
    public let status: String

    public init(scannedAt: TimeInterval = Date().timeIntervalSinceReferenceDate, items: [FileItem], status: String) {
        self.scannedAt = scannedAt
        self.items = items
        self.status = status
    }
}

public final class CategoryIndexCacheStore: @unchecked Sendable {
    private let directoryURL: URL

    public init(directoryURL: URL) {
        self.directoryURL = directoryURL
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    }

    public func save(_ entry: CategoryIndexCacheEntry, key: String) {
        let fileURL = directoryURL.appendingPathComponent("\(sanitize(key)).json")
        if let data = try? JSONEncoder().encode(entry) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    public func load(key: String) -> CategoryIndexCacheEntry? {
        let fileURL = directoryURL.appendingPathComponent("\(sanitize(key)).json")
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(CategoryIndexCacheEntry.self, from: data)
    }

    public func invalidate(key: String) {
        let fileURL = directoryURL.appendingPathComponent("\(sanitize(key)).json")
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func sanitize(_ key: String) -> String {
        key.map { ch -> Character in
            if ch.isLetter || ch.isNumber || ch == "-" || ch == "_" { return ch }
            return "_"
        }.reduce(into: "") { $0.append($1) }
    }
}

public enum StorageCategoryIndexBatch {
    public static func partition(_ files: [FileItem], batchSize: Int = 500) -> [[FileItem]] {
        guard batchSize > 0, !files.isEmpty else { return [] }
        var chunks: [[FileItem]] = []
        var start = 0
        while start < files.count {
            let end = min(files.count, start + batchSize)
            chunks.append(Array(files[start..<end]))
            start = end
        }
        return chunks
    }
}

public enum RemoteBinaryDetection {
    public static func isLikelyBinary(_ data: Data) -> Bool {
        let sample = data.prefix(4096)
        if sample.isEmpty { return false }
        if sample.contains(0) { return true }
        var nonText = 0
        for byte in sample {
            if byte < 7 || (byte > 13 && byte < 32 && byte != 27) {
                nonText += 1
            }
        }
        return Double(nonText) / Double(sample.count) > 0.15
    }
}

public enum FileSearchMatcher {
    public static func matches(name: String, query: String, exactCase: Bool = false) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        if exactCase {
            return name.contains(trimmed)
        }
        return name.range(of: trimmed, options: .caseInsensitive) != nil
    }

    public static func highlightedRanges(in name: String, query: String) -> [Range<String.Index>] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var ranges: [Range<String.Index>] = []
        var searchStart = name.startIndex
        while searchStart < name.endIndex,
              let found = name.range(of: trimmed, options: .caseInsensitive, range: searchStart..<name.endIndex) {
            ranges.append(found)
            searchStart = found.upperBound
        }
        return ranges
    }
}

public enum RemotePathSanitizer {
    public static func sanitizeSegment(_ segment: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\0")
        let cleaned = segment.unicodeScalars.map { scalar -> String in
            if invalid.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) {
                return "_"
            }
            return String(scalar)
        }.joined()
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." || trimmed == ".." {
            return "_item"
        }
        return trimmed
    }

    public static func sanitizeRelativePath(_ path: String) -> String {
        let parts = path.split(separator: "/").map { sanitizeSegment(String($0)) }
        return parts.joined(separator: "/")
    }
}

public enum UIErrorMessageFormatter {
    public static func describe(_ error: Error) -> String {
        if let fp = error as? FileProviderError {
            return fp.errorDescription ?? "Storage error"
        }
        if let arch = error as? ArchiveError {
            return arch.errorDescription ?? "Archive error"
        }
        if let ssh = error as? SshPacketError {
            return ssh.errorDescription ?? "SSH protocol error"
        }
        return (error as NSError).localizedDescription
    }
}

private extension Data {
    mutating func appendUInt16LE(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}
