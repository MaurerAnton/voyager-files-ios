// SPDX-License-Identifier: GPL-3.0-only

import XCTest
@testable import VoyagerCore

final class ModelAndUtilityTests: XCTestCase {
    func testFileItemExtensionAndMimeTypes() {
        let img = FileItem(name: "vacation.heic", path: "/tmp/vacation.heic", isDirectory: false, size: 2048)
        XCTAssertEqual(img.extensionName, "heic")
        XCTAssertEqual(img.mimeType, "image/heic")
        XCTAssertTrue(img.isImage)
        XCTAssertFalse(img.isVideo)
        XCTAssertEqual(img.formattedSize, "2 KB")

        let dir = FileItem(name: "folder.jpg", path: "/tmp/folder.jpg", isDirectory: true)
        XCTAssertEqual(dir.extensionName, "")
        XCTAssertEqual(dir.mimeType, "inode/directory")
        XCTAssertFalse(dir.isImage)

        let archive = FileItem(name: "backup.tar.gz", path: "/backup.tar.gz", isDirectory: false, size: 500)
        XCTAssertEqual(archive.extensionName, "gz")
        XCTAssertTrue(archive.isArchive)

        let pdf = FileItem(name: "report.PDF", path: "/report.PDF", isDirectory: false, size: 1024)
        XCTAssertTrue(pdf.isPdf)
        XCTAssertEqual(pdf.mimeType, "application/pdf")

        let apk = FileItem(name: "app.apk", path: "/app.apk", isDirectory: false, size: 10_000)
        XCTAssertTrue(apk.isApk)
    }

    func testFileSizeFormatting() {
        XCTAssertEqual(FileSizeFormatter.format(0), "0 B")
        XCTAssertEqual(FileSizeFormatter.format(-10), "0 B")
        XCTAssertTrue(FileSizeFormatter.format(1024).contains("KB"))
        XCTAssertTrue(FileSizeFormatter.format(1024 * 1024).contains("MB"))
        XCTAssertTrue(FileSizeFormatter.format(1024 * 1024 * 1024).contains("GB"))
    }

    func testFileTypeFilterMatching() {
        let folder = FileItem(name: "Docs", path: "/Docs", isDirectory: true)
        let image = FileItem(name: "a.png", path: "/a.png", isDirectory: false, size: 100)
        let video = FileItem(name: "b.mp4", path: "/b.mp4", isDirectory: false, size: 100)
        let audio = FileItem(name: "c.mp3", path: "/c.mp3", isDirectory: false, size: 100)
        let doc = FileItem(name: "d.pdf", path: "/d.pdf", isDirectory: false, size: 100)
        let text = FileItem(name: "e.swift", path: "/e.swift", isDirectory: false, size: 100)
        let zip = FileItem(name: "f.zip", path: "/f.zip", isDirectory: false, size: 100)
        let apk = FileItem(name: "g.apk", path: "/g.apk", isDirectory: false, size: 100)

        XCTAssertTrue(FileTypeFilter.all.matches(folder))
        XCTAssertTrue(FileTypeFilter.folders.matches(folder))
        XCTAssertFalse(FileTypeFilter.folders.matches(image))
        XCTAssertTrue(FileTypeFilter.images.matches(image))
        XCTAssertTrue(FileTypeFilter.videos.matches(video))
        XCTAssertTrue(FileTypeFilter.audio.matches(audio))
        XCTAssertTrue(FileTypeFilter.documents.matches(doc))
        XCTAssertTrue(FileTypeFilter.documents.matches(text))
        XCTAssertTrue(FileTypeFilter.archives.matches(zip))
        XCTAssertTrue(FileTypeFilter.apps.matches(apk))
    }

    func testBrowseStateVisibleFilesAndReconciledSelection() {
        let files = [
            FileItem(name: "Alpha.txt", path: "/Alpha.txt", isDirectory: false),
            FileItem(name: "beta.png", path: "/beta.png", isDirectory: false),
            FileItem(name: "alpha.png", path: "/alpha.png", isDirectory: false),
        ]
        var state = BrowseState(
            currentPath: "/",
            files: files,
            selectedFiles: ["/Alpha.txt", "/beta.png"],
            searchQuery: "alpha",
            fileTypeFilter: .images
        )
        XCTAssertEqual(state.visibleFiles.map(\.name), ["alpha.png"])
        XCTAssertEqual(state.reconciledSelection, ["/alpha.png"])
    }

    func testCategorySortOrderModes() {
        let a = FileItem(name: "b.txt", path: "/b.txt", isDirectory: false, size: 10, lastModified: Date(timeIntervalSince1970: 100))
        let b = FileItem(name: "a.txt", path: "/a.txt", isDirectory: false, size: 50, lastModified: Date(timeIntervalSince1970: 300))
        let c = FileItem(name: "c.md", path: "/c.md", isDirectory: false, size: 30, lastModified: Date(timeIntervalSince1970: 200))

        let byName = CategorySort(by: .name, order: .ascending).applyTo([a, b, c])
        XCTAssertEqual(byName.map(\.name), ["a.txt", "b.txt", "c.md"])

        let bySizeDesc = CategorySort(by: .size, order: .descending).applyTo([a, b, c])
        XCTAssertEqual(bySizeDesc.map(\.name), ["a.txt", "c.md", "b.txt"])

        let byDateAsc = CategorySort(by: .date, order: .ascending).applyTo([b, c, a])
        XCTAssertEqual(byDateAsc.map(\.name), ["b.txt", "c.md", "a.txt"])

        let byType = CategorySort(by: .type, order: .ascending).applyTo([a, b, c])
        XCTAssertEqual(byType.last?.name, "c.md")
    }

    func testLocalFileVisibility() {
        let normal = FileItem(name: "notes.txt", path: "/notes.txt", isDirectory: false, source: .local)
        XCTAssertEqual(LocalFileVisibility.targetName(for: normal), ".notes.txt")

        let hidden = FileItem(name: ".notes.txt", path: "/.notes.txt", isDirectory: false, source: .local)
        XCTAssertEqual(LocalFileVisibility.targetName(for: hidden), "notes.txt")

        let remote = FileItem(name: "notes.txt", path: "/notes.txt", isDirectory: false, source: .webdav)
        XCTAssertNil(LocalFileVisibility.targetName(for: remote))

        let dotsOnly = FileItem(name: "...", path: "/...", isDirectory: false, source: .local)
        XCTAssertNil(LocalFileVisibility.targetName(for: dotsOnly))

        let slashName = FileItem(name: "a/b", path: "/a/b", isDirectory: false, source: .local)
        XCTAssertNil(LocalFileVisibility.targetName(for: slashName))
    }

    func testFileNameValidator() {
        XCTAssertEqual(FileNameValidator.validate("  report.txt  "), .valid("report.txt"))
        XCTAssertNil(FileNameValidator.validate("").validName)
        XCTAssertNil(FileNameValidator.validate("   ").validName)
        XCTAssertNil(FileNameValidator.validate(".").validName)
        XCTAssertNil(FileNameValidator.validate("..").validName)
        XCTAssertNil(FileNameValidator.validate("foo/bar").validName)
        XCTAssertNil(FileNameValidator.validate("foo\u{0007}bar").validName)
    }

    func testArchiveNameValidator() {
        XCTAssertEqual(ArchiveNameValidator.validate("backup", format: .zip), .valid("backup.zip"))
        XCTAssertEqual(ArchiveNameValidator.validate("backup.tar.gz", format: .tarGzipip), .valid("backup.tar.gz"))
        XCTAssertEqual(ArchiveNameValidator.validate("photos", format: .tarGzip), .valid("photos.tar.gz"))
        XCTAssertNil(ArchiveNameValidator.validate("   ", format: .zip).validName)
    }

    func testConnectionFormValidator() {
        XCTAssertTrue(ConnectionFormValidator.validate(
            name: "My SFTP",
            host: "example.com",
            portText: "22",
            username: "alice",
            shareName: "",
            connectionProtocol: .sftp
        ).isEmpty)

        let smbErrors = ConnectionFormValidator.validate(
            name: "NAS",
            host: "192.168.1.10",
            portText: "445",
            username: "",
            shareName: "",
            connectionProtocol: .smb
        )
        XCTAssertEqual(smbErrors.count, 2)

        let badPort = ConnectionFormValidator.validate(
            name: "Bad",
            host: "host",
            portText: "99999",
            username: "u",
            shareName: "",
            connectionProtocol: .ftp
        )
        XCTAssertFalse(badPort.isEmpty)
    }

    func testPathUtilitiesAndBreadcrumbs() {
        XCTAssertEqual(PathUtilities.normalize("/a/b/../c//d/"), "/a/c/d")
        XCTAssertEqual(PathUtilities.parent(of: "/a/b/c.txt"), "/a/b")
        XCTAssertEqual(PathUtilities.parent(of: "/"), "/")
        XCTAssertEqual(PathUtilities.fileName(of: "/a/b/c.txt"), "c.txt")
        XCTAssertEqual(PathUtilities.join("/", "test.txt"), "/test.txt")
        XCTAssertEqual(PathUtilities.join("/a/b", "c"), "/a/b/c")
        XCTAssertTrue(PathUtilities.isDescendant("/a/b/c", of: "/a/b"))
        XCTAssertFalse(PathUtilities.isDescendant("/a/bc", of: "/a/b"))

        let crumbs = PathUtilities.breadcrumbs(for: "/Users/demo/Docs")
        XCTAssertEqual(crumbs.map(\.title), ["/", "Users", "demo", "Docs"])
        XCTAssertEqual(crumbs.map(\.path), ["/", "/Users", "/Users/demo", "/Users/demo/Docs"])
    }

    func testHomeLayoutPersistenceAndReorder() {
        let defaultLayout = HomeLayout.defaultLayout
        XCTAssertEqual(defaultLayout.visibleSections.count, HomeSection.allCases.count)

        let moved = defaultLayout.move(section: .storage, offset: 2).move(section: .storage, offset: 1)
        XCTAssertEqual(moved.sectionOrder[0], .storage)

        let hidden = moved.withVisibility(section: .recentFiles, visible: false)
        XCTAssertFalse(hidden.visibleSections.contains(.recentFiles))

        let restored = HomeLayout.fromPersisted(order: hidden.persistedOrder, hidden: hidden.persistedHidden)
        XCTAssertEqual(restored.sectionOrder, moved.sectionOrder)
        XCTAssertTrue(restored.hiddenSections.contains(.recentFiles))

        let partial = HomeLayout.fromPersisted(order: "FOLDERS,UNKNOWN", hidden: nil)
        XCTAssertEqual(partial.sectionOrder.count, HomeSection.allCases.count)
        XCTAssertEqual(partial.sectionOrder.first, .folders)
    }

    func testSearchBarModeAndSessionTimeoutDefaults() {
        XCTAssertEqual(SearchBarMode.fromName(nil), .top)
        XCTAssertEqual(SearchBarMode.fromName("BOTTOM"), .bottom)
        XCTAssertEqual(SearchBarMode.fromName("invalid"), .top)

        XCTAssertEqual(SessionAutoCloseTimeout.fromName(nil), .fifteenMinutes)
        XCTAssertEqual(SessionAutoCloseTimeout.fromName("ONE_HOUR").durationMillis, 3_600_000)
        XCTAssertEqual(SessionAutoCloseTimeout.fromName("bogus"), .fifteenMinutes)
    }

    func testStorageVolumeMerger() {
        let primary = "/storage/emulated/0"
        let platform = [
            StorageVolumeInfo(description: "Internal storage", path: primary + "/", isPrimary: true, isRemovable: false, state: StorageVolumeInfo.stateMounted),
            StorageVolumeInfo(description: "Unmounted USB", path: nil, isPrimary: false, isRemovable: true, state: StorageVolumeInfo.stateUnmounted),
        ]
        let merged = StorageVolumeMerger.merge(
            platformVolumes: platform,
            fallbackPaths: [primary, "/storage/sdcard1", "/storage/sdcard1/"],
            primaryPath: primary
        )
        XCTAssertTrue(merged[0].isPrimary)
        XCTAssertEqual(merged.count, 3)
        XCTAssertTrue(merged.contains { $0.path == "/storage/sdcard1" })
    }

    func testShareIntentPlanAndUiTextResolution() {
        let single = FileItem(name: "a.png", path: "/a.png", isDirectory: false, source: .local)
        let singleVideo = FileItem(name: "b.mp4", path: "/b.mp4", isDirectory: false, source: .local)
        let remote = FileItem(name: "r.txt", path: "/r.txt", isDirectory: false, source: .sftp)
        let folder = FileItem(name: "dir", path: "/dir", isDirectory: true, source: .local)

        XCTAssertEqual(ShareIntentPlan.forFiles([single])?.mimeType, "image/png")
        XCTAssertEqual(ShareIntentPlan.forFiles([single, singleVideo])?.mimeType, "*/*")
        XCTAssertNil(ShareIntentPlan.forFiles([remote]))
        XCTAssertNil(ShareIntentPlan.forFiles([folder]))

        let msg = UiText.resource("storage_external_numbered", args: ["2"]).resolved
        XCTAssertEqual(msg, "External storage 2")
    }

    func testRemoteConnectionDefaultsAndKnownHostsStore() {
        let sftp = RemoteConnection(name: "Box", connectionProtocol: .sftp, host: "sftp.example.com")
        XCTAssertEqual(sftp.port, 22)
        XCTAssertFalse(sftp.useTls)

        let dav = RemoteConnection(name: "Cloud", connectionProtocol: .webdav, host: "dav.example.com")
        XCTAssertEqual(dav.port, 443)
        XCTAssertTrue(dav.useTls)

        var store = SftpKnownHostsStore()
        let unknown = store.verify(host: "10.0.0.1", port: 22, algorithm: "ssh-ed25519", fingerprint: "SHA256:abc", publicKeyBase64: "AAA")
        XCTAssertEqual(unknown, .unknown(host: "10.0.0.1", port: 22, algorithm: "ssh-ed25519", fingerprint: "SHA256:abc"))

        store.trust(SftpKnownHostKey(host: "10.0.0.1", port: 22, algorithm: "ssh-ed25519", fingerprint: "SHA256:abc", publicKeyBase64: "AAA"))
        let trusted = store.verify(host: "10.0.0.1", port: 22, algorithm: "ssh-ed25519", fingerprint: "SHA256:abc", publicKeyBase64: "AAA")
        XCTAssertEqual(trusted, .trusted)

        let mismatch = store.verify(host: "10.0.0.1", port: 22, algorithm: "ssh-ed25519", fingerprint: "SHA256:evil", publicKeyBase64: "BBB")
        if case .mismatch(_, _, _, let expected, let actual) = mismatch {
            XCTAssertEqual(expected, "SHA256:abc")
            XCTAssertEqual(actual, "SHA256:evil")
        } else {
            XCTFail("Expected mismatch result")
        }
    }
}
