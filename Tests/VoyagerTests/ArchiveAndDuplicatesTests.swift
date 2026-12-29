// SPDX-License-Identifier: GPL-3.0-only

import XCTest
@testable import VoyagerCore

final class ArchiveAndDuplicatesTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("VoyagerArchiveTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testArchiveEntryPathRejectsTraversalAndInvalidPaths() {
        XCTAssertEqual(try ArchiveEntryPath.parse("folder/file.txt"), ["folder", "file.txt"])
        XCTAssertEqual(try ArchiveEntryPath.parse("folder/sub/"), ["folder", "sub"])
        XCTAssertThrowsError(try ArchiveEntryPath.parse(""))
        XCTAssertThrowsError(try ArchiveEntryPath.parse("/etc/passwd"))
        XCTAssertThrowsError(try ArchiveEntryPath.parse("../escape.txt"))
        XCTAssertThrowsError(try ArchiveEntryPath.parse("a/../b"))
        XCTAssertThrowsError(try ArchiveEntryPath.parse("a/./b"))
        XCTAssertThrowsError(try ArchiveEntryPath.parse("C:\\Windows\\system32"))
        XCTAssertThrowsError(try ArchiveEntryPath.parse("bad\0name"))
        XCTAssertThrowsError(try ArchiveEntryPath.parse("a//b/"))
    }

    func testArchiveFormatDetectionAndStems() {
        XCTAssertEqual(ArchiveFormat.detect(fileName: "photos.tar.gz"), .tarGzip)
        XCTAssertEqual(ArchiveFormat.detect(fileName: "backup.TGZ"), .tarGzip)
        XCTAssertEqual(ArchiveFormat.detect(fileName: "data.json.gz"), .gzip)
        XCTAssertEqual(ArchiveFormat.detect(fileName: "bundle.zip"), .zip)
        XCTAssertEqual(ArchiveFormat.detect(fileName: "old.rar"), .rarUnsupported)
        XCTAssertFalse(ArchiveFormat.rarUnsupported.canExtract)
        XCTAssertEqual(ArchiveFormat.zip.stem(from: "my_docs.zip"), "my_docs")
        XCTAssertEqual(ArchiveFormat.zip.stem(from: ".zip"), "archive")
    }

    func testZipCreateAndExtractRoundTripWithReport() async throws {
        let provider = LocalFileProvider()
        let srcDir = try await provider.createDirectory(path: tempDir.path, name: "Source")
        let nested = try await provider.createDirectory(path: srcDir.path, name: "Nested")
        let fileA = try await provider.createFile(path: srcDir.path, name: "hello.txt")
        try await provider.writeData(path: fileA.path, data: Data(String(repeating: "Hello Voyager! ", count: 100).utf8), progress: nil)
        let fileB = try await provider.createFile(path: nested.path, name: "data.bin")
        try await provider.writeData(path: fileB.path, data: Data((0..<512).map { UInt8($0 & 0xFF) }), progress: nil)

        let archive = try await ArchiveService.createArchive(
            sourceProvider: provider,
            sourcePaths: [srcDir.path],
            destinationProvider: provider,
            destinationDirectory: tempDir.path,
            archiveName: "bundle",
            format: .zip
        )
        XCTAssertEqual(archive.name, "bundle.zip")
        XCTAssertGreaterThan(archive.size, 0)

        let inspection = try ArchivePreviewInspector.inspect(
            archiveData: try await provider.readData(path: archive.path),
            fileName: archive.name
        )
        XCTAssertEqual(inspection.format, .zip)
        XCTAssertEqual(inspection.fileCount, 2)
        XCTAssertEqual(inspection.unsafeEntryCount, 0)

        let outDir = try await provider.createDirectory(path: tempDir.path, name: "Extracted")
        let report = try await ArchiveService.extractArchive(
            archivePath: archive.path,
            archiveItem: archive,
            provider: provider,
            destinationDirectory: outDir.path
        )
        XCTAssertTrue(report.complete)
        XCTAssertEqual(report.extractedFiles, 2)
        XCTAssertEqual(report.root.name, "bundle")

        let restoredDir = PathUtilities.join(outDir.path, "bundle")
        let nestedList = try await provider.listFiles(path: PathUtilities.join(restoredDir, "Nested"))
        XCTAssertEqual(nestedList.map(\.name), ["data.bin"])
    }

    func testTarGzipGzipAndLz4RoundTrip() async throws {
        let provider = LocalFileProvider()
        let file = try await provider.createFile(path: tempDir.path, name: "sample.txt")
        let payload = Data(String(repeating: "Repeatable compressible text block. ", count: 200).utf8)
        try await provider.writeData(path: file.path, data: payload, progress: nil)

        let tarGz = try await ArchiveService.createArchive(
            sourceProvider: provider,
            sourcePaths: [file.path],
            destinationProvider: provider,
            destinationDirectory: tempDir.path,
            archiveName: "sample_archive",
            format: .tarGzip
        )
        XCTAssertEqual(tarGz.name, "sample_archive.tar.gz")
        let out1 = try await provider.createDirectory(path: tempDir.path, name: "OutTarGz")
        let rep1 = try await ArchiveService.extractArchive(
            archivePath: tarGz.path,
            archiveItem: tarGz,
            provider: provider,
            destinationDirectory: out1.path
        )
        XCTAssertTrue(rep1.complete)
        XCTAssertEqual(rep1.extractedFiles, 1)

        let gz = try await ArchiveService.createArchive(
            sourceProvider: provider,
            sourcePaths: [file.path],
            destinationProvider: provider,
            destinationDirectory: tempDir.path,
            archiveName: "sample.gz",
            format: .gzip
        )
        XCTAssertEqual(gz.name, "sample.gz")
        let out2 = try await provider.createDirectory(path: tempDir.path, name: "OutGz")
        let rep2 = try await ArchiveService.extractArchive(
            archivePath: gz.path,
            archiveItem: gz,
            provider: provider,
            destinationDirectory: out2.path
        )
        XCTAssertTrue(rep2.complete)
        let extractedGzFile = PathUtilities.join(PathUtilities.join(out2.path, "sample"), "sample")
        let readGz = try await provider.readData(path: extractedGzFile)
        XCTAssertEqual(readGz, payload)

        let lz4Data = try LZ4FrameCodec.compress(payload)
        let decodedLz4 = try LZ4FrameCodec.decompress(lz4Data)
        XCTAssertEqual(decodedLz4, payload)
    }

    func testCrc32AndChecksumVerification() {
        let data = Data("123456789".utf8)
        let crc = CRC32.compute(data)
        XCTAssertEqual(crc, 0xCBF43926)
        let hex = ChecksumVerificationEngine.crc32Hex(for: data)
        XCTAssertTrue(ChecksumVerificationEngine.verifyChecksum(data: data, expectedHex: hex, algorithm: .crc32))
        XCTAssertEqual(
            ChecksumVerificationEngine.sha256Hex(for: Data("abc".utf8)),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
    }

    func testDuplicateScannerAndVerifiedRemoval() async throws {
        let provider = LocalFileProvider()
        let d = try await provider.createDirectory(path: tempDir.path, name: "DupTest")
        let f1 = try await provider.createFile(path: d.path, name: "a.txt")
        let f2 = try await provider.createFile(path: d.path, name: "b.txt")
        let f3 = try await provider.createFile(path: d.path, name: "unique.txt")
        try await provider.writeData(path: f1.path, data: Data("same-content-12345".utf8), progress: nil)
        try await provider.writeData(path: f2.path, data: Data("same-content-12345".utf8), progress: nil)
        try await provider.writeData(path: f3.path, data: Data("unique-content-9999".utf8), progress: nil)

        let scanner = DuplicateScanner()
        let scan = try await scanner.scan(root: URL(fileURLWithPath: d.path))
        XCTAssertEqual(scan.groups.count, 1)
        XCTAssertEqual(scan.groups[0].files.count, 2)

        let group = scan.groups[0]
        let selected = Set([f1.path])
        // Removing all copies must fail
        do {
            _ = try await DuplicateRemoval.removeVerified(groups: [group], selected: Set(group.files.map(\.path)), scanner: scanner) { _ in }
            XCTFail("Should reject removing all copies")
        } catch {}

        let result = try await DuplicateRemoval.removeVerified(groups: [group], selected: selected, scanner: scanner) { path in
            try await provider.delete(path: path)
        }
        XCTAssertEqual(result.removed, selected)
        XCTAssertTrue(result.failures.isEmpty)
        let existsF1 = try await provider.exists(path: f1.path)
        let existsF2 = try await provider.exists(path: f2.path)
        XCTAssertFalse(existsF1)
        XCTAssertTrue(existsF2)
    }

    func testIntegrityManifestAndDirectoryComparison() async throws {
        let provider = LocalFileProvider()
        let dirA = try await provider.createDirectory(path: tempDir.path, name: "Left")
        let dirB = try await provider.createDirectory(path: tempDir.path, name: "Right")
        let f = try await provider.createFile(path: dirA.path, name: "file.txt")
        try await provider.writeData(path: f.path, data: Data("hello integrity".utf8), progress: nil)
        let fOther = try await provider.createFile(path: dirB.path, name: "file.txt")
        try await provider.writeData(path: fOther.path, data: Data("hello integrity".utf8), progress: nil)
        let fRightOnly = try await provider.createFile(path: dirB.path, name: "extra.txt")
        try await provider.writeData(path: fRightOnly.path, data: Data("extra".utf8), progress: nil)

        let manifest = try await FileIntegrityManifestService.buildManifest(provider: provider, directory: dirA.path, rootName: "Left")
        XCTAssertEqual(manifest.entries.count, 1)
        let report = try await FileIntegrityManifestService.verifyManifest(manifest, provider: provider, directory: dirA.path)
        XCTAssertTrue(report.isIntact)
        XCTAssertEqual(report.verifiedCount, 1)

        // Modify file and re-verify
        try await provider.writeData(path: f.path, data: Data("modified!".utf8), progress: nil)
        let reportModified = try await FileIntegrityManifestService.verifyManifest(manifest, provider: provider, directory: dirA.path)
        XCTAssertFalse(reportModified.isIntact)
        XCTAssertEqual(reportModified.modifiedPaths, ["file.txt"])

        let diff = try await DirectoryComparisonEngine.compare(
            leftProvider: provider,
            leftRoot: dirA.path,
            rightProvider: provider,
            rightRoot: dirB.path
        )
        XCTAssertEqual(diff.rightOnlyCount, 1)
        XCTAssertGreaterThanOrEqual(diff.modifiedCount, 0)
    }

    func testStorageAnalysisAndSharedSearch() async throws {
        let provider = LocalFileProvider()
        let downloads = try await provider.createDirectory(path: tempDir.path, name: "Downloads")
        let oldFile = try await provider.createFile(path: downloads.path, name: "old.zip")
        try await provider.writeData(path: oldFile.path, data: Data(repeating: 1, count: 100), progress: nil)

        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let entries = [
            FileItem(name: "old.zip", path: PathUtilities.join(downloads.path, "old.zip"), isDirectory: false, size: 200 * 1024 * 1024, lastModified: now.addingTimeInterval(-40 * 86_400)),
            FileItem(name: "photo.jpg", path: "/Media/photo.jpg", isDirectory: false, size: 5000, lastModified: now.addingTimeInterval(-120 * 86_400)),
            FileItem(name: "recent.txt", path: "/Documents/recent.txt", isDirectory: false, size: 10, lastModified: now),
        ]
        let analysis = StorageAnalyzer.summarize(entries: entries, now: now)
        XCTAssertEqual(analysis.largeFiles.count, 1)
        XCTAssertEqual(analysis.reviews[.archives]?.count, 1)
        XCTAssertEqual(analysis.reviews[.oldDownloads]?.count, 1)
        XCTAssertEqual(analysis.reviews[.oldMedia]?.count, 1)

        let results = SharedStorageSearch.search(roots: [tempDir], query: "old")
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].file.name, "old.zip")
    }
}
