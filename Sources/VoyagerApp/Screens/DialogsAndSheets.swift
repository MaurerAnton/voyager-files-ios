// SPDX-License-Identifier: GPL-3.0-only

import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VoyagerCore

public struct QuickLookItem: Identifiable {
    public let id = UUID()
    public let url: URL

    public init(url: URL) {
        self.url = url
    }
}

public struct ShareSheetItem: Identifiable {
    public let id = UUID()
    public let items: [Any]

    public init(items: [Any]) {
        self.items = items
    }
}

struct QuickLookContainerView: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL

        init(url: URL) {
            self.url = url
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
            1
        }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}

struct ShareSheetActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

public struct DocumentPickerView: UIViewControllerRepresentable {
    public let onPick: (URL) -> Void

    public init(onPick: @escaping (URL) -> Void) {
        self.onPick = onPick
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    public func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    public func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    public final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void

        init(onPick: @escaping (URL) -> Void) {
            self.onPick = onPick
        }

        public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let first = urls.first {
                onPick(first)
            }
        }
    }
}

struct SessionsSheet: View {
    @EnvironmentObject var appModel: VoyagerAppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if appModel.browserVM.sessions.isEmpty {
                    Text("No open sessions")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(appModel.browserVM.sessions) { session in
                        Button {
                            Task {
                                await appModel.browserVM.switchSession(to: session.id)
                                appModel.selectedTab = .browser
                                dismiss()
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: session.source == .local ? "folder.fill" : "network")
                                    .foregroundStyle(session.id == appModel.browserVM.activeSessionId ? Color.accentColor : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(session.title)
                                        .font(.body.weight(session.id == appModel.browserVM.activeSessionId ? .semibold : .regular))
                                        .foregroundStyle(.primary)
                                    Text(session.currentPath)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if session.id == appModel.browserVM.activeSessionId {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                        .accessibilityIdentifier("session-row-\(session.title)")
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            let session = appModel.browserVM.sessions[index]
                            appModel.browserVM.closeSession(session.id)
                        }
                    }
                }
            }
            .navigationTitle("Sessions")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .accessibilityIdentifier("sessions-sheet-close-button")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task {
                            await appModel.browserVM.openLocalSession(path: appModel.storageRootURL.path, title: "Workspace")
                            dismiss()
                        }
                    } label: {
                        Label("New Local Session", systemImage: "plus")
                    }
                    .accessibilityIdentifier("sessions-new-local-button")
                }
            }
        }
    }
}

struct DestinationPickerSheet: View {
    @EnvironmentObject var appModel: VoyagerAppModel
    @Environment(\.dismiss) private var dismiss
    let mode: TransferMode
    let sources: [FileItem]

    @State private var currentPath: String = ""
    @State private var folders: [FileItem] = []

    var body: some View {
        NavigationStack {
            List {
                Section("Destination") {
                    Text(currentPath)
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                    Button {
                        let parent = appModel.browserVM.currentProvider.getParentPath(path: currentPath) ?? currentPath
                        Task { await loadFolders(parent) }
                    } label: {
                        Label("Parent folder", systemImage: "arrow.up")
                    }
                    .disabled(currentPath == "/")
                }
                Section("Folders") {
                    if folders.isEmpty {
                        Text("No subfolders here")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(folders) { folder in
                        Button {
                            Task { await loadFolders(folder.path) }
                        } label: {
                            HStack {
                                Image(systemName: "folder.fill")
                                    .foregroundStyle(Color.accentColor)
                                Text(folder.name)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("\(mode.rawValue) to…")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("\(mode.rawValue) Here") {
                        let dest = currentPath
                        let items = sources
                        dismiss()
                        Task {
                            if mode == .copy {
                                await appModel.browserVM.copyItems(items, toDestinationDirectory: dest)
                            } else {
                                await appModel.browserVM.moveItems(items, toDestinationDirectory: dest)
                            }
                        }
                    }
                    .accessibilityIdentifier("destination-confirm-button")
                }
            }
            .task {
                await loadFolders(appModel.browserVM.browseState.currentPath)
            }
        }
    }

    private func loadFolders(_ path: String) async {
        currentPath = path
        let listed = (try? await appModel.browserVM.currentProvider.listFiles(path: path)) ?? []
        folders = listed.filter(\.isDirectory).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

struct FileDetailsSheet: View {
    @EnvironmentObject var appModel: VoyagerAppModel
    @Environment(\.dismiss) private var dismiss
    let file: FileItem

    var body: some View {
        NavigationStack {
            List {
                Section("General") {
                    LabeledContent("Name", value: file.name)
                    LabeledContent("Type", value: file.isDirectory ? "Folder" : (file.mimeType))
                    LabeledContent("Size", value: file.isDirectory ? "—" : file.formattedSize)
                    LabeledContent("Modified", value: DateDisplayFormatter.string(from: file.lastModified))
                    if file.isHidden {
                        LabeledContent("Visibility", value: "Hidden")
                    }
                }
                Section("Location") {
                    LabeledContent("Path", value: file.path)
                    LabeledContent("Source", value: file.source.displayName)
                    if let permissions = file.permissions {
                        LabeledContent("Permissions", value: permissions)
                    }
                    if let owner = file.owner {
                        LabeledContent("Owner", value: owner)
                    }
                }
                if file.source == .local && !file.isDirectory && !file.path.contains(LocalTrashManager.trashDirectoryName) {
                    Section("Visibility") {
                        Button {
                            let target = file
                            dismiss()
                            Task { await appModel.browserVM.toggleHidden(for: target) }
                        } label: {
                            Label(file.isHidden ? "Unhide item" : "Hide item", systemImage: file.isHidden ? "eye.fill" : "eye.slash.fill")
                        }
                    }
                }
            }
            .navigationTitle("Details")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("details-done-button")
                }
            }
        }
    }
}

struct ArchiveNameDialog: View {
    @EnvironmentObject var appModel: VoyagerAppModel
    @Environment(\.dismiss) private var dismiss
    let targets: [FileItem]

    @State private var archiveName: String = ""
    @State private var format: ArchiveFormat = .zip
    @State private var validationError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Archive") {
                    TextField("Archive name", text: $archiveName)
                        .accessibilityIdentifier("archive-name-field")
                    Picker("Format", selection: $format) {
                        ForEach(ArchiveFormat.allCases.filter(\.canCreate)) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .accessibilityIdentifier("archive-format-picker")
                    if let validationError {
                        Text(validationError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                Section("Items") {
                    ForEach(targets) { item in
                        HStack {
                            FileIconView(file: item, size: 20)
                            Text(item.name)
                        }
                    }
                }
            }
            .navigationTitle("Create archive")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        switch ArchiveNameValidator.validate(archiveName, format: format) {
                        case .valid(let name):
                            validationError = nil
                            dismiss()
                            Task {
                                await appModel.browserVM.createArchive(items: targets, name: name, format: format)
                            }
                        case .invalid(let message):
                            validationError = message
                        }
                    }
                    .accessibilityIdentifier("archive-create-button")
                }
            }
            .onAppear {
                if archiveName.isEmpty {
                    let base = targets.count == 1 ? (targets[0].name as NSString).deletingPathExtension : "archive"
                    archiveName = base.isEmpty ? "archive" : base
                }
            }
        }
    }
}

struct ArchiveReportDialog: View {
    @EnvironmentObject var appModel: VoyagerAppModel
    @Environment(\.dismiss) private var dismiss
    let report: ArchiveExtractionReport

    var body: some View {
        NavigationStack {
            List {
                Section("Summary") {
                    LabeledContent("Destination", value: report.root.name)
                    LabeledContent("Extracted files", value: "\(report.extractedFiles)")
                    LabeledContent("Extracted entries", value: "\(report.extractedEntries)")
                    LabeledContent("Status", value: report.complete ? "Complete" : "Incomplete")
                }
                if !report.renamed.isEmpty {
                    Section("Renamed (\(report.renamedCount))") {
                        ForEach(report.renamed, id: \.entryPath) { item in
                            VStack(alignment: .leading) {
                                Text(item.entryPath).font(.caption.monospaced())
                                Text("→ \(item.newName)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !report.notExtracted.isEmpty {
                    Section("Skipped (\(report.notExtractedCount))") {
                        ForEach(report.notExtracted, id: \.entryPath) { item in
                            VStack(alignment: .leading) {
                                Text(item.entryPath).font(.caption.monospaced())
                                Text(item.errorDescription).font(.caption).foregroundStyle(.red)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Extraction report")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        appModel.browserVM.lastArchiveReport = nil
                        dismiss()
                    }
                }
            }
        }
    }
}

struct SftpHostKeysSheet: View {
    @EnvironmentObject var appModel: VoyagerAppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let keys = appModel.knownHostsRepository.snapshot().allKeys
        NavigationStack {
            List {
                if keys.isEmpty {
                    Text("No trusted SFTP host keys")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(keys) { key in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(key.host):\(key.port)").font(.headline)
                            Text(key.algorithm).font(.caption).foregroundStyle(.secondary)
                            Text(key.fingerprint).font(.caption2.monospaced()).foregroundStyle(.secondary)
                        }
                        .swipeActions {
                            Button("Remove", role: .destructive) {
                                appModel.knownHostsRepository.remove(host: key.host, port: key.port, algorithm: key.algorithm)
                            }
                        }
                    }
                }
            }
            .navigationTitle("SFTP host keys")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

struct BookmarksScreen: View {
    @EnvironmentObject var appModel: VoyagerAppModel

    var body: some View {
        List {
            if appModel.bookmarks.isEmpty {
                EmptyStateCard(
                    icon: "bookmark",
                    title: "No bookmarks yet",
                    message: "Bookmark frequently used folders from the browser menu."
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(appModel.bookmarks) { bookmark in
                    Button {
                        if let connId = bookmark.connectionId, let conn = appModel.connections.first(where: { $0.id == connId }) {
                            appModel.openRemoteConnection(conn)
                        } else {
                            appModel.openLocalFolder(URL(fileURLWithPath: bookmark.path))
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "bookmark.fill").foregroundStyle(.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(bookmark.name).font(.body).foregroundStyle(.primary)
                                Text(bookmark.path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Text(bookmark.source.displayName)
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.15), in: Capsule())
                        }
                    }
                }
                .onDelete { offsets in
                    for index in offsets {
                        let item = appModel.bookmarks[index]
                        appModel.bookmarkRepository.delete(item)
                    }
                    appModel.refreshBookmarks()
                }
            }
        }
        .navigationTitle("Bookmarks")
    }
}
