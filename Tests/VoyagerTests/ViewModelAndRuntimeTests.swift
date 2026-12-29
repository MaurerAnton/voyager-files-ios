// SPDX-License-Identifier: GPL-3.0-only

import XCTest
@testable import VoyagerCore

final class ViewModelAndRuntimeTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("VoyagerVMTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testBrowserNavigationBoundsAndScrollMemory() {
        XCTAssertEqual(BrowserNavigationBounds.normalizePath("foo//bar/"), "/foo/bar")
        XCTAssertEqual(BrowserNavigationBounds.normalizePath("https://example.com/a/"), "https://example.com/a")
        XCTAssertTrue(BrowserNavigationBounds.canNavigateToParent(currentPath: "/a/b/c", parentPath: "/a/b", sessionRootPath: "/a"))
        XCTAssertFalse(BrowserNavigationBounds.canNavigateToParent(currentPath: "/a", parentPath: "/", sessionRootPath: "/a"))
        XCTAssertFalse(BrowserNavigationBounds.isAtSessionRoot(currentPath: "/a/b", sessionRootPath: "/a"))
        XCTAssertTrue(BrowserNavigationBounds.isSameOrAncestor(candidate: "/a/b", path: "/a/b/c") { PathUtilities.parent(of: $0) == "/" ? nil : PathUtilities.parent(of: $0) })

        let memory = DirectoryScrollMemory()
        memory.update(ScrollPosition(index: 5, offset: 80))
        memory.leave(sessionId: "s1", path: "/a")
        let returning = memory.enter(sessionId: "s1", path: "/a", returning: true)
        XCTAssertEqual(returning, ScrollPosition(index: 5, offset: 80))
        let fresh = memory.enter(sessionId: "s1", path: "/a", returning: false)
        XCTAssertEqual(fresh, .top)
    }

    func testSessionAutoCloseTracker() {
        let tracker = SessionAutoCloseTracker()
        tracker.onBackgrounded(nowMillis: 1_000)
        XCTAssertEqual(tracker.onForegrounded(nowMillis: 2_000, enabled: true, timeoutMillis: 5_000, operationRunning: false), .keepOpen)
        tracker.onBackgrounded(nowMillis: 1_000)
        XCTAssertEqual(tracker.onForegrounded(nowMillis: 10_000, enabled: true, timeoutMillis: 5_000, operationRunning: false), .closeExpiredSessions)
        tracker.onBackgrounded(nowMillis: 1_000)
        XCTAssertEqual(tracker.onForegrounded(nowMillis: 10_000, enabled: true, timeoutMillis: 5_000, operationRunning: true), .keepOpen)
        tracker.onBackgrounded(nowMillis: 1_000)
        XCTAssertEqual(tracker.onForegrounded(nowMillis: 10_000, enabled: false, timeoutMillis: 5_000, operationRunning: false), .keepOpen)
    }

    func testTransferOperationControllerLaunchCancelAndCommit() async {
        let controller = TransferOperationController()
        var finished = false
        let started = controller.launch(label: .dynamic("Copying")) { cancellation in
            controller.update(progress: TransferProgress(label: .dynamic("Copying"), currentItemName: "a.txt", completedItems: 1, totalItems: 2))
            try await Task.sleep(nanoseconds: 120_000_000)
            try cancellation.throwIfCancelled()
        } onFinished: {
            finished = true
        }
        XCTAssertTrue(started)
        let second = controller.launch(label: .dynamic("Again")) { _ in }
        XCTAssertFalse(second)

        await controller.awaitCompletion()
        XCTAssertTrue(finished)
        XCTAssertEqual(controller.lastResult?.outcome, .completed)
        XCTAssertEqual(controller.state, .idle)

        controller.dismissResult()
        XCTAssertNil(controller.lastResult)

        let cancelStarted = controller.launch(label: .dynamic("Cancelling")) { cancellation in
            try await Task.sleep(nanoseconds: 2_000_000_000)
            try cancellation.throwIfCancelled()
        }
        XCTAssertTrue(cancelStarted)
        controller.cancel()
        await controller.awaitCompletion()
        XCTAssertEqual(controller.lastResult?.outcome, .cancelled)
    }

    @MainActor
    func testFileBrowserViewModelLifecycleAndOperations() async throws {
        let suite = "voyager-browser-vm-\(UUID().uuidString)"
        let prefs = PreferencesManager(suiteName: suite)
        defer { prefs.clearAll() }
        prefs.setDefaultPath(tempDir.path)

        let trash = LocalTrashManager(volumeRoots: [tempDir])
        let vm = FileBrowserViewModel(preferences: prefs, trashManager: trash, initialPath: tempDir.path)
        await vm.loadDirectory(path: tempDir.path)
        XCTAssertTrue(vm.browseState.files.isEmpty)

        await vm.createFolder(name: "Alpha")
        XCTAssertEqual(vm.browseState.files.map(\.name), ["Alpha"])

        await vm.navigateTo(path: PathUtilities.join(tempDir.path, "Alpha"))
        XCTAssertEqual(vm.browseState.currentPath, PathUtilities.join(tempDir.path, "Alpha"))
        await vm.createFile(name: "hello.txt")
        XCTAssertEqual(vm.browseState.files.map(\.name), ["hello.txt"])

        let target = try XCTUnwrap(vm.browseState.files.first)
        await vm.renameItem(target, to: "world.txt")
        XCTAssertEqual(vm.browseState.files.map(\.name), ["world.txt"])

        // Selection and filter
        let renamed = try XCTUnwrap(vm.browseState.files.first)
        vm.toggleSelection(path: renamed.path)
        XCTAssertEqual(vm.selectedItems().count, 1)
        vm.setFileTypeFilter(.images)
        XCTAssertTrue(vm.browseState.visibleFiles.isEmpty)
        vm.setFileTypeFilter(.all)
        XCTAssertEqual(vm.browseState.visibleFiles.count, 1)
        vm.clearSelection()

        // Go back to parent
        await vm.goBack()
        XCTAssertEqual(vm.browseState.currentPath, tempDir.path)
        XCTAssertTrue(vm.canGoForward)
        await vm.goForward()
        XCTAssertEqual(vm.browseState.currentPath, PathUtilities.join(tempDir.path, "Alpha"))

        // Toggle sort and view mode
        vm.setSort(by: .name, order: .descending)
        vm.setViewMode(.grid)
        XCTAssertEqual(prefs.viewMode(), .grid)

        // Delete to trash
        await vm.deleteItems([renamed], useTrash: true)
        XCTAssertTrue(vm.browseState.files.isEmpty)
        let trashList = await trash.listEntries()
        XCTAssertEqual(trashList.count, 1)
        XCTAssertEqual(trashList[0].displayName, "world.txt")

        // Archive round trip via VM
        let archFile = try await vm.currentProvider.createFile(path: vm.browseState.currentPath, name: "doc.txt")
        try await vm.currentProvider.writeData(path: archFile.path, data: Data("archive me".utf8), progress: nil)
        await vm.loadDirectory(path: vm.browseState.currentPath)
        let itemsToArchive = vm.browseState.files
        await vm.createArchive(items: itemsToArchive, name: "pack", format: .zip)
        await vm.operationController.awaitCompletion()
        await vm.loadDirectory(path: vm.browseState.currentPath)
        XCTAssertTrue(vm.browseState.files.contains { $0.name == "pack.zip" })

        // Copy to subdirectory
        let destSub = try await vm.currentProvider.createDirectory(path: vm.browseState.currentPath, name: "Dest")
        await vm.copyItems([archFile], toDestinationDirectory: destSub.path)
        await vm.operationController.awaitCompletion()
        let destFiles = try await vm.currentProvider.listFiles(path: destSub.path)
        XCTAssertEqual(destFiles.map(\.name), ["doc.txt"])
    }

    func testPlaybackTokenAndLifetimeStores() {
        let tokens = PlaybackTokenStore(maxTokens: 2)
        let id1 = PlaybackResourceIdentity(connectionId: 1, url: "https://dav/a.mp4", username: "u")
        let id2 = PlaybackResourceIdentity(connectionId: 1, url: "https://dav/b.mp4", username: "u")
        let id3 = PlaybackResourceIdentity(connectionId: 1, url: "https://dav/c.mp4", username: "u")
        let t1 = tokens.issueToken(for: id1)
        XCTAssertEqual(tokens.issueToken(for: id1), t1)
        _ = tokens.issueToken(for: id2)
        _ = tokens.issueToken(for: id3)
        XCTAssertEqual(tokens.activeCount, 2)
        XCTAssertNotNil(tokens.lookup(t1))
        tokens.revoke(t1)
        XCTAssertNil(tokens.lookup(t1))

        let lifetime = PlaybackLifetimeStore()
        lifetime.retain("p1")
        XCTAssertTrue(lifetime.hasActivePlayers)
        lifetime.release("p1")
        XCTAssertFalse(lifetime.hasActivePlayers)
    }

    func testQuickConnectParserAndBanners() {
        let parsed = ConnectionQuickConnectParser.parse("sftp://alice:secret@files.example.com:2222/home/alice")
        XCTAssertEqual(parsed?.connectionProtocol, .sftp)
        XCTAssertEqual(parsed?.host, "files.example.com")
        XCTAssertEqual(parsed?.port, 2222)
        XCTAssertEqual(parsed?.username, "alice")
        XCTAssertEqual(parsed?.password, "secret")
        XCTAssertEqual(parsed?.remotePath, "/home/alice")

        let https = ConnectionQuickConnectParser.parse("https://dav.example.com/root")
        XCTAssertEqual(https?.connectionProtocol, .webdav)
        XCTAssertEqual(https?.useTls, true)
        XCTAssertNil(ConnectionQuickConnectParser.parse("invalid://host"))
    }

    func testBatchRenameAndBookmarkBundleRoundTrip() throws {
        let files = [
            FileItem(name: "IMG_001.jpg", path: "/a/IMG_001.jpg", isDirectory: false),
            FileItem(name: "IMG_002.jpg", path: "/a/IMG_002.jpg", isDirectory: false),
        ]
        let rule = BatchRenameEngine.Rule(findText: "IMG_", replaceText: "Photo_", addPrefix: "2026_", addSuffix: "_final")
        let previews = BatchRenameEngine.preview(files: files, rule: rule)
        XCTAssertEqual(previews.map(\.proposedName), ["2026_Photo_001_final.jpg", "2026_Photo_002_final.jpg"])

        let exported = try BookmarkImportExporter.exportJSON(bookmarks: [
            Bookmark(name: "Work", path: "/Users/demo/Work", source: .local)
        ])
        let imported = try BookmarkImportExporter.importJSON(exported)
        XCTAssertEqual(imported.count, 1)
        XCTAssertEqual(imported[0].name, "Work")
        let merged = BookmarkImportExporter.mergeImported(imported, into: imported)
        XCTAssertEqual(merged.addedCount, 0)
    }

    func testNavigationHistoryStoreAndDateGrouping() {
        let historyURL = tempDir.appendingPathComponent("history.json")
        let store = NavigationHistoryStore(storageURL: historyURL, maxEntries: 5)
        store.recordVisit(path: "/a", source: .local, connectionId: nil, at: 100)
        store.recordVisit(path: "/b", source: .local, connectionId: nil, at: 200)
        store.recordVisit(path: "/a", source: .local, connectionId: nil, at: 300)
        XCTAssertEqual(store.recentEntries(limit: 5).first?.path, "/a")
        XCTAssertEqual(store.frequentEntries(limit: 5).first?.visitCount, 2)
        XCTAssertEqual(store.suggestions(for: "/b").count, 1)

        let calendar = Calendar(identifier: .gregorian)
        let today = calendar.date(from: DateComponents(year: 2026, month: 3, day: 18, hour: 12))!
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let twoDaysAgo = calendar.date(byAdding: .day, value: -2, to: today)!
        let lastMonth = calendar.date(byAdding: .day, value: -40, to: today)!

        XCTAssertEqual(RecentFileDateGrouping.period(for: today, today: today, calendar: calendar), .today)
        XCTAssertEqual(RecentFileDateGrouping.period(for: yesterday, today: today, calendar: calendar), .yesterday)
        XCTAssertEqual(RecentFileDateGrouping.period(for: twoDaysAgo, today: today, calendar: calendar), .thisWeek)
        XCTAssertEqual(RecentFileDateGrouping.period(for: lastMonth, today: today, calendar: calendar), .older)
    }

    func testAudioToneWAVAndFolderShortcutTarget() {
        let wav = AudioToneSpec.synthesizePCM16WAV(frequencyHz: 880, durationSeconds: 0.05)
        XCTAssertGreaterThan(wav.count, 44)
        XCTAssertEqual(String(data: wav.prefix(4), encoding: .ascii), "RIFF")

        let target = FolderShortcutTarget(path: "/Users/demo/Photos", source: .local, connectionId: nil)
        let url = target.toURL()
        XCTAssertNotNil(url)
        let parsed = FolderShortcutTarget.parse(url: url!)
        XCTAssertEqual(parsed?.path, "/Users/demo/Photos")
        XCTAssertEqual(parsed?.source, .local)
    }

    func testDeleteAndRowHelpers() {
        let localFile = FileItem(name: "a.txt", path: "/tmp/a.txt", isDirectory: false, source: .local)
        let remoteFile = FileItem(name: "a.txt", path: "/a.txt", isDirectory: false, source: .sftp)
        XCTAssertTrue(DeleteChoiceDialogModel.canMoveToTrash(files: [localFile]))
        XCTAssertFalse(DeleteChoiceDialogModel.canMoveToTrash(files: [remoteFile]))
        XCTAssertEqual(DeleteDialogModel.title(fileNames: ["a.txt"]), "Delete a.txt?")
        XCTAssertEqual(DragSelectionRange.rangeBetween(startIndex: 2, endIndex: 5, itemCount: 4), 2...3)
        XCTAssertEqual(FileRowMetadataFormatter.summary(for: localFile), "TXT · 0 B")
    }
}
