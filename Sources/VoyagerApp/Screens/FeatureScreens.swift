// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI
import VoyagerCore

public struct CategoryScreen: View {
    @EnvironmentObject var appModel: VoyagerAppModel
    @StateObject private var vm: StorageCategoryViewModel

    public init(filter: FileTypeFilter) {
        _vm = StateObject(wrappedValue: StorageCategoryViewModel(filter: filter))
    }

    public var body: some View {
        Group {
            if vm.isLoading {
                ProgressView("Indexing category…")
            } else if vm.items.isEmpty {
                EmptyStateCard(
                    icon: "tray",
                    title: "No \(vm.filter.label.lowercased()) found",
                    message: "Files matching this category will appear here."
                )
            } else {
                List(vm.items) { file in
                    HStack(spacing: 12) {
                        FileIconView(file: file, size: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.name)
                                .font(.body)
                                .lineLimit(1)
                            Text("\(file.formattedSize) · \(DateDisplayFormatter.string(from: file.lastModified))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Open") {
                            appModel.selectedTab = .browser
                            Task { await appModel.browserVM.openLocalSession(path: PathUtilities.parent(of: file.path)) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle(vm.filter.label)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    ForEach(SortBy.allCases, id: \.self) { by in
                        Button(by.label) {
                            vm.setSort(CategorySort(by: by, order: vm.sort.order))
                            appModel.preferences.setCategorySort(vm.sort)
                        }
                    }
                    Button(vm.sort.order == .ascending ? "Descending" : "Ascending") {
                        let nextOrder: SortOrder = vm.sort.order == .ascending ? .descending : .ascending
                        vm.setSort(CategorySort(by: vm.sort.by, order: nextOrder))
                        appModel.preferences.setCategorySort(vm.sort)
                    }
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
            }
        }
        .task {
            vm.setSort(appModel.preferences.categorySort())
            await vm.load(rootURL: appModel.storageRootURL, showHidden: appModel.settings.showHiddenFiles)
        }
    }
}

public struct RecentFilesScreen: View {
    @EnvironmentObject var appModel: VoyagerAppModel
    @StateObject private var vm = RecentFilesViewModel()

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Filter recent files", text: $vm.query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("recents-search-field")
                if !vm.query.isEmpty {
                    Button {
                        vm.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(10)
            .background(Color(uiColor: .secondarySystemGroupedBackground))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button("All") { vm.selectedPeriod = nil }
                        .buttonStyle(.bordered)
                        .tint(vm.selectedPeriod == nil ? Color.accentColor : .secondary)
                    ForEach(RecentPeriod.allCases) { period in
                        Button(period.label) { vm.selectedPeriod = period }
                            .buttonStyle(.bordered)
                            .tint(vm.selectedPeriod == period ? Color.accentColor : .secondary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }

            if vm.isLoading {
                ProgressView("Loading recent files…")
                Spacer()
            } else if vm.groupedFiles.isEmpty {
                EmptyStateCard(
                    icon: "clock",
                    title: "No recent files",
                    message: "Modified files from your accessible storage will be grouped here by date."
                )
                Spacer()
            } else {
                List {
                    ForEach(vm.groupedFiles, id: \.period) { group in
                        Section(group.period.label) {
                            ForEach(group.files) { file in
                                HStack(spacing: 12) {
                                    FileIconView(file: file, size: 28)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(file.name)
                                            .font(.body)
                                            .lineLimit(1)
                                        Text("\(file.formattedSize) · \(DateDisplayFormatter.string(from: file.lastModified))")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button("Open") {
                                        appModel.selectedTab = .browser
                                        Task { await appModel.browserVM.openLocalSession(path: PathUtilities.parent(of: file.path)) }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle("Recent files")
        .task {
            await vm.load(roots: [appModel.storageRootURL], showHidden: appModel.settings.showHiddenFiles)
        }
    }
}

public struct TrashScreen: View {
    @EnvironmentObject var appModel: VoyagerAppModel
    @State private var statusMessage: String?

    public init() {}

    public var body: some View {
        Group {
            if appModel.trashEntries.isEmpty {
                EmptyStateCard(
                    icon: "trash",
                    title: "Trash is empty",
                    message: "Deleted local files are stored in .VoyagerTrash and can be restored here."
                )
            } else {
                List {
                    if let statusMessage {
                        Section {
                            Text(statusMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    ForEach(appModel.trashEntries) { entry in
                        HStack(spacing: 12) {
                            FileIconView(file: entry.previewFile(), size: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.displayName)
                                    .font(.body.weight(.medium))
                                    .lineLimit(1)
                                Text(entry.originalPath)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Text("Deleted \(DateDisplayFormatter.string(fromMillis: entry.deletedAt))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Restore") {
                                Task {
                                    do {
                                        try await appModel.trashManager.restore(entry: entry)
                                        statusMessage = "Restored \(entry.displayName)"
                                        appModel.refreshTrash()
                                    } catch {
                                        browserVMError(error)
                                    }
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .accessibilityIdentifier("trash-restore-\(entry.displayName)")
                            Button(role: .destructive) {
                                Task {
                                    do {
                                        try await appModel.trashManager.deletePermanently(entry: entry)
                                        statusMessage = "Permanently deleted \(entry.displayName)"
                                        appModel.refreshTrash()
                                    } catch {
                                        browserVMError(error)
                                    }
                                }
                            } label: {
                                Image(systemName: "trash.slash")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityIdentifier("trash-delete-\(entry.displayName)")
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Trash")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Empty Trash", role: .destructive) {
                    Task {
                        let count = (try? await appModel.trashManager.empty()) ?? 0
                        statusMessage = "Removed \(count) items from Trash"
                        appModel.refreshTrash()
                    }
                }
                .disabled(appModel.trashEntries.isEmpty)
                .accessibilityIdentifier("trash-empty-button")
            }
        }
        .onAppear { appModel.refreshTrash() }
    }

    private func browserVMError(_ error: Error) {
        appModel.browserVM.toast = ToastMessage(text: error.localizedDescription, isError: true)
    }
}

public struct StorageAnalysisScreen: View {
    @EnvironmentObject var appModel: VoyagerAppModel
    @StateObject private var vm = StorageAnalysisViewModel()

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if vm.isScanning {
                    ProgressView("Analyzing storage…")
                        .frame(maxWidth: .infinity)
                        .padding(24)
                } else {
                    VoyagerCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Space overview")
                                .font(.headline)
                            if appModel.storageInfo.totalBytes > 0 {
                                ProgressView(value: appModel.storageInfo.usageFraction)
                                    .tint(Color.accentColor)
                                Text("\(FileSizeFormatter.format(appModel.storageInfo.usedBytes)) used · \(FileSizeFormatter.format(appModel.storageInfo.availableBytes)) available")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Text("Scanned \(vm.analysis.files.count) files and \(vm.analysis.directories.count) folders (\(FileSizeFormatter.format(vm.analysis.totalFileBytes)))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    VoyagerCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Files to review")
                                .font(.headline)
                            ForEach(StorageReview.allCases) { review in
                                let items = vm.analysis.reviews[review] ?? []
                                Button {
                                    vm.selectReview(vm.selectedReview == review ? nil : review)
                                } label: {
                                    HStack {
                                        Image(systemName: vm.selectedReview == review ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(vm.selectedReview == review ? Color.accentColor : .secondary)
                                        Text(review.label)
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Text("\(items.count)")
                                            .font(.caption.bold())
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 2)
                                            .background(Color.secondary.opacity(0.15), in: Capsule())
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if vm.selectedReview != nil {
                        let reviewFiles = vm.filesForSelectedReview()
                        VoyagerCard {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(vm.selectedReview?.label ?? "Review")
                                    .font(.headline)
                                if reviewFiles.isEmpty {
                                    Text("No matching files")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                } else {
                                    ForEach(reviewFiles.prefix(25)) { file in
                                        HStack(spacing: 10) {
                                            FileIconView(file: file, size: 24)
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(file.name).font(.subheadline).lineLimit(1)
                                                Text(file.path).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                            }
                                            Spacer()
                                            Text(file.formattedSize).font(.caption2).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    VoyagerCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Largest folders")
                                .font(.headline)
                            if vm.largestDirectories.isEmpty {
                                Text("No subfolders detected")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(vm.largestDirectories.prefix(15)) { folder in
                                    HStack {
                                        Image(systemName: "folder.fill").foregroundStyle(Color.accentColor)
                                        Text(folder.name).font(.subheadline).lineLimit(1)
                                        Spacer()
                                        Text(FileSizeFormatter.format(folder.size))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }

                    VoyagerCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Large files (≥ 100 MB)")
                                .font(.headline)
                            if vm.analysis.largeFiles.isEmpty {
                                Text("No files over 100 MB")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(vm.analysis.largeFiles.prefix(15)) { file in
                                    HStack(spacing: 8) {
                                        FileIconView(file: file, size: 22)
                                        Text(file.name).font(.subheadline).lineLimit(1)
                                        Spacer()
                                        Text(file.formattedSize).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Manage storage")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await vm.scan(root: appModel.storageRootURL, showHidden: appModel.settings.showHiddenFiles) }
                } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                .accessibilityIdentifier("analysis-rescan-button")
            }
        }
        .task {
            await vm.scan(root: appModel.storageRootURL, showHidden: appModel.settings.showHiddenFiles)
        }
    }
}

public struct DuplicatesScreen: View {
    @EnvironmentObject var appModel: VoyagerAppModel
    @StateObject private var vm = DuplicateViewModel()

    public init() {}

    public var body: some View {
        Group {
            if vm.isScanning {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Scanning for duplicate files…")
                    if let p = vm.progress {
                        Text("Examined \(p.examined) files")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let scan = vm.scan, !scan.groups.isEmpty {
                List {
                    Section {
                        HStack {
                            Text("\(scan.groups.count) duplicate groups")
                                .font(.headline)
                            Spacer()
                            Text("Reclaimable: \(FileSizeFormatter.format(scan.totalReclaimableBytes))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let status = vm.statusMessage {
                            Text(status).font(.caption).foregroundStyle(.green)
                        }
                        Button(role: .destructive) {
                            Task { await vm.removeSelectedDuplicates() }
                        } label: {
                            Label("Remove selected (\(vm.selectedPaths.count))", systemImage: "trash")
                        }
                        .disabled(vm.selectedPaths.isEmpty)
                        .accessibilityIdentifier("duplicates-remove-button")
                    }
                    ForEach(scan.groups) { group in
                        Section("\(group.files.count) copies · \(FileSizeFormatter.format(group.files.first?.size ?? 0)) each") {
                            ForEach(group.files, id: \.path) { file in
                                let selected = vm.selectedPaths.contains(file.path)
                                Button {
                                    vm.toggleSelection(file.path)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(selected ? Color.red : .secondary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(URL(fileURLWithPath: file.path).lastPathComponent)
                                                .font(.subheadline)
                                                .foregroundStyle(.primary)
                                            Text(file.path)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            } else {
                EmptyStateCard(
                    icon: "doc.on.doc",
                    title: "No duplicate files found",
                    message: vm.scan == nil ? "Tap Scan to find duplicate files by size and SHA-256 hash." : "No duplicates matched in the selected folder."
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Duplicate files")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await vm.startScan(root: appModel.storageRootURL) }
                } label: {
                    Label("Scan", systemImage: "magnifyingglass")
                }
                .accessibilityIdentifier("duplicates-scan-button")
            }
        }
        .task {
            if vm.scan == nil && !vm.isScanning {
                await vm.startScan(root: appModel.storageRootURL)
            }
        }
    }
}

public struct SettingsScreen: View {
    @EnvironmentObject var appModel: VoyagerAppModel
    @StateObject private var homeLayoutState: HomeLayoutState

    public init() {
        _homeLayoutState = StateObject(wrappedValue: HomeLayoutState(preferences: PreferencesManager()))
    }

    public var body: some View {
        Form {
            Section("Appearance") {
                Picker("Search bar position", selection: $appModel.settings.searchBarMode) {
                    ForEach(SearchBarMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .accessibilityIdentifier("settings-search-bar-picker")

                Picker("Theme", selection: $appModel.settings.themePalette) {
                    ForEach(ThemePalette.allCases) { palette in
                        Text(palette.label).tag(palette)
                    }
                }
                .accessibilityIdentifier("settings-theme-picker")

                Toggle("Show hidden files by default", isOn: $appModel.settings.showHiddenFiles)
                    .accessibilityIdentifier("settings-show-hidden-toggle")
            }

            Section("Remote files") {
                Picker("Remote download behavior", selection: $appModel.settings.remoteDownloadBehavior) {
                    ForEach(RemoteDownloadBehavior.allCases) { behavior in
                        Text(behavior.label).tag(behavior)
                    }
                }
                .accessibilityIdentifier("settings-remote-download-picker")
            }

            Section("Home layout") {
                ForEach(appModel.settings.homeLayout.sectionOrder) { section in
                    HStack {
                        Toggle(section.label, isOn: Binding(
                            get: { !appModel.settings.homeLayout.hiddenSections.contains(section) },
                            set: { visible in
                                appModel.settings.homeLayout = appModel.settings.homeLayout.withVisibility(section: section, visible: visible)
                                appModel.persistSettings()
                            }
                        ))
                        .accessibilityIdentifier("settings-home-toggle-\(section.rawValue.lowercased())")
                        Spacer()
                        Button {
                            appModel.settings.homeLayout = appModel.settings.homeLayout.move(section: section, offset: -1)
                            appModel.persistSettings()
                        } label: {
                            Image(systemName: "arrow.up")
                        }
                        .buttonStyle(.borderless)
                        Button {
                            appModel.settings.homeLayout = appModel.settings.homeLayout.move(section: section, offset: 1)
                            appModel.persistSettings()
                        } label: {
                            Image(systemName: "arrow.down")
                        }
                        .buttonStyle(.borderless)
                    }
                }
                Button("Reset Home layout") {
                    appModel.settings.homeLayout = .defaultLayout
                    appModel.persistSettings()
                }
            }

            Section("Sessions") {
                Toggle("Auto-close idle sessions", isOn: $appModel.settings.autoCloseIdleSessions)
                    .accessibilityIdentifier("settings-auto-close-toggle")
                if appModel.settings.autoCloseIdleSessions {
                    Picker("Auto-close timeout", selection: $appModel.settings.sessionAutoCloseTimeout) {
                        ForEach(SessionAutoCloseTimeout.allCases) { timeout in
                            Text(timeout.label).tag(timeout)
                        }
                    }
                    .accessibilityIdentifier("settings-session-timeout-picker")
                }
            }

            Section("Home sections") {
                NavigationLink(value: AppRoute.connections) {
                    Label("Remote connections", systemImage: "server.rack")
                }
                .accessibilityIdentifier("settings-remote-connections-link")
                NavigationLink(value: AppRoute.bookmarks) {
                    Label("Bookmarks", systemImage: "bookmark.fill")
                }
                Button {
                    appModel.showHostKeysSheet = true
                } label: {
                    Label("Trusted SFTP host keys", systemImage: "checkmark.shield")
                }
            }

            Section("About") {
                LabeledContent("Application", value: "Voyager Files")
                LabeledContent("Version", value: "1.17.0 (iOS port)")
                LabeledContent("License", value: "GPL-3.0-only")
                Text("Native Swift and SwiftUI port of Voyager Files for Android by Alan Huang and contributors.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Settings")
        .onChange(of: appModel.settings) { _, newValue in
            appModel.persistSettings()
        }
    }
}
