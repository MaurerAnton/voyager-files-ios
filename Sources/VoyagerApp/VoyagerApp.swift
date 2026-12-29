// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI
import UniformTypeIdentifiers
import VoyagerCore

@MainActor
public final class VoyagerAppModel: ObservableObject {
    @Published public var navigationPath: [AppRoute] = []
    @Published public var selectedTab: AppTab = .home
    @Published public var settings: AppSettings
    @Published public var settingsRevision: Int = 0
    @Published public var browserVM: FileBrowserViewModel
    @Published public var connections: [RemoteConnection] = []
    @Published public var bookmarks: [Bookmark] = []
    @Published public var trashEntries: [TrashEntry] = []
    @Published public var volumes: [StorageVolumeInfo] = []
    @Published public var storageInfo: StorageInfo = StorageInfo(totalBytes: 0, usedBytes: 0, availableBytes: 0)
    @Published public var recentFiles: [FileItem] = []
    @Published public var scopedFolders: [SecurityScopedBookmarkRecord] = []
    @Published public var showSessionsSheet: Bool = false
    @Published public var showConnectionEditor: Bool = false
    @Published public var editingConnection: RemoteConnection?
    @Published public var showHostKeysSheet: Bool = false
    @Published public var showDocumentPicker: Bool = false
    @Published public var activeQuickLook: QuickLookItem?
    @Published public var activeShareSheet: ShareSheetItem?
    @Published public var showCreateFolderDialog: Bool = false
    @Published public var showCreateFileDialog: Bool = false
    @Published public var showRenameDialog: Bool = false
    @Published public var renameTarget: FileItem?
    @Published public var showArchiveNameDialog: Bool = false
    @Published public var archiveTargets: [FileItem] = []
    @Published public var showArchiveReport: Bool = false
    @Published public var showDeleteConfirmation: Bool = false
    @Published public var deleteTargets: [FileItem] = []
    @Published public var showDestinationPicker: Bool = false
    @Published public var destinationPickerMode: TransferMode = .copy
    @Published public var destinationPickerSources: [FileItem] = []
    @Published public var showFileDetails: FileItem?
    @Published public var pendingIncomingFiles: [UploadSource] = []
    @Published public var showIncomingShareBanner: Bool = false
    @Published public var incomingSaveMessage: String?
    @Published public var showQuickConnectSheet: Bool = false
    @Published public var showSmbSharePicker: Bool = false
    @Published public var showTransferHistory: Bool = false
    @Published public var archiveInspectorTarget: FileItem?
    @Published public var showDirectoryCompare: Bool = false

    public let preferences: PreferencesManager
    public let connectionRepository: ConnectionRepository
    public let bookmarkRepository: BookmarkRepository
    public let knownHostsRepository: KnownHostsRepository
    public let folderStore: SecurityScopedFolderStore
    public let trashManager: LocalTrashManager
    public let providerFactory: FileProviderFactory
    public let storageRootURL: URL

    public init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        let baseDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        let isUITest = arguments.contains("--uitest")
        let appDir: URL
        if isUITest {
            appDir = FileManager.default.temporaryDirectory.appendingPathComponent("VoyagerUITest-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        } else {
            appDir = baseDir.appendingPathComponent("VoyagerWorkspace", isDirectory: true)
            try? FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        }
        self.storageRootURL = appDir

        let prefs = PreferencesManager(suiteName: isUITest ? "voyager-uitest-\(UUID().uuidString)" : nil)
        if arguments.contains("--uitest-seed") {
            prefs.clearAll()
            prefs.setDefaultPath(appDir.path)
            let samplesDir = appDir.appendingPathComponent("Samples", isDirectory: true)
            let notesDir = appDir.appendingPathComponent("Notes", isDirectory: true)
            let downloadsDir = appDir.appendingPathComponent("Downloads", isDirectory: true)
            try? FileManager.default.createDirectory(at: samplesDir, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: notesDir, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
            try? Data("Hello Voyager".utf8).write(to: notesDir.appendingPathComponent("readme.txt"))
            try? Data("Sample document payload".utf8).write(to: samplesDir.appendingPathComponent("report.pdf"))
            try? Data(repeating: 0x2A, count: 2048).write(to: downloadsDir.appendingPathComponent("archive.zip"))
        } else if arguments.contains("--uitest-reset") {
            prefs.clearAll()
            prefs.setDefaultPath(appDir.path)
        }

        self.preferences = prefs
        let securityDir = appDir.appendingPathComponent("Data", isDirectory: true)
        try? FileManager.default.createDirectory(at: securityDir, withIntermediateDirectories: true)
        let connRepo = ConnectionRepository(
            storageURL: securityDir.appendingPathComponent("connections.json"),
            credentialCipher: InMemoryCredentialCipher(seed: "voyager-runtime-seed"),
            passwordStore: KeychainPasswordStore(
                service: "com.maureranton.voyagerfiles.conn",
                fallbackStoreURL: securityDir.appendingPathComponent("passwords.json")
            )
        )
        let bookRepo = BookmarkRepository(storageURL: securityDir.appendingPathComponent("bookmarks.json"))
        let knownRepo = KnownHostsRepository(storageURL: securityDir.appendingPathComponent("known_hosts.json"))
        let folderRepo = SecurityScopedFolderStore(storageURL: securityDir.appendingPathComponent("folders.json"))
        let trashMgr = LocalTrashManager(volumeRoots: [appDir, baseDir])
        let factory = FileProviderFactory(knownHosts: knownRepo)
        let browser = FileBrowserViewModel(
            preferences: prefs,
            trashManager: trashMgr,
            providerFactory: factory,
            initialPath: appDir.path
        )
        self.connectionRepository = connRepo
        self.bookmarkRepository = bookRepo
        self.knownHostsRepository = knownRepo
        self.folderStore = folderRepo
        self.trashManager = trashMgr
        self.providerFactory = factory
        self.browserVM = browser
        self.settings = prefs.loadSettings()
        self.volumes = StorageVolumeDiscovery.currentLocalVolumes()
        self.storageInfo = StorageVolumeDiscovery.storageInfo(forPath: appDir.path)
        self.connections = connRepo.getAll()
        self.bookmarks = bookRepo.getAll()
        self.scopedFolders = folderRepo.records
        refreshTrash()
        refreshRecents()
    }

    public func persistSettings() {
        preferences.saveSettings(settings)
        browserVM.browseState.showHidden = settings.showHiddenFiles
        preferences.setShowHiddenFiles(settings.showHiddenFiles)
        settingsRevision += 1
    }

    public func refreshConnections() {
        connections = connectionRepository.getAll()
    }

    public func refreshBookmarks() {
        bookmarks = bookmarkRepository.getAll()
    }

    public func refreshTrash() {
        Task {
            let entries = await trashManager.listEntries()
            await MainActor.run {
                self.trashEntries = entries
            }
        }
    }

    public func refreshRecents() {
        let root = storageRootURL
        Task.detached(priority: .utility) {
            let loader = RecentFilesLoader()
            let files = await loader.loadRecentFiles(roots: [root], showHidden: false)
            await MainActor.run {
                self.recentFiles = files
            }
        }
    }

    public func openLocalFolder(_ url: URL) {
        selectedTab = .browser
        Task {
            await browserVM.openLocalSession(path: url.path)
        }
    }

    public func openRemoteConnection(_ connection: RemoteConnection) {
        connectionRepository.updateLastConnected(id: connection.id, timestamp: Int64(Date().timeIntervalSince1970 * 1000))
        refreshConnections()
        selectedTab = .browser
        Task {
            await browserVM.startRemoteSession(for: connection)
        }
    }

    public func saveConnection(_ connection: RemoteConnection) {
        _ = try? connectionRepository.save(connection: connection)
        refreshConnections()
    }

    public func deleteConnection(_ connection: RemoteConnection) {
        connectionRepository.delete(connection: connection)
        refreshConnections()
    }

    public func addBookmark(name: String, path: String, source: FileSource, connectionId: Int64?) {
        let bookmark = Bookmark(
            name: name,
            path: path,
            source: source,
            connectionId: connectionId
        )
        bookmarkRepository.save(bookmark)
        refreshBookmarks()
    }

    public func addScopedFolder(url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            try folderStore.addFolder(url: url, name: url.lastPathComponent)
            scopedFolders = folderStore.records
            bookmarks.append(Bookmark(name: url.lastPathComponent, path: url.path, source: .local))
            bookmarkRepository.save(Bookmark(name: url.lastPathComponent, path: url.path, source: .local))
            refreshBookmarks()
        } catch {
            browserVM.toast = ToastMessage(text: "Could not add folder: \(error.localizedDescription)", isError: true)
        }
    }

    public func setIncomingFiles(_ sources: [UploadSource]) {
        pendingIncomingFiles = sources
        showIncomingShareBanner = !sources.isEmpty
    }

    public func saveIncomingFilesToCurrentDirectory() async {
        guard !pendingIncomingFiles.isEmpty else { return }
        let provider = browserVM.currentProvider
        let dest = browserVM.browseState.currentPath
        var saved = 0
        for source in pendingIncomingFiles {
            do {
                let data = try source.readData()
                let targetPath = PathUtilities.join(dest, source.name)
                try await provider.writeData(path: targetPath, data: data, progress: nil)
                saved += 1
            } catch {
                browserVM.toast = ToastMessage(text: error.localizedDescription, isError: true)
            }
        }
        if saved > 0 {
            incomingSaveMessage = "Saved \(saved) shared file(s)"
            pendingIncomingFiles = []
            showIncomingShareBanner = false
            await browserVM.loadDirectory(path: dest)
        }
    }
}

public enum AppTab: String, Hashable, Sendable {
    case home
    case browser
    case recents
    case analysis
    case trash
    case settings
}

public enum AppRoute: Hashable, Sendable {
    case category(FileTypeFilter)
    case sharedSearch(String)
    case duplicates
    case connections
    case bookmarks
}

public enum TransferMode: String, Equatable, Sendable {
    case copy = "Copy"
    case move = "Move"
}

struct VoyagerAppEntry: View {
    @StateObject private var appModel: VoyagerAppModel

    init() {
        _appModel = StateObject(wrappedValue: VoyagerAppModel())
    }

    var body: some View {
        AppShellView()
            .environmentObject(appModel)
    }
}

@main
struct VoyagerApp: App {
    var body: some Scene {
        WindowGroup {
            VoyagerAppEntry()
        }
    }
}

struct AppShellView: View {
    @EnvironmentObject var appModel: VoyagerAppModel

    var body: some View {
        TabView(selection: $appModel.selectedTab) {
            NavigationStack(path: $appModel.navigationPath) {
                HomeScreen()
                    .navigationDestination(for: AppRoute.self) { route in
                        routeDestination(route)
                    }
            }
            .tabItem {
                Label("Home", systemImage: "house.fill")
            }
            .tag(AppTab.home)

            NavigationStack {
                BrowserScreen(isSplitDetail: true)
                    .navigationDestination(for: AppRoute.self) { route in
                        routeDestination(route)
                    }
            }
            .tabItem {
                Label("Browse", systemImage: "folder.fill")
            }
            .tag(AppTab.browser)

            NavigationStack {
                RecentFilesScreen()
            }
            .tabItem {
                Label("Recents", systemImage: "clock.fill")
            }
            .tag(AppTab.recents)

            NavigationStack {
                StorageAnalysisScreen()
                    .navigationDestination(for: AppRoute.self) { route in
                        routeDestination(route)
                    }
            }
            .tabItem {
                Label("Storage", systemImage: "chart.pie.fill")
            }
            .tag(AppTab.analysis)

            NavigationStack {
                TrashScreen()
            }
            .tabItem {
                Label("Trash", systemImage: "trash.fill")
            }
            .tag(AppTab.trash)

            NavigationStack {
                SettingsScreen()
                    .navigationDestination(for: AppRoute.self) { route in
                        routeDestination(route)
                    }
            }
            .tabItem {
                Label("Settings", systemImage: "gearshape.fill")
            }
            .tag(AppTab.settings)
        }
        .tint(AppThemeColors.primary(for: appModel.settings.themePalette))
        .preferredColorScheme(preferredScheme)
        .sheet(isPresented: $appModel.showSessionsSheet) {
            SessionsSheet()
                .environmentObject(appModel)
        }
        .sheet(isPresented: $appModel.showConnectionEditor) {
            ConnectionEditorSheet(connection: appModel.editingConnection)
                .environmentObject(appModel)
        }
        .sheet(isPresented: $appModel.showHostKeysSheet) {
            SftpHostKeysSheet()
                .environmentObject(appModel)
        }
        .sheet(isPresented: $appModel.showDocumentPicker) {
            DocumentPickerView { url in
                appModel.addScopedFolder(url: url)
            }
        }
        .sheet(isPresented: $appModel.showFileDetails) {
            if let file = appModel.showFileDetails {
                FileDetailsSheet(file: file)
                    .environmentObject(appModel)
            }
        }
        .sheet(isPresented: $appModel.showDestinationPicker) {
            DestinationPickerSheet(
                mode: appModel.destinationPickerMode,
                sources: appModel.destinationPickerSources
            )
            .environmentObject(appModel)
        }
        .sheet(isPresented: $appModel.showArchiveNameDialog) {
            ArchiveNameDialog(targets: appModel.archiveTargets)
                .environmentObject(appModel)
        }
        .sheet(isPresented: $appModel.showArchiveReport) {
            if let report = appModel.browserVM.lastArchiveReport {
                ArchiveReportDialog(report: report)
                    .environmentObject(appModel)
            }
        }
        .sheet(isPresented: $appModel.showQuickConnectSheet) {
            QuickConnectSheet()
                .environmentObject(appModel)
        }
        .sheet(isPresented: $appModel.showSmbSharePicker) {
            SmbSharePickerSheet()
                .environmentObject(appModel)
        }
        .sheet(isPresented: $appModel.showTransferHistory) {
            TransferHistorySheet()
                .environmentObject(appModel)
        }
        .sheet(item: $appModel.archiveInspectorTarget) { file in
            ArchiveInspectorSheet(archiveFile: file)
                .environmentObject(appModel)
        }
        .sheet(isPresented: $appModel.showDirectoryCompare) {
            NavigationStack {
                DirectoryCompareScreen()
                    .environmentObject(appModel)
            }
        }
        .sheet(item: $appModel.activeQuickLook) { item in
            QuickLookContainerView(url: item.url)
        }
        .sheet(item: $appModel.activeShareSheet) { item in
            ShareSheetActivityView(items: item.items)
        }
        .alert("New folder", isPresented: $appModel.showCreateFolderDialog) {
            TextField("Folder name", text: $newFolderName)
                .accessibilityIdentifier("new-folder-name-field")
            Button("Create") {
                let name = newFolderName
                newFolderName = ""
                Task { await appModel.browserVM.createFolder(name: name) }
            }
            .accessibilityIdentifier("new-folder-confirm-button")
            Button("Cancel", role: .cancel) {
                newFolderName = ""
            }
        }
        .alert("New file", isPresented: $appModel.showCreateFileDialog) {
            TextField("File name", text: $newFileName)
                .accessibilityIdentifier("new-file-name-field")
            Button("Create") {
                let name = newFileName
                newFileName = ""
                Task { await appModel.browserVM.createFile(name: name) }
            }
            .accessibilityIdentifier("new-file-confirm-button")
            Button("Cancel", role: .cancel) {
                newFileName = ""
            }
        }
        .alert("Rename", isPresented: $appModel.showRenameDialog) {
            TextField("New name", text: $renameText)
                .accessibilityIdentifier("rename-name-field")
            Button("Save") {
                let name = renameText
                let target = appModel.renameTarget
                renameText = ""
                if let target {
                    Task { await appModel.browserVM.renameItem(target, to: name) }
                }
            }
            .accessibilityIdentifier("rename-confirm-button")
            Button("Cancel", role: .cancel) {
                renameText = ""
            }
        }
        .confirmationDialog(
            "Delete items",
            isPresented: $appModel.showDeleteConfirmation,
            titleVisibility: .visible
        ) {
            let canTrash = DeleteChoiceDialogModel.canMoveToTrash(files: appModel.deleteTargets)
            if canTrash {
                Button("Move to Trash", role: .destructive) {
                    let targets = appModel.deleteTargets
                    Task { await appModel.browserVM.deleteItems(targets, useTrash: true) }
                }
                .accessibilityIdentifier("confirm-move-to-trash-button")
            }
            Button("Delete Permanently", role: .destructive) {
                let targets = appModel.deleteTargets
                Task { await appModel.browserVM.deleteItems(targets, useTrash: false) }
            }
            .accessibilityIdentifier("confirm-permanent-delete-button")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(DeleteDialogModel.message(
                fileNames: appModel.deleteTargets.map(\.name),
                toTrash: DeleteChoiceDialogModel.canMoveToTrash(files: appModel.deleteTargets)
            ))
        }
        .alert("Transfer result", isPresented: $appModel.showArchiveReport) {
            Button("OK") {
                appModel.showArchiveReport = false
                appModel.browserVM.lastArchiveReport = nil
            }
        } message: {
            if let report = appModel.browserVM.lastArchiveReport {
                Text(OperationMessages.extractedReportSummary(report))
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = appModel.browserVM.toast {
                HStack(spacing: 8) {
                    Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(toast.isError ? .red : .green)
                    Text(toast.text)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                    Spacer()
                    Button {
                        appModel.browserVM.toast = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption)
                    }
                    .foregroundStyle(.secondary)
                }
                .padding(12)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 16)
                .padding(.bottom, 64)
                .accessibilityIdentifier("browser-toast-banner")
                .onTapGesture {
                    appModel.browserVM.toast = nil
                }
            }
        }
    }

    @State private var newFolderName = ""
    @State private var newFileName = ""
    @State private var renameText = ""

    private var preferredScheme: ColorScheme? {
        switch appModel.settings.themePalette {
        case .system: return nil
        case .light: return .light
        default: return appModel.settings.themePalette.isDarkPreferred ? .dark : .light
        }
    }

    @ViewBuilder
    private func routeDestination(_ route: AppRoute) -> some View {
        switch route {
        case .category(let filter):
            CategoryScreen(filter: filter)
        case .sharedSearch(let query):
            SharedStorageSearchScreen(initialQuery: query)
        case .duplicates:
            DuplicatesScreen()
        case .connections:
            ConnectionsScreen()
        case .bookmarks:
            BookmarksScreen()
        }
    }
}
