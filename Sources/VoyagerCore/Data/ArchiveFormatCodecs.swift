// SPDX-License-Identifier: GPL-3.0-only

import CryptoKit
import Foundation

public struct ArchiveInspectorEntry: Identifiable, Equatable, Sendable {
    public var id: String { "\(path):\(isDirectory)" }
    public let path: String
    public let isDirectory: Bool
    public let uncompressedSize: Int64
    public let isSafePath: Bool

    public init(path: String, isDirectory: Bool, uncompressedSize: Int64, isSafePath: Bool) {
        self.path = path
        self.isDirectory = isDirectory
        self.uncompressedSize = uncompressedSize
        self.isSafePath = isSafePath
    }
}

public struct ArchiveInspectionResult: Equatable, Sendable {
    public let format: ArchiveFormat
    public let entries: [ArchiveInspectorEntry]
    public let totalUncompressedBytes: Int64
    public let unsafeEntryCount: Int
    public let directoryCount: Int
    public let fileCount: Int

    public init(
        format: ArchiveFormat,
        entries: [ArchiveInspectorEntry],
        totalUncompressedBytes: Int64,
        unsafeEntryCount: Int,
        directoryCount: Int,
        fileCount: Int
    ) {
        self.format = format
        self.entries = entries
        self.totalUncompressedBytes = totalUncompressedBytes
        self.unsafeEntryCount = unsafeEntryCount
        self.directoryCount = directoryCount
        self.fileCount = fileCount
    }
}

public enum ArchivePreviewInspector {
    public static func inspect(archiveData: Data, fileName: String) throws -> ArchiveInspectionResult {
        guard let format = ArchiveFormat.detect(fileName: fileName), format.canExtract else {
            throw ArchiveError.unsupported(format: ArchiveFormat.detect(fileName: fileName), message: "Unsupported archive format: \(fileName)")
        }
        var rawEntries: [(path: String, isDir: Bool, size: Int64, safe: Bool)] = []

        switch format {
        case .zip:
            rawEntries = try inspectZipCentralDirectory(archiveData)
        case .tar:
            rawEntries = inspectTarHeaders(archiveData)
        case .tarGzip:
            let tarData = try DeflateCodec.gzipDecompress(archiveData)
            rawEntries = inspectTarHeaders(tarData)
        case .tarLz4:
            let tarData = try LZ4FrameCodec.decompress(archiveData)
            rawEntries = inspectTarHeaders(tarData)
        case .gzip:
            let payload = try DeflateCodec.gzipDecompress(archiveData)
            let name = format.stem(from: fileName)
            rawEntries = [(name, false, Int64(payload.count), true)]
        case .lz4:
            let payload = try LZ4FrameCodec.decompress(archiveData)
            let name = format.stem(from: fileName)
            rawEntries = [(name, false, Int64(payload.count), true)]
        default:
            throw ArchiveError.unsupported(format: format, message: "\(format.rawValue) inspection is not supported")
        }

        let mapped = rawEntries.map { item in
            ArchiveInspectorEntry(
                path: item.path,
                isDirectory: item.isDir,
                uncompressedSize: item.size,
                isSafePath: item.safe
            )
        }
        let totalBytes = mapped.reduce(Int64(0)) { $0 + $1.uncompressedSize }
        let unsafeCount = mapped.filter { !$0.isSafePath }.count
        let dirCount = mapped.filter(\.isDirectory).count
        let fileCount = mapped.count - dirCount
        return ArchiveInspectionResult(
            format: format,
            entries: mapped,
            totalUncompressedBytes: totalBytes,
            unsafeEntryCount: unsafeCount,
            directoryCount: dirCount,
            fileCount: fileCount
        )
    }

    private static func inspectZipCentralDirectory(_ data: Data) throws -> [(String, Bool, Int64, Bool)] {
        guard data.count >= 22 else {
            throw ArchiveError.corrupt(message: "ZIP archive is too short")
        }
        var eocd: Int?
        let searchStart = max(0, data.count - 65_557)
        var i = data.count - 22
        while i >= searchStart {
            if readUInt32LE(data, at: i) == 0x06054B50 {
                eocd = i
                break
            }
            i -= 1
        }
        guard let eocd else {
            throw ArchiveError.corrupt(message: "Missing ZIP end of central directory")
        }
        let entryCount = Int(readUInt16LE(data, at: eocd + 10))
        let centralOffset = Int(readUInt32LE(data, at: eocd + 16))
        var cursor = centralOffset
        var output: [(String, Bool, Int64, Bool)] = []
        for _ in 0..<entryCount {
            guard cursor + 46 <= data.count, readUInt32LE(data, at: cursor) == 0x02014B50 else {
                throw ArchiveError.corrupt(message: "Corrupt ZIP central directory header")
            }
            let uncompSize = Int64(readUInt32LE(data, at: cursor + 24))
            let nameLen = Int(readUInt16LE(data, at: cursor + 28))
            let extraLen = Int(readUInt16LE(data, at: cursor + 30))
            let commentLen = Int(readUInt16LE(data, at: cursor + 32))
            let nameStart = cursor + 46
            guard nameStart + nameLen <= data.count else {
                throw ArchiveError.corrupt(message: "Truncated ZIP entry filename")
            }
            let nameData = data.subdata(in: nameStart..<(nameStart + nameLen))
            let name = String(data: nameData, encoding: .utf8) ?? String(data: nameData, encoding: .isoLatin1) ?? ""
            cursor = nameStart + nameLen + extraLen + commentLen
            let isDir = name.hasSuffix("/")
            let safe = (try? ArchiveEntryPath.parse(name)) != nil
            output.append((name, isDir, isDir ? 0 : uncompSize, safe))
        }
        return output
    }

    private static func inspectTarHeaders(_ data: Data) -> [(String, Bool, Int64, Bool)] {
        var output: [(String, Bool, Int64, Bool)] = []
        var offset = 0
        var nextLongName: String?
        while offset + 512 <= data.count {
            let block = data.subdata(in: offset..<(offset + 512))
            if block.allSatisfy({ $0 == 0 }) { break }
            offset += 512
            let sizeField = readCString(block, start: 124, maxLength: 12).trimmingCharacters(in: .whitespaces)
            let size = Int64(sizeField, radix: 8) ?? 0
            let typeFlag = block[156]
            let prefix = readCString(block, start: 345, maxLength: 155)
            let rawName = readCString(block, start: 0, maxLength: 100)
            let padded = Int((size + 511) & ~511)
            guard offset + Int(size) <= data.count else { break }
            let payload = data.subdata(in: offset..<(offset + Int(size)))
            offset += padded
            if typeFlag == UInt8(ascii: "L") {
                nextLongName = String(data: payload, encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\0\n"))
                continue
            }
            if typeFlag == UInt8(ascii: "x") || typeFlag == UInt8(ascii: "g") { continue }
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
            let isDir = typeFlag == UInt8(ascii: "5") || fullName.hasSuffix("/")
            let safe = (try? ArchiveEntryPath.parse(fullName)) != nil
            output.append((fullName, isDir, isDir ? 0 : size, safe))
        }
        return output
    }

    private static func readCString(_ data: Data, start: Int, maxLength: Int) -> String {
        let end = min(data.count, start + maxLength)
        let slice = data.subdata(in: start..<end)
        let bytes = slice.prefix { $0 != 0 }
        return String(data: bytes, encoding: .utf8) ?? ""
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        guard offset + 2 <= data.count else { return 0 }
        return UInt16(data[data.startIndex + offset]) | (UInt16(data[data.startIndex + offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        guard offset + 4 <= data.count else { return 0 }
        let b0 = UInt32(data[data.startIndex + offset])
        let b1 = UInt32(data[data.startIndex + offset + 1])
        let b2 = UInt32(data[data.startIndex + offset + 2])
        let b3 = UInt32(data[data.startIndex + offset + 3])
        return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    }
}

public enum DirectorySyncState: String, Equatable, Sendable {
    case identical
    case leftOnly
    case rightOnly
    case modified
    case typeMismatch
}

public struct DirectoryDiffEntry: Identifiable, Equatable, Sendable {
    public var id: String { relativePath }
    public let relativePath: String
    public let leftItem: FileItem?
    public let rightItem: FileItem?
    public let state: DirectorySyncState

    public init(relativePath: String, leftItem: FileItem?, rightItem: FileItem?, state: DirectorySyncState) {
        self.relativePath = relativePath
        self.leftItem = leftItem
        self.rightItem = rightItem
        self.state = state
    }
}

public struct DirectoryDiffSummary: Equatable, Sendable {
    public let entries: [DirectoryDiffEntry]
    public let leftOnlyCount: Int
    public let rightOnlyCount: Int
    public let modifiedCount: Int
    public let identicalCount: Int

    public var totalDifferences: Int {
        leftOnlyCount + rightOnlyCount + modifiedCount
    }
}

public enum DirectoryComparisonEngine {
    public static func compare(
        leftProvider: FileProvider,
        leftRoot: String,
        rightProvider: FileProvider,
        rightRoot: String,
        maxDepth: Int = 8
    ) async throws -> DirectoryDiffSummary {
        var leftFlat: [String: FileItem] = [:]
        var rightFlat: [String: FileItem] = [:]
        try await collect(provider: leftProvider, directory: leftRoot, prefix: "", depth: 0, maxDepth: maxDepth, into: &leftFlat)
        try await collect(provider: rightProvider, directory: rightRoot, prefix: "", depth: 0, maxDepth: maxDepth, into: &rightFlat)

        let allPaths = Set(leftFlat.keys).union(Set(rightFlat.keys)).sorted()
        var entries: [DirectoryDiffEntry] = []
        var leftOnly = 0
        var rightOnly = 0
        var modified = 0
        var identical = 0

        for path in allPaths {
            let l = leftFlat[path]
            let r = rightFlat[path]
            if let l, r == nil {
                leftOnly += 1
                entries.append(DirectoryDiffEntry(relativePath: path, leftItem: l, rightItem: nil, state: .leftOnly))
            } else if l == nil, let r {
                rightOnly += 1
                entries.append(DirectoryDiffEntry(relativePath: path, leftItem: nil, rightItem: r, state: .rightOnly))
            } else if let l, let r {
                if l.isDirectory != r.isDirectory {
                    modified += 1
                    entries.append(DirectoryDiffEntry(relativePath: path, leftItem: l, rightItem: r, state: .typeMismatch))
                } else if l.isDirectory {
                    identical += 1
                    entries.append(DirectoryDiffEntry(relativePath: path, leftItem: l, rightItem: r, state: .identical))
                } else if l.size != r.size || abs(l.lastModified.timeIntervalSince1970 - r.lastModified.timeIntervalSince1970) > 2.0 {
                    modified += 1
                    entries.append(DirectoryDiffEntry(relativePath: path, leftItem: l, rightItem: r, state: .modified))
                } else {
                    identical += 1
                    entries.append(DirectoryDiffEntry(relativePath: path, leftItem: l, rightItem: r, state: .identical))
                }
            }
        }
        return DirectoryDiffSummary(
            entries: entries,
            leftOnlyCount: leftOnly,
            rightOnlyCount: rightOnly,
            modifiedCount: modified,
            identicalCount: identical
        )
    }

    private static func collect(
        provider: FileProvider,
        directory: String,
        prefix: String,
        depth: Int,
        maxDepth: Int,
        into map: inout [String: FileItem]
    ) async throws {
        guard depth <= maxDepth else { return }
        let children = try await provider.listFiles(path: directory)
        for child in children {
            let rel = prefix.isEmpty ? child.name : "\(prefix)/\(child.name)"
            map[rel] = child
            if child.isDirectory {
                try await collect(
                    provider: provider,
                    directory: child.path,
                    prefix: rel,
                    depth: depth + 1,
                    maxDepth: maxDepth,
                    into: &map
                )
            }
        }
    }
}

public enum ChecksumVerificationEngine {
    public static func sha256Hex(for data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func md5Hex(for data: Data) -> String {
        Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func crc32Hex(for data: Data) -> String {
        String(format: "%08x", CRC32.compute(data))
    }

    public static func verifyChecksum(
        data: Data,
        expectedHex: String,
        algorithm: ChecksumAlgorithm
    ) -> Bool {
        let normalizedExpected = expectedHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let actual: String
        switch algorithm {
        case .sha256: actual = sha256Hex(for: data)
        case .md5: actual = md5Hex(for: data)
        case .crc32: actual = crc32Hex(for: data)
        }
        return actual == normalizedExpected
    }
}

public enum ChecksumAlgorithm: String, CaseIterable, Sendable {
    case sha256 = "SHA-256"
    case md5 = "MD5"
    case crc32 = "CRC-32"
}

public enum RemotePathNormalization {
    public static func canonicalizeWebDavHref(_ href: String) -> String {
        let decoded = href.removingPercentEncoding ?? href
        if decoded.hasPrefix("http://") || decoded.hasPrefix("https://"),
           let components = URLComponents(string: decoded) {
            return PathUtilities.normalize(components.path)
        }
        return PathUtilities.normalize(decoded)
    }

    public static func quotePathSegments(_ path: String) -> String {
        let parts = PathUtilities.normalize(path).split(separator: "/").map(String.init)
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        return "/" + parts.map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0 }.joined(separator: "/")
    }
}

public enum StorageQuotaEstimator {
    public struct Estimate: Equatable, Sendable {
        public let usedBytes: Int64
        public let freeBytes: Int64
        public let totalBytes: Int64
        public let fileCount: Int
        public let directoryCount: Int
    }

    public static func estimate(for items: [FileItem], volumeInfo: StorageInfo) -> Estimate {
        let files = items.filter { !$0.isDirectory }
        let dirs = items.filter(\.isDirectory)
        let listedBytes = files.reduce(Int64(0)) { $0 + $1.size }
        let used = max(volumeInfo.usedBytes, listedBytes)
        return Estimate(
            usedBytes: used,
            freeBytes: max(0, volumeInfo.totalBytes - used),
            totalBytes: volumeInfo.totalBytes,
            fileCount: files.count,
            directoryCount: dirs.count
        )
    }
}

public enum TransferBandwidthTracker {
    public static func formatSpeed(bytesPerSecond: Double) -> String {
        if bytesPerSecond <= 0 { return "0 B/s" }
        let units = ["B/s", "KB/s", "MB/s", "GB/s"]
        var value = bytesPerSecond
        var idx = 0
        while value >= 1024 && idx < units.count - 1 {
            value /= 1024
            idx += 1
        }
        return String(format: "%.1f %@", value, units[idx])
    }

    public static func formatETA(remainingBytes: Int64, bytesPerSecond: Double) -> String {
        guard remainingBytes > 0, bytesPerSecond > 0 else { return "—" }
        let seconds = Double(remainingBytes) / bytesPerSecond
        if seconds < 60 {
            return String(format: "%.0fs", seconds)
        } else if seconds < 3600 {
            return String(format: "%.0fm %.0fs", floor(seconds / 60), seconds.truncatingRemainder(dividingBy: 60))
        } else {
            let hours = floor(seconds / 3600)
            let minutes = floor((seconds.truncatingRemainder(dividingBy: 3600)) / 60)
            return String(format: "%.0fh %.0fm", hours, minutes)
        }
    }
}
