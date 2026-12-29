// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI
import VoyagerCore

public struct ArchiveInspectorSheet: View {
    @EnvironmentObject var appModel: VoyagerAppModel
    @Environment(\.dismiss) private var dismiss
    let archiveFile: FileItem

    @State private var isLoading = true
    @State private var inspection: ArchiveInspectionResult?
    @State private var errorText: String?

    public init(archiveFile: FileItem) {
        self.archiveFile = archiveFile
    }

    public var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Inspecting \(archiveFile.name)…")
                } else if let errorText {
                    EmptyStateCard(
                        icon: "exclamationmark.triangle",
                        title: "Cannot inspect archive",
                        message: errorText
                    )
                } else if let inspection {
                    List {
                        Section("Overview") {
                            LabeledContent("Format", value: inspection.format.rawValue)
                            LabeledContent("Files", value: "\(inspection.fileCount)")
                            LabeledContent("Folders", value: "\(inspection.directoryCount)")
                            LabeledContent("Uncompressed", value: FileSizeFormatter.format(inspection.totalUncompressedBytes))
                            if inspection.unsafeEntryCount > 0 {
                                LabeledContent("Unsafe paths", value: "\(inspection.unsafeEntryCount)")
                                    .foregroundStyle(.red)
                            }
                        }
                        Section("Entries") {
                            ForEach(inspection.entries.prefix(300)) { entry in
                                HStack(spacing: 10) {
                                    Image(systemName: entry.isDirectory ? "folder.fill" : "doc.fill")
                                        .foregroundStyle(entry.isSafePath ? (entry.isDirectory ? Color.accentColor : .secondary) : .red)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(entry.path)
                                            .font(.caption.monospaced())
                                            .lineLimit(1)
                                        if !entry.isSafePath {
                                            Text("Blocked: unsafe traversal path")
                                                .font(.caption2)
                                                .foregroundStyle(.red)
                                        }
                                    }
                                    Spacer()
                                    if !entry.isDirectory {
                                        Text(FileSizeFormatter.format(entry.uncompressedSize))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Archive preview")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .accessibilityIdentifier("archive-inspector-close-button")
                }
            }
            .task {
                await inspect()
            }
        }
    }

    private func inspect() async {
        isLoading = true
        do {
            let data = try await appModel.browserVM.currentProvider.readData(path: archiveFile.path)
            let result = try ArchivePreviewInspector.inspect(archiveData: data, fileName: archiveFile.name)
            self.inspection = result
        } catch {
            self.errorText = UIErrorMessageFormatter.describe(error)
        }
        isLoading = false
    }
}

public struct QuickConnectSheet: View {
    @EnvironmentObject var appModel: VoyagerAppModel
    @Environment(\.dismiss) private var dismiss
    @State private var uriText = ""
    @State private var parsedConnection: RemoteConnection?
    @State private var errorMessage: String?

    public init() {}

    public var body: some View {
        NavigationStack {
            Form {
                Section("Connection URI") {
                    TextField("sftp://user:pass@host:22/path", text: $uriText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .accessibilityIdentifier("quick-connect-uri-field")
                        .onChange(of: uriText) { _, value in
                            if let parsed = ConnectionQuickConnectParser.parse(value) {
                                parsedConnection = parsed
                                errorMessage = nil
                            } else {
                                parsedConnection = nil
                                if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    errorMessage = "Enter a valid sftp://, ftp://, smb://, or https:// URI"
                                } else {
                                    errorMessage = nil
                                }
                            }
                        }
                }
                if let parsed = parsedConnection {
                    Section("Preview") {
                        LabeledContent("Protocol", value: parsed.connectionProtocol.displayName)
                        LabeledContent("Host", value: parsed.host)
                        LabeledContent("Port", value: "\(parsed.port)")
                        LabeledContent("Username", value: parsed.username.isEmpty ? "anonymous" : parsed.username)
                        LabeledContent("Path", value: parsed.remotePath)
                    }
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red).font(.caption)
                    }
                }
            }
            .navigationTitle("Quick connect")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect") {
                        guard let parsed = parsedConnection else { return }
                        appModel.editingConnection = parsed
                        dismiss()
                        appModel.saveConnection(parsed)
                        appModel.showConnectionEditor = true
                    }
                    .disabled(parsedConnection == nil)
                    .accessibilityIdentifier("quick-connect-confirm-button")
                }
            }
        }
    }
}

public struct DirectoryCompareScreen: View {
    @EnvironmentObject var appModel: VoyagerAppModel
    @State private var rightProvider: FileProvider = LocalFileProvider()
    @State private var rightPath: String = ""
    @State private var summary: DirectoryDiffSummary?
    @State private var errorMessage: String?
    @State private var isComparing = false

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Left: \(appModel.browserVM.browseState.currentPath)")
                    .font(.caption.monospaced())
                    .lineLimit(1)
                TextField("Right directory path", text: $rightPath)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button {
                    runCompare()
                } label: {
                    Label("Compare directories", systemImage: "arrow.left.arrow.right.square")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(rightPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isComparing)
            }
            .padding(12)
            .background(Color(uiColor: .secondarySystemBackground))

            if isComparing {
                ProgressView("Comparing directories…")
                    .padding(32)
                Spacer()
            } else if let errorMessage {
                EmptyStateCard(icon: "exclamationmark.triangle", title: "Comparison failed", message: errorMessage)
                Spacer()
            } else if let summary {
                List {
                    Section("Summary") {
                        LabeledContent("Differences", value: "\(summary.totalDifferences)")
                        LabeledContent("Left only", value: "\(summary.leftOnlyCount)")
                        LabeledContent("Right only", value: "\(summary.rightOnlyCount)")
                        LabeledContent("Modified", value: "\(summary.modifiedCount)")
                        LabeledContent("Identical", value: "\(summary.identicalCount)")
                    }
                    Section("Entries") {
                        ForEach(summary.entries.filter { $0.state != .identical }) { entry in
                            HStack(spacing: 10) {
                                Image(systemName: symbolForState(entry.state))
                                    .foregroundStyle(colorForState(entry.state))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.relativePath)
                                        .font(.subheadline)
                                        .lineLimit(1)
                                    Text(entry.state.rawValue)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            } else {
                EmptyStateCard(
                    icon: "arrow.left.arrow.right.square",
                    title: "Folder comparison",
                    message: "Enter another folder path to compare file trees and identify differences."
                )
                Spacer()
            }
        }
        .navigationTitle("Compare folders")
        .onAppear {
            if rightPath.isEmpty {
                rightPath = appModel.storageRootURL.path
            }
        }
    }

    private func runCompare() {
        isComparing = true
        errorMessage = nil
        let leftProvider = appModel.browserVM.currentProvider
        let leftPath = appModel.browserVM.browseState.currentPath
        let right = rightProvider
        let dest = PathUtilities.normalize(rightPath)
        Task {
            do {
                let result = try await DirectoryComparisonEngine.compare(
                    leftProvider: leftProvider,
                    leftRoot: leftPath,
                    rightProvider: right,
                    rightRoot: dest
                )
                await MainActor.run {
                    self.summary = result
                    self.isComparing = false
                }
            } catch {
                await MainActor.run {
                    self.errorMessage = UIErrorMessageFormatter.describe(error)
                    self.isComparing = false
                }
            }
        }
    }

    private func symbolForState(_ state: DirectorySyncState) -> String {
        switch state {
        case .identical: return "equal.circle.fill"
        case .leftOnly: return "minus.circle.fill"
        case .rightOnly: return "plus.circle.fill"
        case .modified: return "exclamationmark.circle.fill"
        case .typeMismatch: return "xmark.octagon.fill"
        }
    }

    private func colorForState(_ state: DirectorySyncState) -> Color {
        switch state {
        case .identical: return .green
        case .leftOnly: return .blue
        case .rightOnly: return .orange
        case .modified: return .purple
        case .typeMismatch: return .red
        }
    }
}

public struct TransferBarView: View {
    public let bytesTransferred: Int64
    public let totalBytes: Int64?
    public let bytesPerSecond: Double

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let totalBytes, totalBytes > 0 {
                ProgressView(value: Double(bytesTransferred) / Double(totalBytes))
            }
            HStack {
                Text(FileSizeFormatter.format(bytesTransferred))
                if let totalBytes {
                    Text("/ \(FileSizeFormatter.format(totalBytes))")
                }
                Spacer()
                Text(TransferBandwidthTracker.formatSpeed(bytesPerSecond: bytesPerSecond))
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }
}

public struct FilePreviewStrip: View {
    public let files: [FileItem]
    public let onSelect: (FileItem) -> Void

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(files.prefix(12)) { file in
                    Button {
                        onSelect(file)
                    } label: {
                        VStack(spacing: 4) {
                            FileIconView(file: file, size: 36)
                            Text(file.name)
                                .font(.caption2)
                                .lineLimit(1)
                                .frame(width: 64)
                                .foregroundStyle(.primary)
                        }
                        .padding(6)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }
}

public struct StorageVolumeCardView: View {
    public let volume: StorageVolumeInfo
    public let info: StorageInfo

    public var body: some View {
        VoyagerCard {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: volume.isRemovable ? "externaldrive.fill" : "internaldrive.fill")
                        .foregroundStyle(Color.accentColor)
                    Text(volume.description)
                        .font(.headline)
                    Spacer()
                    if let status = volume.statusLabel {
                        Text(status)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                if info.totalBytes > 0 {
                    ProgressView(value: info.usageFraction)
                    Text("\(FileSizeFormatter.format(info.usedBytes)) used · \(FileSizeFormatter.format(info.availableBytes)) free")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

public struct ConnectionStatusBadge: View {
    public let connection: RemoteConnection
    public let consecutiveFailures: Int

    public var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(consecutiveFailures == 0 ? Color.green : (consecutiveFailures < 3 ? Color.orange : Color.red))
                .frame(width: 7, height: 7)
            Text(connection.connectionProtocol.displayName)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color.secondary.opacity(0.12), in: Capsule())
    }
}
