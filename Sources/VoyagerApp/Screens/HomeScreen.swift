// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI
import VoyagerCore

public struct HomeScreen: View {
    @EnvironmentObject var appModel: VoyagerAppModel
    @State private var homeSearchQuery: String = ""

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if appModel.showIncomingShareBanner {
                    incomingShareBanner
                }

                homeSearchBar

                ForEach(appModel.settings.homeLayout.visibleSections) { section in
                    switch section {
                    case .storage:
                        storageSection
                    case .storageAnalysis:
                        storageAnalysisSection
                    case .activeSessions:
                        activeSessionsSection
                    case .quickAccess:
                        quickAccessSection
                    case .recentFiles:
                        recentFilesSection
                    case .remoteConnections:
                        remoteConnectionsSection
                    case .bookmarks:
                        bookmarksSection
                    case .folders:
                        foldersSection
                    }
                }
            }
            .padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Voyager")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    appModel.editingConnection = nil
                    appModel.showConnectionEditor = true
                } label: {
                    Label("Add connection", systemImage: "plus.circle.fill")
                }
                .accessibilityIdentifier("home-add-connection-button")
            }
        }
        .onAppear {
            appModel.refreshTrash()
            appModel.refreshRecents()
            appModel.refreshConnections()
            appModel.refreshBookmarks()
        }
    }

    private var incomingShareBanner: some View {
        VoyagerCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "square.and.arrow.down.fill")
                        .foregroundStyle(Color.accentColor)
                    Text("Incoming shared files")
                        .font(.headline)
                    Spacer()
                    Text("\(appModel.pendingIncomingFiles.count)")
                        .font(.caption.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                }
                ForEach(appModel.pendingIncomingFiles.prefix(3)) { source in
                    Text(source.name)
                        .font(.subheadline)
                        .lineLimit(1)
                }
                HStack(spacing: 10) {
                    Button("Browse destination") {
                        appModel.selectedTab = .browser
                    }
                    .buttonStyle(.bordered)
                    Button("Save here") {
                        Task { await appModel.saveIncomingFilesToCurrentDirectory() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .accessibilityIdentifier("incoming-share-banner")
    }

    private var homeSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search shared storage…", text: $homeSearchQuery)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("home-search-field")
                .onSubmit {
                    let q = homeSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !q.isEmpty {
                        appModel.navigationPath.append(.sharedSearch(q))
                    }
                }
            if !homeSearchQuery.isEmpty {
                Button {
                    homeSearchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }
            Button("Search") {
                let q = homeSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                if !q.isEmpty {
                    appModel.navigationPath.append(.sharedSearch(q))
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .accessibilityIdentifier("home-search-submit-button")
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
    }

    private var storageSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Storage", identifier: "home-section-storage")
            ForEach(appModel.volumes) { volume in
                Button {
                    if let path = volume.path {
                        appModel.openLocalFolder(URL(fileURLWithPath: path))
                    }
                } label: {
                    VoyagerCard {
                        HStack(spacing: 12) {
                            Image(systemName: "internaldrive.fill")
                                .font(.title2)
                                .foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(volume.description)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    if let status = volume.statusLabel {
                                        Text(status)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                if let path = volume.path {
                                    Text(path)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                if appModel.storageInfo.totalBytes > 0 {
                                    ProgressView(value: appModel.storageInfo.usageFraction)
                                        .tint(Color.accentColor)
                                    Text("\(FileSizeFormatter.format(appModel.storageInfo.availableBytes)) free of \(FileSizeFormatter.format(appModel.storageInfo.totalBytes))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home-volume-\(volume.description)")
            }
            Button {
                appModel.showDocumentPicker = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "folder.badge.plus")
                    Text("Add folder from Files")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [5]))
                )
            }
            .accessibilityIdentifier("home-add-scoped-folder-button")
        }
    }

    private var storageAnalysisSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Manage storage", identifier: "home-section-analysis")
            NavigationLink(value: AppRoute.duplicates) {
                VoyagerCard {
                    HStack(spacing: 12) {
                        Image(systemName: "doc.on.doc.fill")
                            .font(.title2)
                            .foregroundStyle(.purple)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Find duplicate files")
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text("Scan by SHA-256 content hash and remove verified duplicates")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home-duplicates-link")

            Button {
                appModel.selectedTab = .analysis
            } label: {
                VoyagerCard {
                    HStack(spacing: 12) {
                        Image(systemName: "chart.pie.fill")
                            .font(.title2)
                            .foregroundStyle(.teal)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Space usage overview")
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text("Review largest folders, old media, archives, and large files")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home-open-analysis-button")
        }
    }

    private var activeSessionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Active sessions", identifier: "home-section-sessions")
            if appModel.browserVM.sessions.isEmpty {
                VoyagerCard {
                    Text("No active browsing sessions")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(appModel.browserVM.sessions) { session in
                    Button {
                        Task {
                            await appModel.browserVM.switchSession(to: session.id)
                            appModel.selectedTab = .browser
                        }
                    } label: {
                        VoyagerCard {
                            HStack(spacing: 12) {
                                Image(systemName: session.source == .local ? "folder.fill" : "network")
                                    .foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(session.title)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text(session.currentPath)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(session.source.displayName)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home-session-\(session.title)")
                }
            }
        }
    }

    private var quickAccessSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Quick access", identifier: "home-section-quick-access")
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(FileTypeFilter.allCases.filter { $0 != .all }) { filter in
                    NavigationLink(value: AppRoute.category(filter)) {
                        VStack(spacing: 6) {
                            Image(systemName: iconForFilter(filter))
                                .font(.title3)
                                .foregroundStyle(colorForFilter(filter))
                            Text(filter.label)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color(uiColor: .secondarySystemGroupedBackground))
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home-quick-\(filter.rawValue.lowercased())")
                }
            }
        }
    }

    private var recentFilesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Recent files", identifier: "home-section-recents")
            if appModel.recentFiles.isEmpty {
                VoyagerCard {
                    Text("No recent files found")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else {
                VoyagerCard {
                    VStack(spacing: 8) {
                        ForEach(appModel.recentFiles.prefix(5)) { file in
                            Button {
                                let url = URL(fileURLWithPath: file.path)
                                appModel.activeQuickLook = QuickLookItem(url: url)
                            } label: {
                                HStack(spacing: 10) {
                                    FileIconView(file: file, size: 24)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(file.name)
                                            .font(.subheadline)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(DateDisplayFormatter.string(from: file.lastModified))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(file.formattedSize)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            if file.id != appModel.recentFiles.prefix(5).last?.id {
                                Divider()
                            }
                        }
                    }
                }
            }
            Button {
                appModel.selectedTab = .recents
            } label: {
                Text("View all recent files")
                    .font(.subheadline.weight(.medium))
            }
            .accessibilityIdentifier("home-view-all-recents-button")
        }
    }

    private var remoteConnectionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Remote connections", identifier: "home-section-remotes")
            if appModel.connections.isEmpty {
                VoyagerCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("No remote servers added")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("Add connection") {
                            appModel.editingConnection = nil
                            appModel.showConnectionEditor = true
                        }
                        .buttonStyle(.bordered)
                    }
                }
            } else {
                ForEach(appModel.connections) { connection in
                    Button {
                        appModel.openRemoteConnection(connection)
                    } label: {
                        VoyagerCard {
                            HStack(spacing: 12) {
                                Image(systemName: "server.rack")
                                    .font(.title3)
                                    .foregroundStyle(.indigo)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(connection.name)
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                        if connection.isFavorite {
                                            Image(systemName: "star.fill")
                                                .font(.caption)
                                                .foregroundStyle(.yellow)
                                        }
                                    }
                                    Text(connection.displaySummary)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home-connection-\(connection.name)")
                }
            }
        }
    }

    private var bookmarksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Bookmarks", identifier: "home-section-bookmarks")
            if appModel.bookmarks.isEmpty {
                VoyagerCard {
                    Text("No bookmarks saved")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(appModel.bookmarks.prefix(5)) { bookmark in
                    Button {
                        if let connId = bookmark.connectionId, let conn = appModel.connections.first(where: { $0.id == connId }) {
                            appModel.openRemoteConnection(conn)
                        } else {
                            appModel.openLocalFolder(URL(fileURLWithPath: bookmark.path))
                        }
                    } label: {
                        VoyagerCard {
                            HStack(spacing: 12) {
                                Image(systemName: "bookmark.fill")
                                    .foregroundStyle(.orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(bookmark.name)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text(bookmark.path)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var foldersSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Folders", identifier: "home-section-folders")
            VoyagerCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Workspace")
                                .font(.headline)
                            Text(appModel.storageRootURL.path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button("Open") {
                            appModel.openLocalFolder(appModel.storageRootURL)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("home-open-workspace-button")
                    }
                    if !appModel.scopedFolders.isEmpty {
                        Divider()
                        ForEach(appModel.scopedFolders) { record in
                            if let url = appModel.folderStore.resolveURL(for: record) {
                                Button {
                                    appModel.openLocalFolder(url)
                                } label: {
                                    HStack {
                                        Image(systemName: "folder.badge.person.crop")
                                            .foregroundStyle(.teal)
                                        Text(record.name)
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption)
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
    }

    private func sectionHeader(_ title: String, identifier: String) -> some View {
        Text(title)
            .font(.title3.weight(.semibold))
            .accessibilityIdentifier(identifier)
    }

    private func iconForFilter(_ filter: FileTypeFilter) -> String {
        switch filter {
        case .all: return "square.grid.2x2"
        case .folders: return "folder.fill"
        case .images: return "photo.fill"
        case .videos: return "film.fill"
        case .audio: return "music.note"
        case .documents: return "doc.text.fill"
        case .archives: return "archivebox.fill"
        case .apps: return "shippingbox.fill"
        }
    }

    private func colorForFilter(_ filter: FileTypeFilter) -> Color {
        switch filter {
        case .all: return .gray
        case .folders: return Color.accentColor
        case .images: return .pink
        case .videos: return .purple
        case .audio: return .orange
        case .documents: return .blue
        case .archives: return .brown
        case .apps: return .green
        }
    }
}
