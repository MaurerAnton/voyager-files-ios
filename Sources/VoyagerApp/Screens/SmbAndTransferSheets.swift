// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI
import VoyagerCore

public struct SmbSharePickerSheet: View {
    @EnvironmentObject var appModel: VoyagerAppModel
    @Environment(\.dismiss) private var dismiss
    @State private var host: String = ""
    @State private var portText: String = "445"
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var domain: String = ""
    @State private var isDiscovering: Bool = false
    @State private var shares: [FileItem] = []
    @State private var errorMessage: String?

    public init() {}

    public var body: some View {
        NavigationStack {
            Form {
                Section("SMB Server") {
                    TextField("Host or IP", text: $host)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .accessibilityIdentifier("smb-picker-host-field")
                    TextField("Port", text: $portText)
                        .keyboardType(.numberPad)
                        .accessibilityIdentifier("smb-picker-port-field")
                    TextField("Username", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("smb-picker-username-field")
                    SecureField("Password", text: $password)
                        .accessibilityIdentifier("smb-picker-password-field")
                    TextField("Domain (optional)", text: $domain)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("smb-picker-domain-field")
                    Button {
                        discover()
                    } label: {
                        HStack {
                            if isDiscovering {
                                ProgressView().controlSize(.small)
                            }
                            Text("Discover shares")
                        }
                    }
                    .disabled(host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isDiscovering)
                    .accessibilityIdentifier("smb-picker-discover-button")
                }

                if let errorMessage {
                    Section("Status") {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                if !shares.isEmpty {
                    Section("Available shares") {
                        ForEach(shares) { share in
                            Button {
                                addConnectionForShare(share)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "folder.fill").foregroundStyle(Color.accentColor)
                                    Text(share.name).foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: "plus.circle").foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Discover SMB shares")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func discover() {
        isDiscovering = true
        errorMessage = nil
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = Int(portText) ?? 445
        let u = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = password
        let d = domain.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            let service = SmbShareDiscoveryService()
            let result = await service.discoverShares(host: trimmedHost, port: port, username: u, password: p, domain: d)
            await MainActor.run {
                self.isDiscovering = false
                self.shares = result.shares
                self.errorMessage = result.errorMessage ?? (result.shares.isEmpty ? "No shares advertised or IPC$ discovery unsupported" : nil)
            }
        }
    }

    private func addConnectionForShare(_ share: FileItem) {
        let hostClean = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = Int(portText) ?? 445
        let connection = RemoteConnection(
            name: "\(hostClean)/\(share.name)",
            connectionProtocol: .smb,
            host: hostClean,
            port: port,
            useTls: false,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password,
            remotePath: "/",
            shareName: share.name,
            domain: domain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : domain
        )
        appModel.saveConnection(connection)
        appModel.openRemoteConnection(connection)
        dismiss()
    }
}

public struct TransferHistorySheet: View {
    @EnvironmentObject var appModel: VoyagerAppModel
    @Environment(\.dismiss) private var dismiss

    public init() {}

    public var body: some View {
        NavigationStack {
            Group {
                let state = appModel.browserVM.operationController.state
                if state.isRunning, let progress = state.progress {
                    VStack(spacing: 12) {
                        ProgressView(value: progress.fractionCompleted ?? 0)
                            .padding(.horizontal, 24)
                        Text(progress.label.resolved)
                            .font(.headline)
                        if let current = progress.currentItemName {
                            Text(current)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button("Cancel Transfer") {
                            appModel.browserVM.operationController.cancel()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .disabled(!state.canCancel)
                    }
                    .padding(32)
                } else {
                    EmptyStateCard(
                        icon: "arrow.left.arrow.right.circle",
                        title: "No active transfers",
                        message: "Copy, move, compress, and extract operations appear here with live progress."
                    )
                }
            }
            .navigationTitle("Transfers")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("transfers-done-button")
                }
            }
        }
    }
}

public struct IncomingShareOverlayBanner: View {
    @EnvironmentObject var appModel: VoyagerAppModel

    public var body: some View {
        if appModel.showIncomingShareBanner {
            HStack(spacing: 10) {
                Image(systemName: "square.and.arrow.down.fill")
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(appModel.pendingIncomingFiles.count) incoming file(s)")
                        .font(.caption.bold())
                    if let first = appModel.pendingIncomingFiles.first {
                        Text(first.name)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Button("Save") {
                    Task { await appModel.saveIncomingFilesToCurrentDirectory() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityIdentifier("incoming-banner-save-button")
            }
            .padding(10)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 12)
            .padding(.top, 6)
        }
    }
}

public struct FolderShortcutHandlerView: View {
    @EnvironmentObject var appModel: VoyagerAppModel

    public var body: some View {
        Color.clear
            .onReceive(NotificationCenter.default.publisher(for: .voyagerOpenURL)) { notification in
                guard let url = notification.object as? URL else { return }
                handleURL(url)
            }
    }

    private func handleURL(_ url: URL) {
        if let target = FolderShortcutTarget.parse(url: url) {
            appModel.selectedTab = .browser
            if let connId = target.connectionId, let conn = appModel.connections.first(where: { $0.id == connId }) {
                appModel.openRemoteConnection(conn)
            } else {
                Task { await appModel.browserVM.openLocalSession(path: target.path) }
            }
        }
    }
}

public extension Notification.Name {
    static let voyagerOpenURL = Notification.Name("com.maureranton.voyagerfiles.openURL")
}
