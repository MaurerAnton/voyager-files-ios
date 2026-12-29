// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI
import VoyagerCore

public struct BrowserScreen: View {
    @EnvironmentObject var appModel: VoyagerAppModel
    @ObservedObject var vm: FileBrowserViewModel
    public let isSplitDetail: Bool
    @State private var showFilterPopover: Bool = false
    @State private var showSortPopover: Bool = false
    @State private var searchQuery: String = ""

    public init(isSplitDetail: Bool = true, viewModel: FileBrowserViewModel? = nil) {
        self.isSplitDetail = isSplitDetail
        if let viewModel {
            self.vm = viewModel
        } else {
            self.vm = FileBrowserViewModel()
        }
    }

    public var body: some View {
        let browserVM = isSplitDetail ? appModel.browserVM : vm
        VStack(spacing: 0) {
            if browserVM.browseState.isLoading {
                ProgressView()
                    .padding(.vertical, 4)
            }

            searchAndFilterBar(vm: browserVM)

            if let error = browserVM.browseState.error {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(error.resolved)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Spacer()
                    Button("Retry") {
                        Task { await browserVM.loadDirectory(path: browserVM.browseState.currentPath) }
                    }
                    .font(.caption.bold())
                }
                .padding(10)
                .background(Color.red.opacity(0.1))
            }

            if browserVM.browseState.selectedFiles.count > 0 && isSplitDetail {
                selectionToolbar(vm: browserVM)
            }

            if browserVM.operationController.state.isRunning {
                operationBanner(vm: browserVM)
            }

            if browserVM.browseState.visibleFiles.isEmpty && !browserVM.browseState.isLoading {
                ScrollView {
                    EmptyStateCard(
                        icon: "folder",
                        title: "Folder is empty",
                        message: browserVM.browseState.searchQuery.isEmpty
                            ? "Create a folder or copy items here."
                            : "No items match the current filter."
                    )
                }
                .background(Color(uiColor: .systemGroupedBackground))
            } else {
                contentList(vm: browserVM)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(BrowserToolbarModel.title(
            sessionTitle: browserVM.activeSession?.title ?? "Files",
            currentPath: browserVM.browseState.currentPath,
            fileName: PathUtilities.fileName(of: browserVM.browseState.currentPath)
        ))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isSplitDetail {
                ToolbarItemGroup(placement: .navigationBarLeading) {
                    Button {
                        Task { await browserVM.goBack() }
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(!browserVM.canGoBack)
                    .accessibilityIdentifier("browser-back-button")

                    Button {
                        Task { await browserVM.goToParent() }
                    } label: {
                        Image(systemName: "arrow.up")
                    }
                    .accessibilityIdentifier("browser-up-button")
                }

                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button {
                        browserVM.setViewMode(browserVM.browseState.viewMode == .grid ? .list : .grid)
                    } label: {
                        Image(systemName: browserVM.browseState.viewMode == .grid ? "list.bullet" : "square.grid.2x2")
                    }
                    .accessibilityIdentifier("browser-grid-toggle-button")

                    Button {
                        Task { await browserVM.setShowHidden(!browserVM.browseState.showHidden) }
                    } label: {
                        Image(systemName: browserVM.browseState.showHidden ? "eye.fill" : "eye.slash")
                    }
                    .accessibilityIdentifier("browser-show-hidden-button")

                    Menu {
                        Section("Create") {
                            Button {
                                appModel.showCreateFolderDialog = true
                            } label: {
                                Label("New folder", systemImage: "folder.badge.plus")
                            }
                            .accessibilityIdentifier("browser-menu-new-folder")
                            Button {
                                appModel.showCreateFileDialog = true
                            } label: {
                                Label("New file", systemImage: "doc.badge.plus")
                            }
                            .accessibilityIdentifier("browser-menu-new-file")
                        }
                        Section("View") {
                            ForEach(ViewMode.allCases, id: \.self) { mode in
                                Button {
                                    browserVM.setViewMode(mode)
                                } label: {
                                    Label(mode.label, systemImage: browserVM.browseState.viewMode == mode ? "checkmark" : iconForViewMode(mode))
                                }
                            }
                        }
                        Section("Tools") {
                            Button {
                                appModel.showQuickConnectSheet = true
                            } label: {
                                Label("Quick connect URI", systemImage: "link")
                            }
                            .accessibilityIdentifier("browser-menu-quick-connect")
                            Button {
                                appModel.showSmbSharePicker = true
                            } label: {
                                Label("Discover SMB shares", systemImage: "desktopcomputer")
                            }
                            .accessibilityIdentifier("browser-menu-discover-smb")
                            Button {
                                appModel.showTransferHistory = true
                            } label: {
                                Label("Transfer status", systemImage: "arrow.left.arrow.right.circle")
                            }
                            Button {
                                appModel.showDirectoryCompare = true
                            } label: {
                                Label("Compare folders", systemImage: "arrow.left.arrow.right.square")
                            }
                            .accessibilityIdentifier("browser-menu-compare-folders")
                        }
                        Section("Navigation") {
                            Button {
                                appModel.showSessionsSheet = true
                            } label: {
                                Label("Sessions", systemImage: "square.stack.3d.up.fill")
                            }
                            .accessibilityIdentifier("browser-menu-sessions")
                            if let conn = appModel.connections.first(where: { $0.id == browserVM.connectionId }) {
                                Button {
                                    appModel.editingConnection = conn
                                    appModel.showConnectionEditor = true
                                } label: {
                                    Label("Edit connection", systemImage: "server.rack")
                                }
                            }
                        }
                        Section("Bookmarks") {
                            Button {
                                let name = PathUtilities.fileName(of: browserVM.browseState.currentPath)
                                appModel.addBookmark(
                                    name: name == "/" ? "Root" : name,
                                    path: browserVM.browseState.currentPath,
                                    source: browserVM.browseState.source,
                                    connectionId: browserVM.connectionId
                                )
                                browserVM.toast = ToastMessage(text: "Bookmarked \(name == "/" ? "Root" : name)")
                            } label: {
                                Label("Bookmark this folder", systemImage: "bookmark.fill")
                            }
                            .accessibilityIdentifier("browser-menu-bookmark")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityIdentifier("browser-more-menu")
                }
            }
        }
        .task {
            if browserVM.browseState.files.isEmpty && !browserVM.browseState.isLoading {
                await browserVM.loadDirectory(path: browserVM.browseState.currentPath)
            }
        }
        .onChange(of: browserVM.pendingOpenFile?.id) { _, _ in
            if let pending = browserVM.pendingOpenFile {
                appModel.activeQuickLook = QuickLookItem(url: pending.url)
                browserVM.pendingOpenFile = nil
            }
        }
    }

    private func searchAndFilterBar(vm browserVM: FileBrowserViewModel) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Filter in folder", text: $searchQuery)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("browser-search-field")
                        .onChange(of: searchQuery) { _, newValue in
                            browserVM.setSearchQuery(newValue)
                        }
                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                            browserVM.setSearchQuery("")
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(uiColor: .secondarySystemGroupedBackground))
                )

                Menu {
                    ForEach(FileTypeFilter.allCases) { filter in
                        Button {
                            browserVM.setFileTypeFilter(filter)
                        } label: {
                            if browserVM.browseState.fileTypeFilter == filter {
                                Label(filter.label, systemImage: "checkmark")
                            } else {
                                Text(filter.label)
                            }
                        }
                    }
                } label: {
                    Image(systemName: browserVM.browseState.fileTypeFilter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                        .font(.title3)
                }
                .accessibilityIdentifier("browser-filter-menu")

                Menu {
                    ForEach(SortBy.allCases, id: \.self) { option in
                        Button {
                            browserVM.setSort(by: option)
                        } label: {
                            if browserVM.browseState.sortBy == option {
                                Label(option.label, systemImage: "checkmark")
                            } else {
                                Text(option.label)
                            }
                        }
                    }
                    Divider()
                    Button {
                        browserVM.toggleSortOrder()
                    } label: {
                        Label(browserVM.browseState.sortOrder == .ascending ? "Ascending" : "Descending",
                              systemImage: browserVM.browseState.sortOrder == .ascending ? "arrow.up" : "arrow.down")
                    }
                    Divider()
                    Button {
                        browserVM.setViewMode(browserVM.browseState.viewMode == .grid ? .list : .grid)
                    } label: {
                        Label(browserVM.browseState.viewMode == .grid ? "List view" : "Grid view",
                              systemImage: browserVM.browseState.viewMode == .grid ? "list.bullet" : "square.grid.2x2")
                    }
                    .accessibilityIdentifier("browser-toggle-grid-menu")
                } label: {
                    Image(systemName: "arrow.up.arrow.down.circle")
                        .font(.title3)
                }
                .accessibilityIdentifier("browser-sort-menu")
            }

            if !browserVM.browseState.searchQuery.isEmpty {
                HStack {
                    Text("In folder: \"\(browserVM.browseState.searchQuery)\"")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    NavigationLink(value: AppRoute.sharedSearch(browserVM.browseState.searchQuery)) {
                        Text("Search shared storage")
                            .font(.caption.bold())
                    }
                }
            }

            BreadcrumbBar(path: browserVM.browseState.currentPath) { target in
                Task { await browserVM.navigateTo(path: target) }
            }
            Divider()
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .background(Color(uiColor: .systemBackground))
    }

    private func selectionToolbar(vm browserVM: FileBrowserViewModel) -> some View {
        let selected = browserVM.selectedItems()
        let count = selected.count
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                Text("\(count) selected")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("browser-selection-count")
                Button {
                    appModel.destinationPickerMode = .copy
                    appModel.destinationPickerSources = selected
                    appModel.showDestinationPicker = true
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .accessibilityIdentifier("selection-copy-button")
                Button {
                    appModel.destinationPickerMode = .move
                    appModel.destinationPickerSources = selected
                    appModel.showDestinationPicker = true
                } label: {
                    Label("Move", systemImage: "folder")
                }
                .accessibilityIdentifier("selection-move-button")
                if let first = selected.first {
                    Button {
                        appModel.renameTarget = first
                        appModel.showRenameDialog = true
                    } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                    .accessibilityIdentifier("selection-rename-button")
                }
                if count == 1, selected[0].isArchive, selected[0].source != .local || selected[0].source == .local {
                    let target = selected[0]
                    Button {
                        Task { await browserVM.extractArchive(target) }
                    } label: {
                        Label("Extract", systemImage: "archivebox")
                    }
                    .accessibilityIdentifier("selection-extract-button")
                }
                Button {
                    appModel.archiveTargets = selected
                    appModel.showArchiveNameDialog = true
                } label: {
                    Label("Archive", systemImage: "archivebox.fill")
                }
                .accessibilityIdentifier("selection-archive-button")
                Button {
                    Task { await browserVM.copyItems(selected, toDestinationDirectory: browserVM.browseState.currentPath) }
                } label: {
                    Label("Duplicate", systemImage: "plus.square.on.square")
                }
                Button(role: .destructive) {
                    appModel.deleteTargets = selected
                    appModel.showDeleteConfirmation = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .accessibilityIdentifier("selection-delete-button")
                Button("Done") {
                    browserVM.clearSelection()
                }
                .accessibilityIdentifier("selection-clear-button")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(Color.accentColor.opacity(0.1))
    }

    private func operationBanner(vm browserVM: FileBrowserViewModel) -> some View {
        let state = browserVM.operationController.state
        let progress = state.progress ?? TransferProgress(label: .dynamic("Working"))
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(progress.label.resolved)
                    .font(.caption.bold())
                if let current = progress.currentItemName {
                    Text(current)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let fraction = progress.fractionCompleted {
                    ProgressView(value: fraction)
                } else {
                    ProgressView()
                }
            }
            Spacer()
            if state.canCancel {
                Button("Cancel") {
                    browserVM.operationController.cancel()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("operation-cancel-button")
            } else {
                Text("Finishing…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(Color(uiColor: .secondarySystemBackground))
    }

    private func contentList(vm browserVM: FileBrowserViewModel) -> some View {
        Group {
            if browserVM.browseState.viewMode == .grid {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 12) {
                        ForEach(browserVM.browseState.visibleFiles) { file in
                            gridCell(file: file, vm: browserVM)
                        }
                    }
                    .padding(12)
                }
            } else {
                List {
                    ForEach(browserVM.browseState.visibleFiles) { file in
                        rowCell(file: file, vm: browserVM)
                            .listRowInsets(EdgeInsets(top: browserVM.browseState.viewMode == .compact ? 4 : 8, leading: 12, bottom: browserVM.browseState.viewMode == .compact ? 4 : 8, trailing: 8))
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    appModel.deleteTargets = [file]
                                    appModel.showDeleteConfirmation = true
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                Button {
                                    appModel.renameTarget = file
                                    appModel.showRenameDialog = true
                                } label: {
                                    Label("Rename", systemImage: "pencil")
                                }
                                .tint(.orange)
                            }
                            .contextMenu {
                                itemContextMenu(file: file, vm: browserVM)
                            }
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    private func rowCell(file: FileItem, vm browserVM: FileBrowserViewModel) -> some View {
        let isSelected = browserVM.browseState.selectedFiles.contains(file.path)
        let isSelecting = !browserVM.browseState.selectedFiles.isEmpty
        return HStack(spacing: 12) {
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .font(.title3)
            }
            if file.source == .local && file.isImage {
                LocalImageThumbnailView(url: URL(fileURLWithPath: file.path), size: browserVM.browseState.viewMode == .compact ? 28 : 38)
            } else {
                FileIconView(file: file, size: browserVM.browseState.viewMode == .compact ? 26 : 34)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name)
                    .font(browserVM.browseState.viewMode == .compact ? .subheadline : .body)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if file.isDirectory {
                        Text("Folder")
                    } else {
                        Text(file.formattedSize)
                    }
                    if browserVM.browseState.viewMode != .compact {
                        Text("·")
                        Text(DateDisplayFormatter.string(from: file.lastModified))
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer()
            if file.isDirectory {
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            if browserVM.browseState.viewMode != .compact {
                Menu {
                    itemContextMenu(file: file, vm: browserVM)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(6)
                }
                .accessibilityIdentifier("file-menu-\(file.name)")
            }
        }
        .contentShape(Rectangle())
        .accessibilityIdentifier("file-row-\(file.name)")
        .onTapGesture {
            if isSelecting {
                browserVM.toggleSelection(path: file.path)
            } else {
                Task { await browserVM.openItem(file) }
            }
        }
        .onLongPressGesture {
            browserVM.toggleSelection(path: file.path)
        }
    }

    private func gridCell(file: FileItem, vm browserVM: FileBrowserViewModel) -> some View {
        let isSelected = browserVM.browseState.selectedFiles.contains(file.path)
        return VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                if file.source == .local && file.isImage {
                    LocalImageThumbnailView(url: URL(fileURLWithPath: file.path), size: 68)
                } else {
                    FileIconView(file: file, size: 58)
                        .padding(.top, 8)
                }
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                        .background(Circle().fill(Color.white))
                }
            }
            Text(file.name)
                .font(.caption)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .foregroundStyle(.primary)
            if !file.isDirectory {
                Text(file.formattedSize)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, minHeight: 112)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.18) : Color(uiColor: .secondarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 2)
        )
        .accessibilityIdentifier("file-grid-\(file.name)")
        .onTapGesture {
            if !browserVM.browseState.selectedFiles.isEmpty {
                browserVM.toggleSelection(path: file.path)
            } else {
                Task { await browserVM.openItem(file) }
            }
        }
        .onLongPressGesture {
            browserVM.toggleSelection(path: file.path)
        }
        .contextMenu {
            itemContextMenu(file: file, vm: browserVM)
        }
    }

    @ViewBuilder
    private func itemContextMenu(file: FileItem, vm browserVM: FileBrowserViewModel) -> some View {
        Button {
            Task { await browserVM.openItem(file) }
        } label: {
            Label("Open", systemImage: "arrow.up.right.square")
        }
        Button {
            browserVM.toggleSelection(path: file.path)
        } label: {
            Label(browserVM.browseState.selectedFiles.contains(file.path) ? "Deselect" : "Select", systemImage: "checkmark.circle")
        }
        Button {
            appModel.showFileDetails = file
        } label: {
            Label("Details", systemImage: "info.circle")
        }
        Divider()
        if file.source == .local && !file.isDirectory {
            Button {
                let url = URL(fileURLWithPath: file.path)
                appModel.activeShareSheet = ShareSheetItem(items: [url])
            } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        }
        if file.isArchive && file.source != .webdav {
            Button {
                Task { await browserVM.extractArchive(file) }
            } label: {
                Label("Extract archive", systemImage: "archivebox")
            }
        }
        Button {
            appModel.archiveTargets = [file]
            appModel.showArchiveNameDialog = true
        } label: {
            Label("Create archive", systemImage: "archivebox.fill")
        }
        Button {
            appModel.renameTarget = file
            appModel.showRenameDialog = true
        } label: {
            Label("Rename", systemImage: "pencil")
        }
        Button {
            browserVM.browseState.selectedFiles = [file.path]
            appModel.destinationPickerMode = .copy
            appModel.destinationPickerSources = [file]
            appModel.showDestinationPicker = true
        } label: {
            Label("Copy to…", systemImage: "doc.on.doc")
        }
        Button {
            browserVM.browseState.selectedFiles = [file.path]
            appModel.destinationPickerMode = .move
            appModel.destinationPickerSources = [file]
            appModel.showDestinationPicker = true
        } label: {
            Label("Move to…", systemImage: "folder")
        }
        if file.source == .local {
            Button {
                Task { await browserVM.toggleHidden(for: file) }
            } label: {
                Label(file.isHidden ? "Unhide" : "Hide", systemImage: file.isHidden ? "eye.fill" : "eye.slash.fill")
            }
        }
        Divider()
        Button(role: .destructive) {
            appModel.deleteTargets = [file]
            appModel.showDeleteConfirmation = true
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    private func iconForViewMode(_ mode: ViewMode) -> String {
        switch mode {
        case .list: return "list.bullet"
        case .compact: return "list.dash"
        case .grid: return "square.grid.2x2"
        }
    }
}
