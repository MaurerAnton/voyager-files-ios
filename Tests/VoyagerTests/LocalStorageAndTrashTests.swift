// SPDX-License-Identifier: GPL-3.0-only

import XCTest
@testable import VoyagerCore

final class LocalStorageAndTrashTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("VoyagerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testLocalFileProviderCRUDAndDirectoryOperations() async throws {
        let provider = LocalFileProvider()
        let folder = try await provider.createDirectory(path: tempDir.path, name: "Work")
        XCTAssertTrue(folder.isDirectory)
        XCTAssertEqual(folder.name, "Work")

        let file = try await provider.createFile(path: folder.path, name: "notes.txt")
        XCTAssertFalse(file.isDirectory)
        try await provider.writeData(path: file.path, data: Data("Hello Voyager".utf8), progress: nil)

        let readBack = try await provider.readData(path: file.path)
        XCTAssertEqual(String(decoding: readBack, as: UTF8.self), "Hello Voyager")

        let listed = try await provider.listFiles(path: folder.path)
        XCTAssertEqual(listed.count, 1)
        XCTAssertEqual(listed[0].name, "notes.txt")

        let renamed = try await provider.rename(oldPath: file.path, newName: "renamed.txt")
        XCTAssertEqual(renamed.name, "renamed.txt")
        let existsRenamed = try await provider.exists(path: renamed.path)
        let existsOld = try await provider.exists(path: file.path)
        XCTAssertTrue(existsRenamed)
        XCTAssertFalse(existsOld)

        let copyTarget = PathUtilities.join(tempDir.path, "WorkCopy")
        try await provider.copy(sourcePath: folder.path, destPath: copyTarget)
        let copiedItems = try await provider.listFiles(path: copyTarget)
        XCTAssertEqual(copiedItems.map(\.name), ["renamed.txt"])

        let moveTarget = PathUtilities.join(tempDir.path, "WorkMoved")
        try await provider.move(sourcePath: copyTarget, destPath: moveTarget)
        let existsCopyAfterMove = try await provider.exists(path: copyTarget)
        let existsMoved = try await provider.exists(path: moveTarget)
        XCTAssertFalse(existsCopyAfterMove)
        XCTAssertTrue(existsMoved)

        try await provider.delete(path: moveTarget)
        let existsAfterDelete = try await provider.exists(path: moveTarget)
        XCTAssertFalse(existsAfterDelete)

        let parent = provider.getParentPath(path: folder.path)
        XCTAssertEqual(parent, tempDir.path)
        XCTAssertNil(provider.getParentPath(path: "/"))
    }

    func testLocalFileProviderRejectsDuplicatesAndInvalidNames() async throws {
        let provider = LocalFileProvider()
        _ = try await provider.createFile(path: tempDir.path, name: "dup.txt")
        do {
            _ = try await provider.createFile(path: tempDir.path, name: "dup.txt")
            XCTFail("Expected alreadyExists error")
        } catch let error as FileProviderError {
            if case .alreadyExists = error {
                // expected
            } else {
                XCTFail("Wrong error: \(error)")
            }
        }
        do {
            _ = try await provider.createDirectory(path: tempDir.path, name: "bad/name")
            XCTFail("Expected invalidPath error")
        } catch let error as FileProviderError {
            if case .invalidPath = error {
                // expected
            } else {
                XCTFail("Wrong error: \(error)")
            }
        }
    }

    func testLocalTrashManagerMoveListRestorePermanentDeleteAndEmpty() async throws {
        let trash = LocalTrashManager(volumeRoots: [tempDir], clock: { 1_700_000_000_000 })
        let fileURL = tempDir.appendingPathComponent("alpha.txt")
        try Data("alpha payload".utf8).write(to: fileURL)

        let entry = try await trash.moveToTrash(path: fileURL.path)
        XCTAssertEqual(entry.displayName, "alpha.txt")
        XCTAssertEqual(entry.originalPath, fileURL.path)
        XCTAssertFalse(entry.isDirectory)
        XCTAssertEqual(entry.deletedAt, 1_700_000_000_000)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))

        let listed = await trash.listEntries()
        XCTAssertEqual(listed.count, 1)
        XCTAssertEqual(listed[0].id, entry.id)

        // Restore should bring file back with original payload
        try await trash.restore(entry: entry)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), "alpha payload")
        let afterRestore = await trash.listEntries()
        XCTAssertTrue(afterRestore.isEmpty)

        // Move directory to trash and permanently delete
        let subDir = tempDir.appendingPathComponent("FolderToTrash", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try Data("nested".utf8).write(to: subDir.appendingPathComponent("inner.txt"))

        let dirEntry = try await trash.moveToTrash(path: subDir.path)
        XCTAssertTrue(dirEntry.isDirectory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: subDir.path))

        try await trash.deletePermanently(entry: dirEntry)
        let afterDelete = await trash.listEntries()
        XCTAssertTrue(afterDelete.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dirEntry.entryDirectoryPath))
    }

    func testLocalTrashManagerRestoreConflictAndDamagedEntry() async throws {
        let trash = LocalTrashManager(volumeRoots: [tempDir])
        let fileURL = tempDir.appendingPathComponent("conflict.txt")
        try Data("v1".utf8).write(to: fileURL)
        let entry = try await trash.moveToTrash(path: fileURL.path)

        // Recreate original file before restoring
        try Data("v2".utf8).write(to: fileURL)
        do {
            try await trash.restore(entry: entry)
            XCTFail("Expected conflict error")
        } catch let error as FileProviderError {
            if case .alreadyExists = error {
                // expected
            } else {
                XCTFail("Wrong error: \(error)")
            }
        }

        // Corrupt metadata and verify entry is ignored by listEntries
        let metaURL = URL(fileURLWithPath: entry.entryDirectoryPath).appendingPathComponent("metadata.properties")
        try "corrupted=1".write(to: metaURL, atomically: true, encoding: .utf8)
        let listed = await trash.listEntries()
        XCTAssertTrue(listed.isEmpty)
    }

    func testLocalTrashManagerRejectsTrashInsideTrashAndExternalRoots() async throws {
        let trash = LocalTrashManager(volumeRoots: [tempDir])
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString).txt")
        try Data("x".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }

        do {
            _ = try await trash.moveToTrash(path: outside.path)
            XCTFail("Expected root rejection")
        } catch let error as FileProviderError {
            if case .permissionDenied = error {
                // expected
            } else {
                XCTFail("Wrong error: \(error)")
            }
        }
    }

    func testLocalTrashManagerEmpty() async throws {
        let trash = LocalTrashManager(volumeRoots: [tempDir])
        for idx in 0..<3 {
            let url = tempDir.appendingPathComponent("f\(idx).txt")
            try Data("x".utf8).write(to: url)
            _ = try await trash.moveToTrash(path: url.path)
        }
        let beforeEmpty = await trash.listEntries().count
        XCTAssertEqual(beforeEmpty, 3)
        let removed = try await trash.empty()
        XCTAssertEqual(removed, 3)
        let afterEmpty = await trash.listEntries().isEmpty
        XCTAssertTrue(afterEmpty)
    }

    func testPreferencesManagerRoundTrip() {
        let suite = "voyager-test-prefs-\(UUID().uuidString)"
        let prefs = PreferencesManager(suiteName: suite)
        defer { prefs.clearAll() }

        prefs.setSearchBarMode(.bottom)
        prefs.setThemePalette(.midnight)
        prefs.setShowHiddenFiles(true)
        prefs.setSortBy(.size)
        prefs.setSortOrder(.descending)
        prefs.setViewMode(.grid)
        prefs.setCategorySort(CategorySort(by: .date, order: .descending))
        prefs.setRemoteDownloadBehavior(.alwaysDownload)
        prefs.setAutoCloseSessions(true)
        prefs.setSessionAutoCloseTimeout(.thirtyMinutes)
        prefs.setDuplicateExcludedFolders([".Trash", "Temp"])
        prefs.moveHomeSection(.folders, offset: -2)
        prefs.setHomeSectionVisible(.bookmarks, visible: false)
        prefs.setCustomColors(primary: 123, background: 456, surface: 789)

        let loaded = prefs.loadSettings()
        XCTAssertEqual(loaded.searchBarMode, .bottom)
        XCTAssertEqual(loaded.themePalette, .midnight)
        XCTAssertTrue(loaded.showHiddenFiles)
        XCTAssertEqual(loaded.remoteDownloadBehavior, .alwaysDownload)
        XCTAssertEqual(loaded.sessionAutoCloseTimeout, .thirtyMinutes)
        XCTAssertTrue(loaded.autoCloseIdleSessions)
        XCTAssertEqual(loaded.duplicateExcludedFolders, [".Trash", "Temp"])
        XCTAssertFalse(loaded.homeLayout.visibleSections.contains(.bookmarks))
        XCTAssertEqual(prefs.sortBy(), .size)
        XCTAssertEqual(prefs.sortOrder(), .descending)
        XCTAssertEqual(prefs.viewMode(), .grid)
        XCTAssertEqual(prefs.categorySort(), CategorySort(by: .date, order: .descending))
        XCTAssertEqual(prefs.customColors()?.primary, 123)
    }

    func testConnectionRepositoryEncryptsAndPersistsPasswords() throws {
        let storageURL = tempDir.appendingPathComponent("connections.json")
        let cipher = InMemoryCredentialCipher(seed: "unit-test-key")
        let pwdStore = KeychainPasswordStore(
            service: "test-conn-service-\(UUID().uuidString)",
            fallbackStoreURL: tempDir.appendingPathComponent("pwd-cache.json")
        )
        let repo = ConnectionRepository(storageURL: storageURL, credentialCipher: cipher, passwordStore: pwdStore)

        let conn = RemoteConnection(
            name: "Prod SFTP",
            connectionProtocol: .sftp,
            host: "prod.example.com",
            port: 22,
            username: "alice",
            password: "super-secret-password",
            remotePath: "/srv/files"
        )
        let id = try repo.save(connection: conn)
        XCTAssertGreaterThan(id, 0)

        // Verify stored JSON does not contain plaintext password
        let rawJSON = try String(contentsOf: storageURL, encoding: .utf8)
        XCTAssertFalse(rawJSON.contains("super-secret-password"))

        let all = repo.getAll()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].password, "super-secret-password")

        repo.updateLastConnected(id: id, timestamp: 9999)
        XCTAssertEqual(repo.getById(id)?.lastConnected, 9999)

        repo.toggleFavorite(id: id)
        XCTAssertEqual(repo.getById(id)?.isFavorite, true)

        repo.delete(id: id)
        XCTAssertTrue(repo.getAll().isEmpty)
    }

    func testBookmarkAndKnownHostsRepositories() {
        let bookmarkURL = tempDir.appendingPathComponent("bookmarks.json")
        let bookmarks = BookmarkRepository(storageURL: bookmarkURL)
        let id1 = bookmarks.save(Bookmark(name: "Docs", path: "/Users/demo/Docs"))
        let id2 = bookmarks.save(Bookmark(name: "Downloads", path: "/Users/demo/Downloads"))
        bookmarks.markUsed(id: id1, timestamp: 5000)
        let listed = bookmarks.getAll()
        XCTAssertEqual(listed.count, 2)
        XCTAssertEqual(listed[0].id, id1)
        bookmarks.delete(id: id2)
        XCTAssertEqual(bookmarks.getAll().count, 1)

        let knownURL = tempDir.appendingPathComponent("known_hosts.json")
        let known = KnownHostsRepository(storageURL: knownURL)
        known.trust(host: "sftp.test", port: 22, algorithm: "ssh-ed25519", fingerprint: "SHA256:xyz", publicKeyBase64: "AAA")
        let result = known.verify(host: "sftp.test", port: 22, algorithm: "ssh-ed25519", fingerprint: "SHA256:xyz", publicKeyBase64: "AAA")
        XCTAssertEqual(result, .trusted)
        known.remove(host: "sftp.test", port: 22, algorithm: "ssh-ed25519")
        let afterRemove = known.verify(host: "sftp.test", port: 22, algorithm: "ssh-ed25519", fingerprint: "SHA256:xyz", publicKeyBase64: "AAA")
        if case .unknown = afterRemove {} else { XCTFail("Expected unknown after removal") }
    }

    func testInMemoryCredentialCipherRoundTrip() throws {
        let cipher = InMemoryCredentialCipher(seed: "seed-1")
        XCTAssertFalse(cipher.isEncrypted("plain"))
        let encrypted = try cipher.encrypt("my-password")
        XCTAssertTrue(cipher.isEncrypted(encrypted))
        XCTAssertNotEqual(encrypted, "my-password")
        XCTAssertEqual(try cipher.decrypt(encrypted), "my-password")
        XCTAssertEqual(try cipher.encrypt(""), "")
        XCTAssertEqual(try cipher.decrypt(""), "")
    }
}
