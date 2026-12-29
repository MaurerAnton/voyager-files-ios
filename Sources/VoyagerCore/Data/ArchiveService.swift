// SPDX-License-Identifier: GPL-3.0-only

import Compression
import Foundation

public enum ArchiveFormat: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case zip = "ZIP"
    case tar = "TAR"
    case tarGzip = "TAR_GZIP"
    case tarBzip2 = "TAR_BZIP2"
    case tarXz = "TAR_XZ"
    case tarZstd = "TAR_ZSTD"
    case tarLz4 = "TAR_LZ4"
    case gzip = "GZIP"
    case bzip2 = "BZIP2"
    case xz = "XZ"
    case zstd = "ZSTD"
    case lz4 = "LZ4"
    case rarUnsupported = "RAR_UNSUPPORTED"

    public var id: String { rawValue }

    public var suffixes: [String] {
        switch self {
        case .zip: return [".zip"]
        case .tar: return [".tar"]
        case .tarGzip: return [".tar.gz", ".tgz"]
        case .tarBzip2: return [".tar.bz2", ".tbz2"]
        case .tarXz: return [".tar.xz", ".txz"]
        case .tarZstd: return [".tar.zst", ".tar.zstd", ".tzst"]
        case .tarLz4: return [".tar.lz4"]
        case .gzip: return [".gz"]
        case .bzip2: return [".bz2"]
        case .xz: return [".xz"]
        case .zstd: return [".zst", ".zstd"]
        case .lz4: return [".lz4"]
        case .rarUnsupported: return [".rar"]
        }
    }

    public var defaultExtension: String {
        switch self {
        case .zip: return "zip"
        case .tar: return "tar"
        case .tarGzip: return "tar.gz"
        case .tarBzip2: return "tar.bz2"
        case .tarXz: return "tar.xz"
        case .tarZstd: return "tar.zst"
        case .tarLz4: return "tar.lz4"
        case .gzip: return "gz"
        case .bzip2: return "bz2"
        case .xz: return "xz"
        case .zstd: return "zst"
        case .lz4: return "lz4"
        case .rarUnsupported: return "rar"
        }
    }

    public var canExtract: Bool {
        self != .rarUnsupported
    }

    public var canCreate: Bool {
        switch self {
        case .zip, .tar, .tarGzip, .gzip, .tarLz4, .lz4:
            return true
        case .tarBzip2, .tarXz, .tarZstd, .bzip2, .xz, .zstd, .rarUnsupported:
            return false
        }
    }

    public var isRecognizedArchive: Bool { true }

    public func stem(from fileName: String) -> String {
        let lower = fileName.lowercased()
        for suffix in suffixes where lower.hasSuffix(suffix) {
            let stem = String(fileName.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return stem.isEmpty ? "archive" : stem
        }
        return "archive"
    }

    public static func detect(fileName: String) -> ArchiveFormat? {
        let ordered = ArchiveFormat.allCases.sorted { lhs, rhs in
            let lMax = lhs.suffixes.map(\.count).max() ?? 0
            let rMax = rhs.suffixes.map(\.count).max() ?? 0
            return lMax > rMax
        }
        let lower = fileName.lowercased()
        return ordered.first { format in
            format.suffixes.contains { lower.hasSuffix($0) }
        }
    }
}

public enum ArchivePhase: String, Codable, Sendable {
    case readingSource = "READING_SOURCE"
    case preparing = "PREPARING"
    case writing = "WRITING"
    case removing = "REMOVING"
}

public struct ArchiveProgress: Equatable, Sendable {
    public var phase: ArchivePhase
    public var currentEntryName: String?
    public var completedEntries: Int
    public var totalEntries: Int?
    public var processedBytes: Int64
    public var totalBytes: Int64?
    public var isComplete: Bool
    public var skippedEntries: Int
    public var renamedEntries: Int

    public init(
        phase: ArchivePhase = .writing,
        currentEntryName: String? = nil,
        completedEntries: Int = 0,
        totalEntries: Int? = nil,
        processedBytes: Int64 = 0,
        totalBytes: Int64? = nil,
        isComplete: Bool = false,
        skippedEntries: Int = 0,
        renamedEntries: Int = 0
    ) {
        self.phase = phase
        self.currentEntryName = currentEntryName
        self.completedEntries = max(0, completedEntries)
        self.totalEntries = totalEntries.map { max(0, $0) }
        self.processedBytes = max(0, processedBytes)
        self.totalBytes = totalBytes.map { max(0, $0) }
        self.isComplete = isComplete
        self.skippedEntries = max(0, skippedEntries)
        self.renamedEntries = max(0, renamedEntries)
    }

    public var fractionCompleted: Double? {
        if let totalBytes, totalBytes > 0 {
            return min(1.0, max(0.0, Double(processedBytes) / Double(totalBytes)))
        }
        if let totalEntries, totalEntries > 0 {
            return min(1.0, max(0.0, Double(completedEntries) / Double(totalEntries)))
        }
        return nil
    }
}

public enum ArchiveError: Error, LocalizedError, Equatable, Sendable {
    case unsafeEntry(entryName: String, reason: String)
    case unsupported(format: ArchiveFormat?, message: String)
    case corrupt(message: String)
    case conflict(path: String)
    case partial(rootPath: String, message: String)
    case cleanupFailed(path: String, message: String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .unsafeEntry(let entry, let reason):
            return "Unsafe archive entry \"\(entry)\": \(reason)"
        case .unsupported(_, let message):
            return message
        case .corrupt(let message):
            return message
        case .conflict(let path):
            return "An item named \(PathUtilities.fileName(of: path)) already exists in this folder"
        case .partial(_, let message):
            return message
        case .cleanupFailed(let path, let message):
            return "Could not remove the incomplete file \(PathUtilities.fileName(of: path)): \(message)"
        case .cancelled:
            return "Operation cancelled"
        }
    }
}

public enum ArchiveEntryPath {
    private static let drivePrefix = try! NSRegularExpression(pattern: "^[A-Za-z]:")

    public static func parse(_ raw: String) throws -> [String] {
        let trimmedCheck = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCheck.isEmpty else {
            throw ArchiveError.unsafeEntry(entryName: raw, reason: "the path is blank")
        }
        if raw.contains("\0") {
            throw ArchiveError.unsafeEntry(entryName: raw, reason: "NUL characters are not allowed")
        }
        let normalized = raw.replacingOccurrences(of: "\\", with: "/")
        if normalized.hasPrefix("/") {
            throw ArchiveError.unsafeEntry(entryName: raw, reason: "absolute paths are not allowed")
        }
        let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
        if drivePrefix.firstMatch(in: normalized, options: [], range: range) != nil {
            throw ArchiveError.unsafeEntry(entryName: raw, reason: "Windows drive paths are not allowed")
        }
        var withoutSuffix = normalized
        while withoutSuffix.hasSuffix("/") {
            withoutSuffix.removeLast()
        }
        if withoutSuffix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ArchiveError.unsafeEntry(entryName: raw, reason: "the path is blank")
        }
        let segments = withoutSuffix.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if segments.contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            throw ArchiveError.unsafeEntry(entryName: raw, reason: "blank path segments are not allowed")
        }
        if segments.contains(where: { $0 == "." || $0 == ".." }) {
            throw ArchiveError.unsafeEntry(entryName: raw, reason: "relative traversal segments are not allowed")
        }
        return segments
    }
}

public struct RenamedArchiveEntry: Equatable, Sendable {
    public let entryPath: String
    public let newName: String

    public init(entryPath: String, newName: String) {
        self.entryPath = entryPath
        self.newName = newName
    }
}

public struct FailedArchiveEntry: Equatable, Sendable {
    public let entryPath: String
    public let errorDescription: String

    public init(entryPath: String, errorDescription: String) {
        self.entryPath = entryPath
        self.errorDescription = errorDescription
    }
}

public struct ArchiveExtractionReport: Equatable, Sendable {
    public static let maxListed = 200

    public let root: FileItem
    public let extractedEntries: Int
    public let extractedFiles: Int
    public let totalEntries: Int?
    public let renamed: [RenamedArchiveEntry]
    public let notExtracted: [FailedArchiveEntry]
    public let renamedCount: Int
    public let notExtractedCount: Int
    public let complete: Bool

    public init(
        root: FileItem,
        extractedEntries: Int,
        extractedFiles: Int,
        totalEntries: Int?,
        renamed: [RenamedArchiveEntry],
        notExtracted: [FailedArchiveEntry],
        renamedCount: Int? = nil,
        notExtractedCount: Int? = nil,
        complete: Bool
    ) {
        self.root = root
        self.extractedEntries = extractedEntries
        self.extractedFiles = extractedFiles
        self.totalEntries = totalEntries
        self.renamed = Array(renamed.prefix(ArchiveExtractionReport.maxListed))
        self.notExtracted = Array(notExtracted.prefix(ArchiveExtractionReport.maxListed))
        self.renamedCount = renamedCount ?? renamed.count
        self.notExtractedCount = notExtractedCount ?? notExtracted.count
        self.complete = complete
    }
}

public enum CRC32 {
    private static let table: [UInt32] = {
        var t = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            t[i] = c
        }
        return t
    }()

    public static func compute(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        data.withUnsafeBytes { raw in
            for byte in raw.bindMemory(to: UInt8.self) {
                let idx = Int((crc ^ UInt32(byte)) & 0xFF)
                crc = table[idx] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFFFFFF
    }
}

public enum DeflateCodec {
    public static func rawDeflate(_ input: Data) -> Data? {
        if input.isEmpty { return Data([0x03, 0x00]) }
        let dstCapacity = max(input.count + 1024, input.count * 2)
        var dst = Data(count: dstCapacity)
        let written = input.withUnsafeBytes { srcPtr -> Int in
            dst.withUnsafeMutableBytes { dstPtr -> Int in
                guard let srcBase = srcPtr.bindMemory(to: UInt8.self).baseAddress,
                      let dstBase = dstPtr.bindMemory(to: UInt8.self).baseAddress else {
                    return 0
                }
                return compression_encode_buffer(
                    dstBase, dstCapacity,
                    srcBase, input.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard written > 0 else { return nil }
        dst.removeSubrange(written..<dst.count)
        return dst
    }

    public static func rawInflate(_ input: Data, expectedSize: Int) throws -> Data {
        if expectedSize == 0 { return Data() }
        if input.isEmpty { throw ArchiveError.corrupt(message: "Empty compressed stream") }
        let capacity = max(expectedSize, 1)
        var dst = Data(count: capacity)
        let written = input.withUnsafeBytes { srcPtr -> Int in
            dst.withUnsafeMutableBytes { dstPtr -> Int in
                guard let srcBase = srcPtr.bindMemory(to: UInt8.self).baseAddress,
                      let dstBase = dstPtr.bindMemory(to: UInt8.self).baseAddress else {
                    return 0
                }
                return compression_decode_buffer(
                    dstBase, capacity,
                    srcBase, input.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard written > 0 else {
            throw ArchiveError.corrupt(message: "Failed to decompress deflate stream")
        }
        dst.removeSubrange(written..<dst.count)
        return dst
    }

    public static func gzipCompress(_ input: Data) -> Data {
        var out = Data([0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03])
        if let deflated = rawDeflate(input), !deflated.isEmpty {
            out.append(deflated)
        } else {
            out.append(contentsOf: [0x03, 0x00])
        }
        let crc = CRC32.compute(input)
        let isize = UInt32(truncatingIfNeeded: input.count)
        out.append(uint32LE: crc)
        out.append(uint32LE: isize)
        return out
    }

    public static func gzipDecompress(_ input: Data) throws -> Data {
        guard input.count >= 18,
              input[0] == 0x1F, input[1] == 0x8B, input[2] == 0x08 else {
            throw ArchiveError.corrupt(message: "Invalid GZIP header")
        }
        let flags = input[3]
        var offset = 10
        if (flags & 0x04) != 0 && offset + 2 <= input.count {
            let xlen = Int(UInt16(input[offset]) | (UInt16(input[offset + 1]) << 8))
            offset += 2 + xlen
        }
        if (flags & 0x08) != 0 {
            while offset < input.count && input[offset] != 0 { offset += 1 }
            offset += 1
        }
        if (flags & 0x10) != 0 {
            while offset < input.count && input[offset] != 0 { offset += 1 }
            offset += 1
        }
        if (flags & 0x02) != 0 { offset += 2 }
        guard offset + 8 <= input.count else {
            throw ArchiveError.corrupt(message: "Truncated GZIP stream")
        }
        let deflated = input.subdata(in: offset..<(input.count - 8))
        let expectedISIZE = Int(input.readUInt32LE(at: input.count - 4))
        let inflated = try rawInflate(deflated, expectedSize: max(expectedISIZE, 1))
        let expectedCRC = input.readUInt32LE(at: input.count - 8)
        guard CRC32.compute(inflated) == expectedCRC else {
            throw ArchiveError.corrupt(message: "GZIP CRC mismatch")
        }
        return inflated
    }
}

public enum ArchiveService {
    private struct ArchiveEntryDescriptor {
        let path: String
        let isDirectory: Bool
        let data: Data
        let modified: Date
    }

    public static func createArchive(
        sourceProvider: FileProvider,
        sourcePaths: [String],
        destinationProvider: FileProvider,
        destinationDirectory: String,
        archiveName: String,
        format: ArchiveFormat,
        compressionLevel: Int = 6,
        cancellation: TransferCancellation? = nil,
        onProgress: (ArchiveProgress) -> Void = { _ in }
    ) async throws -> FileItem {
        guard format.canCreate else {
            throw ArchiveError.unsupported(format: format, message: "\(format.rawValue) creation is not supported")
        }
        guard !sourcePaths.isEmpty else {
            throw ArchiveError.corrupt(message: "No items selected to archive")
        }
        let finalName = ArchiveNameValidator.ensureExtension(archiveName, format: format)
        guard case .valid(let validName) = FileNameValidator.validate(finalName) else {
            throw ArchiveError.corrupt(message: "Invalid archive name")
        }

        onProgress(ArchiveProgress(phase: .preparing, currentEntryName: nil))

        var entries: [ArchiveEntryDescriptor] = []
        var totalBytes: Int64 = 0

        for sourcePath in sourcePaths {
            try cancellation?.throwIfCancelled()
            let info = try await sourceProvider.getFileInfo(path: sourcePath)
            let rootName = info.name
            if info.isDirectory {
                let children = try await collectDirectory(
                    provider: sourceProvider,
                    directoryPath: sourcePath,
                    prefix: rootName,
                    cancellation: cancellation,
                    onBytes: { totalBytes += $0 }
                )
                entries.append(ArchiveEntryDescriptor(
                    path: rootName + "/",
                    isDirectory: true,
                    data: Data(),
                    modified: info.lastModified
                ))
                entries.append(contentsOf: children)
            } else {
                let data = try await sourceProvider.readData(path: sourcePath)
                totalBytes += Int64(data.count)
                entries.append(ArchiveEntryDescriptor(
                    path: rootName,
                    isDirectory: false,
                    data: data,
                    modified: info.lastModified
                ))
            }
        }

        let totalEntries = entries.count
        onProgress(ArchiveProgress(
            phase: .writing,
            totalEntries: totalEntries,
            totalBytes: totalBytes
        ))

        let archiveData: Data
        switch format {
        case .zip:
            archiveData = try buildZip(entries: entries, cancellation: cancellation, onProgress: { completed, processed, current in
                onProgress(ArchiveProgress(
                    phase: .writing,
                    currentEntryName: current,
                    completedEntries: completed,
                    totalEntries: totalEntries,
                    processedBytes: processed,
                    totalBytes: totalBytes
                ))
            })
        case .tar:
            archiveData = try buildTar(entries: entries, cancellation: cancellation, onProgress: { completed, processed, current in
                onProgress(ArchiveProgress(
                    phase: .writing,
                    currentEntryName: current,
                    completedEntries: completed,
                    totalEntries: totalEntries,
                    processedBytes: processed,
                    totalBytes: totalBytes
                ))
            })
        case .tarGzip, .tarLz4:
            let tarData = try buildTar(entries: entries, cancellation: cancellation, onProgress: { completed, processed, current in
                onProgress(ArchiveProgress(
                    phase: .writing,
                    currentEntryName: current,
                    completedEntries: completed,
                    totalEntries: totalEntries,
                    processedBytes: processed,
                    totalBytes: totalBytes
                ))
            })
            if format == .tarGzip {
                archiveData = DeflateCodec.gzipCompress(tarData)
            } else {
                archiveData = try LZ4FrameCodec.compress(tarData)
            }
        case .gzip:
            guard let firstFile = entries.first(where: { !$0.isDirectory }) else {
                throw ArchiveError.corrupt(message: "No file selected for GZIP compression")
            }
            archiveData = DeflateCodec.gzipCompress(firstFile.data)
        case .lz4:
            guard let firstFile = entries.first(where: { !$0.isDirectory }) else {
                throw ArchiveError.corrupt(message: "No file selected for LZ4 compression")
            }
            archiveData = try LZ4FrameCodec.compress(firstFile.data)
        default:
            throw ArchiveError.unsupported(format: format, message: "\(format.rawValue) creation is not supported")
        }

        let destPath = PathUtilities.join(destinationDirectory, validName)
        try await destinationProvider.writeData(path: destPath, data: archiveData, progress: nil)
        let createdItem = try await destinationProvider.getFileInfo(path: destPath)

        onProgress(ArchiveProgress(
            phase: .writing,
            currentEntryName: validName,
            completedEntries: totalEntries,
            totalEntries: totalEntries,
            processedBytes: totalBytes,
            totalBytes: totalBytes,
            isComplete: true
        ))
        return createdItem
    }

    public static func extractArchive(
        archivePath: String,
        archiveItem: FileItem,
        provider: FileProvider,
        destinationDirectory: String,
        cancellation: TransferCancellation? = nil,
        onProgress: (ArchiveProgress) -> Void = { _ in }
    ) async throws -> ArchiveExtractionReport {
        let format = ArchiveFormat.detect(fileName: archiveItem.name)
        guard let format, format.canExtract else {
            throw ArchiveError.unsupported(format: format, message: "Unsupported archive format: \(archiveItem.name)")
        }

        onProgress(ArchiveProgress(phase: .readingSource, currentEntryName: archiveItem.name))
        let rawArchive = try await provider.readData(path: archivePath)
        try cancellation?.throwIfCancelled()

        let rootName = format.stem(from: archiveItem.name)
        let rootPath = PathUtilities.join(destinationDirectory, rootName)
        let rootItem = try await provider.createDirectory(path: destinationDirectory, name: rootName)

        var extractedEntries = 0
        var extractedFiles = 0
        var totalEntries: Int?
        var renamed: [RenamedArchiveEntry] = []
        var notExtracted: [FailedArchiveEntry] = []
        var complete = false

        do {
            let items: [(path: String, isDirectory: Bool, data: Data)]
            switch format {
            case .zip:
                items = try parseZip(rawArchive)
            case .tar:
                items = try parseTar(rawArchive)
            case .tarGzip:
                items = try parseTar(DeflateCodec.gzipDecompress(rawArchive))
            case .tarLz4:
                items = try parseTar(try LZ4FrameCodec.decompress(rawArchive))
            case .gzip:
                let payload = try DeflateCodec.gzipDecompress(rawArchive)
                let strippedName = stripSingleCompressionExtension(archiveItem.name)
                items = [(strippedName, false, payload)]
            case .lz4:
                let payload = try LZ4FrameCodec.decompress(rawArchive)
                let strippedName = stripSingleCompressionExtension(archiveItem.name)
                items = [(strippedName, false, payload)]
            default:
                throw ArchiveError.unsupported(format: format, message: "\(format.rawValue) extraction is not supported")
            }

            totalEntries = items.count
            let totalBytes = items.reduce(Int64(0)) { $0 + Int64($1.data.count) }
            var processedBytes: Int64 = 0

            for (index, entry) in items.enumerated() {
                try cancellation?.throwIfCancelled()
                onProgress(ArchiveProgress(
                    phase: .writing,
                    currentEntryName: entry.path,
                    completedEntries: index,
                    totalEntries: totalEntries,
                    processedBytes: processedBytes,
                    totalBytes: totalBytes
                ))
                do {
                    let segments = try ArchiveEntryPath.parse(entry.path)
                    guard let leaf = segments.last else {
                        throw ArchiveError.unsafeEntry(entryName: entry.path, reason: "empty path")
                    }
                    var currentDir = rootPath
                    for dirSegment in segments.dropLast() {
                        let childPath = PathUtilities.join(currentDir, dirSegment)
                        if try await !provider.exists(path: childPath) {
                            _ = try await provider.createDirectory(path: currentDir, name: dirSegment)
                        }
                        currentDir = childPath
                    }
                    let targetPath = PathUtilities.join(currentDir, leaf)
                    if entry.isDirectory {
                        if try await !provider.exists(path: targetPath) {
                            _ = try await provider.createDirectory(path: currentDir, name: leaf)
                        }
                        extractedEntries += 1
                    } else {
                        var finalName = leaf
                        if try await provider.exists(path: targetPath) {
                            let renamedName = try await makeUniqueName(in: currentDir, baseName: leaf, provider: provider)
                            finalName = renamedName
                            renamed.append(RenamedArchiveEntry(entryPath: entry.path, newName: renamedName))
                        }
                        let finalTarget = PathUtilities.join(currentDir, finalName)
                        let created = try await provider.createFile(path: currentDir, name: finalName)
                        _ = created
                        try await provider.writeData(path: finalTarget, data: entry.data, progress: nil)
                        extractedEntries += 1
                        extractedFiles += 1
                        processedBytes += Int64(entry.data.count)
                    }
                } catch let err as ArchiveError {
                    if case .cancelled = err { throw err }
                    notExtracted.append(FailedArchiveEntry(
                        entryPath: entry.path,
                        errorDescription: err.errorDescription ?? "Failed to extract entry"
                    ))
                } catch {
                    notExtracted.append(FailedArchiveEntry(
                        entryPath: entry.path,
                        errorDescription: error.localizedDescription
                    ))
                }
            }
            complete = true
        } catch {
            let report = ArchiveExtractionReport(
                root: rootItem,
                extractedEntries: extractedEntries,
                extractedFiles: extractedFiles,
                totalEntries: totalEntries,
                renamed: renamed,
                notExtracted: notExtracted,
                complete: false
            )
            onProgress(ArchiveProgress(
                phase: .removing,
                completedEntries: extractedEntries,
                totalEntries: totalEntries,
                skippedEntries: notExtracted.count,
                renamedEntries: renamed.count
            ))
            throw ArchiveError.partial(rootPath: rootPath, message: (error as? LocalizedError)?.errorDescription ?? "Extraction stopped")
        }

        let report = ArchiveExtractionReport(
            root: rootItem,
            extractedEntries: extractedEntries,
            extractedFiles: extractedFiles,
            totalEntries: totalEntries,
            renamed: renamed,
            notExtracted: notExtracted,
            complete: complete
        )
        onProgress(ArchiveProgress(
            phase: .writing,
            completedEntries: extractedEntries,
            totalEntries: totalEntries,
            processedBytes: 0,
            totalBytes: nil,
            isComplete: true,
            skippedEntries: notExtracted.count,
            renamedEntries: renamed.count
        ))
        return report
    }

    private static func collectDirectory(
        provider: FileProvider,
        directoryPath: String,
        prefix: String,
        cancellation: TransferCancellation?,
        onBytes: (Int64) -> Void
    ) async throws -> [ArchiveEntryDescriptor] {
        var result: [ArchiveEntryDescriptor] = []
        let items = try await provider.listFiles(path: directoryPath)
        for item in items.sorted(by: { $0.name < $1.name }) {
            try cancellation?.throwIfCancelled()
            let entryPath = "\(prefix)/\(item.name)"
            if item.isDirectory {
                result.append(ArchiveEntryDescriptor(path: entryPath + "/", isDirectory: true, data: Data(), modified: item.lastModified))
                let nested = try await collectDirectory(
                    provider: provider,
                    directoryPath: item.path,
                    prefix: entryPath,
                    cancellation: cancellation,
                    onBytes: onBytes
                )
                result.append(contentsOf: nested)
            } else {
                let data = try await provider.readData(path: item.path)
                onBytes(Int64(data.count))
                result.append(ArchiveEntryDescriptor(path: entryPath, isDirectory: false, data: data, modified: item.lastModified))
            }
        }
        return result
    }

    private static func makeUniqueName(in directory: String, baseName: String, provider: FileProvider) async throws -> String {
        let ns = baseName as NSString
        let ext = ns.pathExtension
        let stem = ns.deletingPathExtension
        var counter = 1
        while counter < 10_000 {
            let candidate = ext.isEmpty ? "\(stem) (\(counter))" : "\(stem) (\(counter)).\(ext)"
            if try await !provider.exists(path: PathUtilities.join(directory, candidate)) {
                return candidate
            }
            counter += 1
        }
        return "\(stem)-\(UUID().uuidString).\(ext)"
    }

    private static func stripSingleCompressionExtension(_ name: String) -> String {
        let url = URL(fileURLWithPath: name)
        let stem = url.deletingPathExtension().lastPathComponent
        return stem.isEmpty ? "extracted" : stem
    }

    private static func buildTar(
        entries: [ArchiveEntryDescriptor],
        cancellation: TransferCancellation?,
        onProgress: (Int, Int64, String) -> Void
    ) throws -> Data {
        var output = Data()
        var processed: Int64 = 0
        for (idx, entry) in entries.enumerated() {
            try cancellation?.throwIfCancelled()
            var header = Data(repeating: 0, count: 512)
            let nameBytes = Array(entry.path.utf8.prefix(100))
            header.replaceSubrange(0..<nameBytes.count, with: nameBytes)
            writeOctal(&header, value: entry.isDirectory ? 0o755 : 0o644, offset: 100, length: 8)
            writeOctal(&header, value: 0, offset: 108, length: 8)
            writeOctal(&header, value: 0, offset: 116, length: 8)
            writeOctal(&header, value: entry.isDirectory ? 0 : Int64(entry.data.count), offset: 124, length: 12)
            writeOctal(&header, value: Int64(entry.modified.timeIntervalSince1970), offset: 136, length: 12)
            for i in 148..<156 { header[i] = 0x20 }
            header[156] = entry.isDirectory ? UInt8(ascii: "5") : UInt8(ascii: "0")
            let magic = Array("ustar\0".utf8)
            header.replaceSubrange(257..<(257 + magic.count), with: magic)
            let version = Array("00".utf8)
            header.replaceSubrange(263..<(263 + version.count), with: version)
            let checksum = header.reduce(0) { $0 + Int($1) }
            let checksumStr = String(format: "%06o\0 ", checksum)
            let checksumBytes = Array(checksumStr.utf8.prefix(8))
            header.replaceSubrange(148..<(148 + checksumBytes.count), with: checksumBytes)

            output.append(header)
            if !entry.isDirectory && !entry.data.isEmpty {
                output.append(entry.data)
                let remainder = entry.data.count % 512
                if remainder != 0 {
                    output.append(Data(repeating: 0, count: 512 - remainder))
                }
            }
            processed += Int64(entry.data.count)
            onProgress(idx + 1, processed, entry.path)
        }
        output.append(Data(repeating: 0, count: 1024))
        return output
    }

    private static func parseTar(_ data: Data) throws -> [(path: String, isDirectory: Bool, data: Data)] {
        var entries: [(String, Bool, Data)] = []
        var offset = 0
        var nextLongName: String?
        while offset + 512 <= data.count {
            let block = data.subdata(in: offset..<(offset + 512))
            if block.allSatisfy({ $0 == 0 }) { break }
            offset += 512
            let rawName = readCString(block, start: 0, maxLength: 100)
            let sizeField = readCString(block, start: 124, maxLength: 12)
            let size = Int64(sizeField.trimmingCharacters(in: .whitespaces), radix: 8) ?? 0
            let typeFlag = block[156]
            let prefix = readCString(block, start: 345, maxLength: 155)
            let paddedSize = Int((size + 511) & ~511)
            guard offset + Int(size) <= data.count else { break }
            let payload = data.subdata(in: offset..<(offset + Int(size)))
            offset += paddedSize

            if typeFlag == UInt8(ascii: "L") {
                nextLongName = String(data: payload, encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\0\n"))
                continue
            }
            if typeFlag == UInt8(ascii: "x") || typeFlag == UInt8(ascii: "g") {
                continue
            }
            let fullName: String
            if let longName = nextLongName {
                fullName = longName
                nextLongName = nil
            } else if !prefix.isEmpty {
                fullName = "\(prefix)/\(rawName)"
            } else {
                fullName = rawName
            }
            if fullName.isEmpty { continue }
            let isDir = (typeFlag == UInt8(ascii: "5")) || fullName.hasSuffix("/")
            entries.append((fullName, isDir, isDir ? Data() : payload))
        }
        return entries
    }

    private static func buildZip(
        entries: [ArchiveEntryDescriptor],
        cancellation: TransferCancellation?,
        onProgress: (Int, Int64, String) -> Void
    ) throws -> Data {
        struct CentralRecord {
            let nameData: Data
            let crc: UInt32
            let compressedSize: UInt32
            let uncompressedSize: UInt32
            let method: UInt16
            let localHeaderOffset: UInt32
            let modTime: UInt16
            let modDate: UInt16
        }

        var output = Data()
        var records: [CentralRecord] = []
        var processed: Int64 = 0

        for (idx, entry) in entries.enumerated() {
            try cancellation?.throwIfCancelled()
            let nameData = Data(entry.path.utf8)
            let raw = entry.isDirectory ? Data() : entry.data
            let crc = CRC32.compute(raw)
            var method: UInt16 = 0
            var payload = raw
            if !raw.isEmpty, let deflated = DeflateCodec.rawDeflate(raw), deflated.count < raw.count {
                method = 8
                payload = deflated
            }
            let (dosTime, dosDate) = dosDateTime(entry.modified)
            let localOffset = UInt32(output.count)

            output.append(uint32LE: 0x04034B50)
            output.append(uint16LE: 20)
            output.append(uint16LE: 0)
            output.append(uint16LE: method)
            output.append(uint16LE: dosTime)
            output.append(uint16LE: dosDate)
            output.append(uint32LE: crc)
            output.append(uint32LE: UInt32(payload.count))
            output.append(uint32LE: UInt32(raw.count))
            output.append(uint16LE: UInt16(nameData.count))
            output.append(uint16LE: 0)
            output.append(nameData)
            output.append(payload)

            records.append(CentralRecord(
                nameData: nameData,
                crc: crc,
                compressedSize: UInt32(payload.count),
                uncompressedSize: UInt32(raw.count),
                method: method,
                localHeaderOffset: localOffset,
                modTime: dosTime,
                modDate: dosDate
            ))
            processed += Int64(raw.count)
            onProgress(idx + 1, processed, entry.path)
        }

        let centralStart = UInt32(output.count)
        for record in records {
            output.append(uint32LE: 0x02014B50)
            output.append(uint16LE: 20)
            output.append(uint16LE: 20)
            output.append(uint16LE: 0)
            output.append(uint16LE: record.method)
            output.append(uint16LE: record.modTime)
            output.append(uint16LE: record.modDate)
            output.append(uint32LE: record.crc)
            output.append(uint32LE: record.compressedSize)
            output.append(uint32LE: record.uncompressedSize)
            output.append(uint16LE: UInt16(record.nameData.count))
            output.append(uint16LE: 0)
            output.append(uint16LE: 0)
            output.append(uint16LE: 0)
            output.append(uint16LE: 0)
            output.append(uint32LE: 0)
            output.append(uint32LE: record.localHeaderOffset)
            output.append(record.nameData)
        }
        let centralSize = UInt32(output.count) - centralStart

        output.append(uint32LE: 0x06054B50)
        output.append(uint16LE: 0)
        output.append(uint16LE: 0)
        output.append(uint16LE: UInt16(records.count))
        output.append(uint16LE: UInt16(records.count))
        output.append(uint32LE: centralSize)
        output.append(uint32LE: centralStart)
        output.append(uint16LE: 0)
        return output
    }

    private static func parseZip(_ data: Data) throws -> [(path: String, isDirectory: Bool, data: Data)] {
        guard data.count >= 22 else {
            throw ArchiveError.corrupt(message: "ZIP archive is too short")
        }
        var eocdOffset: Int?
        let searchStart = max(0, data.count - 65_557)
        var i = data.count - 22
        while i >= searchStart {
            if data.readUInt32LE(at: i) == 0x06054B50 {
                eocdOffset = i
                break
            }
            i -= 1
        }
        guard let eocd = eocdOffset else {
            throw ArchiveError.corrupt(message: "Missing ZIP end of central directory")
        }
        let entryCount = Int(data.readUInt16LE(at: eocd + 10))
        let centralOffset = Int(data.readUInt32LE(at: eocd + 16))
        var cursor = centralOffset
        var results: [(String, Bool, Data)] = []

        for _ in 0..<entryCount {
            guard cursor + 46 <= data.count, data.readUInt32LE(at: cursor) == 0x02014B50 else {
                throw ArchiveError.corrupt(message: "Corrupt ZIP central directory")
            }
            let method = data.readUInt16LE(at: cursor + 10)
            let compSize = Int(data.readUInt32LE(at: cursor + 20))
            let uncompSize = Int(data.readUInt32LE(at: cursor + 24))
            let nameLen = Int(data.readUInt16LE(at: cursor + 28))
            let extraLen = Int(data.readUInt16LE(at: cursor + 30))
            let commentLen = Int(data.readUInt16LE(at: cursor + 32))
            let localOffset = Int(data.readUInt32LE(at: cursor + 42))
            let nameStart = cursor + 46
            guard nameStart + nameLen <= data.count else {
                throw ArchiveError.corrupt(message: "Truncated ZIP entry name")
            }
            let nameData = data.subdata(in: nameStart..<(nameStart + nameLen))
            let name = String(data: nameData, encoding: .utf8) ?? String(data: nameData, encoding: .isoLatin1) ?? ""
            cursor = nameStart + nameLen + extraLen + commentLen

            guard localOffset + 30 <= data.count, data.readUInt32LE(at: localOffset) == 0x04034B50 else {
                throw ArchiveError.corrupt(message: "Corrupt ZIP local header")
            }
            let localNameLen = Int(data.readUInt16LE(at: localOffset + 26))
            let localExtraLen = Int(data.readUInt16LE(at: localOffset + 28))
            let payloadStart = localOffset + 30 + localNameLen + localExtraLen
            guard payloadStart + compSize <= data.count else {
                throw ArchiveError.corrupt(message: "Truncated ZIP payload for \(name)")
            }
            let compressed = data.subdata(in: payloadStart..<(payloadStart + compSize))
            let uncompressed: Data
            if name.hasSuffix("/") || uncompSize == 0 {
                uncompressed = Data()
            } else if method == 0 {
                uncompressed = compressed
            } else if method == 8 {
                uncompressed = try DeflateCodec.rawInflate(compressed, expectedSize: uncompSize)
            } else {
                throw ArchiveError.unsupported(format: .zip, message: "Unsupported ZIP compression method \(method)")
            }
            let isDir = name.hasSuffix("/")
            results.append((name, isDir, isDir ? Data() : uncompressed))
        }
        return results
    }

    private static func writeOctal(_ data: inout Data, value: Int64, offset: Int, length: Int) {
        let str = String(format: "%0\(length - 1)o\0", value)
        let bytes = Array(str.utf8.prefix(length))
        data.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
    }

    private static func readCString(_ data: Data, start: Int, maxLength: Int) -> String {
        let end = min(data.count, start + maxLength)
        let slice = data.subdata(in: start..<end)
        let bytes = slice.prefix { $0 != 0 }
        return String(data: bytes, encoding: .utf8) ?? ""
    }

    private static func dosDateTime(_ date: Date) -> (UInt16, UInt16) {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, min(2107, comps.year ?? 2024)) - 1980
        let month = max(1, min(12, comps.month ?? 1))
        let day = max(1, min(31, comps.day ?? 1))
        let hour = max(0, min(23, comps.hour ?? 0))
        let minute = max(0, min(59, comps.minute ?? 0))
        let second = max(0, min(59, comps.second ?? 0)) / 2
        let dosTime = UInt16((hour << 11) | (minute << 5) | second)
        let dosDate = UInt16((year << 9) | (month << 5) | day)
        return (dosTime, dosDate)
    }
}

public enum LZ4FrameCodec {
    private static let magic: UInt32 = 0x184D2204

    public static func compress(_ input: Data) throws -> Data {
        var out = Data()
        out.append(uint32LE: magic)
        out.append(contentsOf: [0x60, 0x40]) // Version 01, block independence
        out.append(0x70) // 64 KB block max
        out.append(0x00) // Header checksum placeholder
        let blockSize = 64 * 1024
        var offset = 0
        while offset < input.count {
            let end = min(input.count, offset + blockSize)
            let chunk = input.subdata(in: offset..<end)
            offset = end
            let compressed = compressBlock(chunk)
            if compressed.count < chunk.count {
                out.append(uint32LE: UInt32(compressed.count))
                out.append(compressed)
            } else {
                out.append(uint32LE: UInt32(chunk.count) | 0x80000000)
                out.append(chunk)
            }
        }
        out.append(uint32LE: 0)
        return out
    }

    public static func decompress(_ input: Data) throws -> Data {
        guard input.count >= 7, input.readUInt32LE(at: 0) == magic else {
            throw ArchiveError.corrupt(message: "Invalid LZ4 frame magic")
        }
        let flg = input[4]
        let hasContentSize = (flg & 0x08) != 0
        let hasContentChecksum = (flg & 0x04) != 0
        let hasDictId = (flg & 0x01) != 0
        var offset = 7
        if hasContentSize { offset += 8 }
        if hasDictId { offset += 4 }
        var out = Data()
        while offset + 4 <= input.count {
            let blockHeader = input.readUInt32LE(at: offset)
            offset += 4
            if blockHeader == 0 { break }
            let isUncompressed = (blockHeader & 0x80000000) != 0
            let size = Int(blockHeader & 0x7FFFFFFF)
            guard offset + size <= input.count else {
                throw ArchiveError.corrupt(message: "Truncated LZ4 block")
            }
            let block = input.subdata(in: offset..<(offset + size))
            offset += size
            if isUncompressed {
                out.append(block)
            } else {
                out.append(try decompressBlock(block))
            }
        }
        if hasContentChecksum && offset + 4 <= input.count {
            offset += 4
        }
        return out
    }

    private static func compressBlock(_ src: Data) -> Data {
        let bytes = Array(src)
        var out: [UInt8] = []
        let minMatch = 4
        if bytes.count < 13 {
            var literalLen = bytes.count
            if literalLen >= 15 {
                out.append(15)
                literalLen -= 15
                while literalLen >= 255 {
                    out.append(255)
                    literalLen -= 255
                }
                out.append(UInt8(literalLen))
            } else {
                out.append(UInt8(literalLen))
            }
            out.append(contentsOf: bytes)
            return Data(out)
        }
        var hashTable = [Int](repeating: -1, count: 4096)
        var anchor = 0
        var pos = 0
        while pos + minMatch <= bytes.count {
            let key = hash4(bytes, pos)
            let candidate = hashTable[key]
            hashTable[key] = pos
            if candidate >= 0, pos - candidate <= 65535,
               bytes[candidate] == bytes[pos],
               bytes[candidate + 1] == bytes[pos + 1],
               bytes[candidate + 2] == bytes[pos + 2],
               bytes[candidate + 3] == bytes[pos + 3] {
                let literalLen = pos - anchor
                var matchLen = minMatch
                while pos + matchLen < bytes.count && bytes[candidate + matchLen] == bytes[pos + matchLen] {
                    matchLen += 1
                }
                let tokenLit = min(15, literalLen)
                let tokenMatch = min(15, matchLen - minMatch)
                out.append(UInt8((tokenLit << 4) | tokenMatch))
                appendLength(&out, literalLen - tokenLit)
                if literalLen > 0 {
                    out.append(contentsOf: bytes[anchor..<pos])
                }
                let distance = pos - candidate
                out.append(UInt8(distance & 0xFF))
                out.append(UInt8((distance >> 8) & 0xFF))
                appendLength(&out, (matchLen - minMatch) - tokenMatch)
                pos += matchLen
                anchor = pos
            } else {
                pos += 1
            }
        }
        let trailing = bytes.count - anchor
        if trailing > 0 {
            let tokenLit = min(15, trailing)
            out.append(UInt8(tokenLit << 4))
            appendLength(&out, trailing - tokenLit)
            out.append(contentsOf: bytes[anchor..<bytes.count])
        }
        return Data(out)
    }

    private static func decompressBlock(_ src: Data) throws -> Data {
        let bytes = Array(src)
        var out: [UInt8] = []
        var i = 0
        while i < bytes.count {
            let token = bytes[i]; i += 1
            var litLen = Int(token >> 4)
            if litLen == 15 {
                while i < bytes.count {
                    let b = Int(bytes[i]); i += 1
                    litLen += b
                    if b != 255 { break }
                }
            }
            guard i + litLen <= bytes.count else {
                throw ArchiveError.corrupt(message: "Corrupt LZ4 literal length")
            }
            out.append(contentsOf: bytes[i..<(i + litLen)])
            i += litLen
            if i >= bytes.count { break }
            guard i + 2 <= bytes.count else {
                throw ArchiveError.corrupt(message: "Corrupt LZ4 offset")
            }
            let offset = Int(bytes[i]) | (Int(bytes[i + 1]) << 8)
            i += 2
            guard offset > 0 && offset <= out.count else {
                throw ArchiveError.corrupt(message: "Invalid LZ4 back-reference offset")
            }
            var matchLen = Int(token & 0x0F)
            if matchLen == 15 {
                while i < bytes.count {
                    let b = Int(bytes[i]); i += 1
                    matchLen += b
                    if b != 255 { break }
                }
            }
            matchLen += 4
            var refPos = out.count - offset
            for _ in 0..<matchLen {
                out.append(out[refPos])
                refPos += 1
            }
        }
        return Data(out)
    }

    private static func hash4(_ bytes: [UInt8], _ pos: Int) -> Int {
        let v = UInt32(bytes[pos]) | (UInt32(bytes[pos + 1]) << 8) | (UInt32(bytes[pos + 2]) << 16) | (UInt32(bytes[pos + 3]) << 24)
        return Int((v &* 2654435761) >> 20) & 0xFFF
    }

    private static func appendLength(_ out: inout [UInt8], _ len: Int) {
        var remaining = len
        while remaining >= 255 {
            out.append(255)
            remaining -= 255
        }
        out.append(UInt8(remaining))
    }
}

private extension Data {
    mutating func append(uint16LE value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func append(uint32LE value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }

    func readUInt16LE(at offset: Int) -> UInt16 {
        guard offset + 2 <= count else { return 0 }
        let b0 = UInt16(self[startIndex + offset])
        let b1 = UInt16(self[startIndex + offset + 1])
        return b0 | (b1 << 8)
    }

    func readUInt32LE(at offset: Int) -> UInt32 {
        guard offset + 4 <= count else { return 0 }
        let b0 = UInt32(self[startIndex + offset])
        let b1 = UInt32(self[startIndex + offset + 1])
        let b2 = UInt32(self[startIndex + offset + 2])
        let b3 = UInt32(self[startIndex + offset + 3])
        return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    }
}
