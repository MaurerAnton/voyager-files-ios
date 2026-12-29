// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public enum FileProviderError: Error, LocalizedError, Equatable, Sendable {
    case notFound(String)
    case alreadyExists(String)
    case permissionDenied(String)
    case invalidPath(String)
    case cancelled
    case changedDuringOperation(String)
    case ioError(String)
    case unsupported(String)
    case authenticationFailed(String)
    case networkError(String)
    case protocolError(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let msg): return msg.isEmpty ? "Item not found" : msg
        case .alreadyExists(let msg): return msg.isEmpty ? "Item already exists" : msg
        case .permissionDenied(let msg): return msg.isEmpty ? "Permission denied" : msg
        case .invalidPath(let msg): return msg.isEmpty ? "Invalid path" : msg
        case .cancelled: return "Operation cancelled"
        case .changedDuringOperation(let msg): return msg.isEmpty ? "The file changed during the operation" : msg
        case .ioError(let msg): return msg.isEmpty ? "Storage I/O error" : msg
        case .unsupported(let msg): return msg.isEmpty ? "Operation not supported" : msg
        case .authenticationFailed(let msg): return msg.isEmpty ? "Authentication failed" : msg
        case .networkError(let msg): return msg.isEmpty ? "Network error" : msg
        case .protocolError(let msg): return msg.isEmpty ? "Protocol error" : msg
        }
    }
}

public final class TransferCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var handlers: [UUID: () -> Void] = [:]

    public init() {}

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    public func cancel() {
        lock.lock()
        if cancelled {
            lock.unlock()
            return
        }
        cancelled = true
        let toRun = Array(handlers.values)
        handlers.removeAll()
        lock.unlock()
        for handler in toRun {
            handler()
        }
    }

    public func throwIfCancelled() throws {
        if isCancelled {
            throw FileProviderError.cancelled
        }
    }

    @discardableResult
    public func registerAbort(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        if cancelled {
            lock.unlock()
            handler()
            return id
        }
        handlers[id] = handler
        lock.unlock()
        return id
    }

    public func unregisterAbort(_ id: UUID) {
        lock.lock()
        handlers.removeValue(forKey: id)
        lock.unlock()
    }
}

public struct StreamTransferProgress: Equatable, Sendable {
    public let path: String
    public let bytesTransferred: Int64
    public let totalBytes: Int64?
    public let elapsedSeconds: TimeInterval

    public init(path: String, bytesTransferred: Int64, totalBytes: Int64?, elapsedSeconds: TimeInterval) {
        self.path = path
        self.bytesTransferred = max(0, bytesTransferred)
        self.totalBytes = totalBytes.map { max(0, $0) }
        self.elapsedSeconds = max(0, elapsedSeconds)
    }

    public var fractionCompleted: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1.0, max(0.0, Double(bytesTransferred) / Double(totalBytes)))
    }

    public var bytesPerSecond: Double {
        guard elapsedSeconds > 0.0001 else { return 0 }
        return Double(bytesTransferred) / elapsedSeconds
    }
}

public final class NewFile: @unchecked Sendable {
    public let name: String
    public let path: String
    public let handle: FileHandle

    public init(name: String, path: String, handle: FileHandle) {
        self.name = name
        self.path = path
        self.handle = handle
    }

    public func close() {
        try? handle.close()
    }
}

public final class FileStreamReader: @unchecked Sendable {
    public let path: String
    private let handle: FileHandle
    private let ownsHandle: Bool

    public init(path: String, handle: FileHandle, ownsHandle: Bool = true) {
        self.path = path
        self.handle = handle
        self.ownsHandle = ownsHandle
    }

    public convenience init(url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        self.init(path: url.path, handle: handle, ownsHandle: true)
    }

    public func readChunk(maxBytes: Int = 64 * 1024) throws -> Data? {
        #if compiler(>=5.5)
        let data = try handle.read(upToCount: maxBytes) ?? Data()
        #else
        let data = handle.readData(ofLength: maxBytes)
        #endif
        if data.isEmpty { return nil }
        return data
    }

    public func close() {
        if ownsHandle {
            try? handle.close()
        }
    }
}

public final class FileStreamWriter: @unchecked Sendable {
    public let path: String
    private let handle: FileHandle
    private let ownsHandle: Bool

    public init(path: String, handle: FileHandle, ownsHandle: Bool = true) {
        self.path = path
        self.handle = handle
        self.ownsHandle = ownsHandle
    }

    public func writeChunk(_ data: Data) throws {
        if !data.isEmpty {
            try handle.write(contentsOf: data)
        }
    }

    public func close() {
        if ownsHandle {
            try? handle.close()
        }
    }
}

public enum StreamTransfer {
    public static let bufferSize = 64 * 1024

    public static func copy(
        input: FileStreamReader,
        output: FileStreamWriter,
        path: String,
        totalBytes: Int64?,
        cancellation: TransferCancellation? = nil,
        clock: () -> TimeInterval = { Date().timeIntervalSinceReferenceDate },
        onProgress: (StreamTransferProgress) -> Void = { _ in }
    ) throws {
        let startedAt = clock()
        let inputAbort = cancellation?.registerAbort { input.close() }
        let outputAbort = cancellation?.registerAbort { output.close() }
        defer {
            if let inputAbort { cancellation?.unregisterAbort(inputAbort) }
            if let outputAbort { cancellation?.unregisterAbort(outputAbort) }
        }

        var transferred: Int64 = 0
        var reported = false
        while true {
            if let cancellation { try cancellation.throwIfCancelled() }
            guard let chunk = try input.readChunk(maxBytes: bufferSize) else { break }
            if let cancellation { try cancellation.throwIfCancelled() }
            try output.writeChunk(chunk)
            transferred += Int64(chunk.count)
            reported = true
            onProgress(StreamTransferProgress(
                path: path,
                bytesTransferred: transferred,
                totalBytes: totalBytes,
                elapsedSeconds: max(0, clock() - startedAt)
            ))
        }
        if let cancellation { try cancellation.throwIfCancelled() }
        if !reported {
            onProgress(StreamTransferProgress(
                path: path,
                bytesTransferred: 0,
                totalBytes: totalBytes,
                elapsedSeconds: max(0, clock() - startedAt)
            ))
        }
    }

    public static func copyData(
        _ data: Data,
        to output: FileStreamWriter,
        path: String,
        totalBytes: Int64?,
        cancellation: TransferCancellation? = nil,
        clock: () -> TimeInterval = { Date().timeIntervalSinceReferenceDate },
        onProgress: (StreamTransferProgress) -> Void = { _ in }
    ) throws {
        let startedAt = clock()
        let outputAbort = cancellation?.registerAbort { output.close() }
        defer {
            if let outputAbort { cancellation?.unregisterAbort(outputAbort) }
        }
        var offset = 0
        var transferred: Int64 = 0
        if data.isEmpty {
            onProgress(StreamTransferProgress(
                path: path,
                bytesTransferred: 0,
                totalBytes: totalBytes ?? 0,
                elapsedSeconds: 0
            ))
            return
        }
        while offset < data.count {
            if let cancellation { try cancellation.throwIfCancelled() }
            let end = min(data.count, offset + bufferSize)
            let slice = data.subdata(in: offset..<end)
            try output.writeChunk(slice)
            offset = end
            transferred += Int64(slice.count)
            onProgress(StreamTransferProgress(
                path: path,
                bytesTransferred: transferred,
                totalBytes: totalBytes,
                elapsedSeconds: max(0, clock() - startedAt)
            ))
        }
    }
}

public protocol FileProvider: AnyObject, Sendable {
    var source: FileSource { get }
    func listFiles(path: String) async throws -> [FileItem]
    func createDirectory(path: String, name: String) async throws -> FileItem
    func createFile(path: String, name: String) async throws -> FileItem
    func delete(path: String) async throws
    func rename(oldPath: String, newName: String) async throws -> FileItem
    func copy(sourcePath: String, destPath: String) async throws
    func move(sourcePath: String, destPath: String) async throws
    func readData(path: String) async throws -> Data
    func writeData(path: String, data: Data, progress: ((StreamTransferProgress) -> Void)?) async throws
    func writeStream(
        path: String,
        totalBytes: Int64?,
        cancellation: TransferCancellation?,
        onProgress: ((StreamTransferProgress) -> Void)?,
        body: (FileStreamWriter) throws -> Void
    ) async throws
    func openNewFile(path: String, name: String) async throws -> NewFile
    func exists(path: String) async throws -> Bool
    func getFileInfo(path: String) async throws -> FileItem
    func getParentPath(path: String) -> String?
    func disconnect() async
}

public extension FileProvider {
    var parallelWrites: Int { 1 }

    func writeStream(
        path: String,
        totalBytes: Int64?,
        cancellation: TransferCancellation? = nil,
        onProgress: ((StreamTransferProgress) -> Void)? = nil,
        body: (FileStreamWriter) throws -> Void
    ) async throws {
        let data = try await readData(path: path)
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("voyager-stream-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: tempURL)
        let writer = FileStreamWriter(path: path, handle: handle)
        defer {
            writer.close()
            try? FileManager.default.removeItem(at: tempURL)
        }
        try StreamTransfer.copyData(
            data,
            to: writer,
            path: path,
            totalBytes: totalBytes ?? Int64(data.count),
            cancellation: cancellation,
            onProgress: { onProgress?($0) }
        )
        try body(writer)
    }

    func openNewFile(path: String, name: String) async throws -> NewFile {
        let created = try await createFile(path: path, name: name)
        let url = URL(fileURLWithPath: created.path)
        do {
            let handle = try FileHandle(forWritingTo: url)
            return NewFile(name: created.name, path: created.path, handle: handle)
        } catch {
            _ = try? await delete(path: created.path)
            throw error
        }
    }

    func copy(sourcePath: String, destPath: String) async throws {
        let data = try await readData(path: sourcePath)
        try await writeData(path: destPath, data: data, progress: nil)
    }

    func move(sourcePath: String, destPath: String) async throws {
        try await copy(sourcePath: sourcePath, destPath: destPath)
        try await delete(path: sourcePath)
    }

    func isSameStorage(_ other: FileProvider) -> Bool {
        self === other
    }

    func isSamePath(_ first: String, _ second: String) -> Bool {
        let lhs = first.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let rhs = second.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return lhs == rhs
    }

    func isSamePath(_ path: String, other: FileProvider, otherPath: String) -> Bool {
        isSameStorage(other) && isSamePath(path, otherPath)
    }

    func isDescendantPath(ancestor: String, path: String) async -> Bool {
        var current: String? = path
        var seen = Set<String>()
        while let candidate = current {
            if isSamePath(ancestor, candidate) { return true }
            if !seen.insert(candidate).inserted { break }
            current = getParentPath(path: candidate)
        }
        return false
    }

    func isDescendantPath(ancestor: String, other: FileProvider, path: String) async -> Bool {
        guard isSameStorage(other) else { return false }
        return await isDescendantPath(ancestor: ancestor, path: path)
    }

    func ignoresNameCase(path: String) -> Bool? {
        nil
    }

    func disconnect() async {}
}

public enum TransferConflictDecision: Equatable, Sendable {
    case replace
    case keepBoth
    case skip
}

public struct TransferConflict: Equatable, Sendable {
    public let existingItem: FileItem
    public let incomingName: String
    public let destinationPath: String

    public init(existingItem: FileItem, incomingName: String, destinationPath: String) {
        self.existingItem = existingItem
        self.incomingName = incomingName
        self.destinationPath = destinationPath
    }
}

public struct TransferConflictDecisions: Equatable, Sendable {
    private var decisions: [String: TransferConflictDecision] = [:]
    public var applyToAll: TransferConflictDecision?

    public init() {}

    public mutating func record(path: String, decision: TransferConflictDecision, applyToAll: Bool = false) {
        decisions[path] = decision
        if applyToAll {
            self.applyToAll = decision
        }
    }

    public func resolve(for path: String) -> TransferConflictDecision? {
        decisions[path] ?? applyToAll
    }
}
