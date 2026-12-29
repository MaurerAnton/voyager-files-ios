// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI
import VoyagerCore

public struct ConnectionsScreen: View {
    @EnvironmentObject var appModel: VoyagerAppModel
    @State private var searchText = ""

    public init() {}

    private var filtered: [RemoteConnection] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return appModel.connections }
        return appModel.connections.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed)
                || $0.host.localizedCaseInsensitiveContains(trimmed)
                || $0.connectionProtocol.displayName.localizedCaseInsensitiveContains(trimmed)
        }
    }

    public var body: some View {
        List {
            if filtered.isEmpty {
                EmptyStateCard(
                    icon: "server.rack",
                    title: "No remote servers",
                    message: "Add an SFTP, FTP, SMB, or WebDAV server to browse your remote files."
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(filtered) { connection in
                    Button {
                        appModel.openRemoteConnection(connection)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: protocolIcon(connection.connectionProtocol))
                                .font(.title3)
                                .foregroundStyle(.indigo)
                                .frame(width: 32)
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
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            appModel.deleteConnection(connection)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        Button {
                            appModel.editingConnection = connection
                            appModel.showConnectionEditor = true
                        } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                    .contextMenu {
                        Button {
                            appModel.connectionRepository.toggleFavorite(id: connection.id)
                            appModel.refreshConnections()
                        } label: {
                            Label(connection.isFavorite ? "Unfavorite" : "Favorite", systemImage: "star")
                        }
                        Button {
                            appModel.editingConnection = connection
                            appModel.showConnectionEditor = true
                        } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            appModel.deleteConnection(connection)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .searchable(text: $searchText, prompt: "Search connections")
        .navigationTitle("Remote connections")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    appModel.editingConnection = nil
                    appModel.showConnectionEditor = true
                } label: {
                    Label("Add connection", systemImage: "plus")
                }
                .accessibilityIdentifier("connections-add-button")
            }
        }
    }

    private func protocolIcon(_ proto: ConnectionProtocol) -> String {
        switch proto {
        case .sftp: return "key.fill"
        case .ftp: return "arrow.left.arrow.right.circle.fill"
        case .smb: return "desktopcomputer"
        case .webdav: return "globe"
        }
    }
}

public struct ConnectionEditorSheet: View {
    @EnvironmentObject var appModel: VoyagerAppModel
    @Environment(\.dismiss) private var dismiss
    let existing: RemoteConnection?

    @State private var name: String = ""
    @State private var proto: ConnectionProtocol = .sftp
    @State private var host: String = ""
    @State private var portText: String = "22"
    @State private var useTls: Bool = false
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var remotePath: String = "/"
    @State private var shareName: String = ""
    @State private var domain: String = ""
    @State private var showPassword: Bool = false
    @State private var validationErrors: [String] = []

    public init(connection: RemoteConnection? = nil) {
        self.existing = connection
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("Protocol") {
                    Picker("Protocol", selection: $proto) {
                        ForEach(ConnectionProtocol.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                    .accessibilityIdentifier("connection-protocol-picker")
                    .onChange(of: proto) { _, newProto in
                        if existing == nil {
                            portText = "\(newProto.defaultPort)"
                            useTls = newProto.defaultUseTls
                        }
                    }
                }

                Section("Server") {
                    TextField("Display name", text: $name)
                        .accessibilityIdentifier("connection-name-field")
                    TextField("Host or IP address", text: $host)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .accessibilityIdentifier("connection-host-field")
                    TextField("Port", text: $portText)
                        .keyboardType(.numberPad)
                        .accessibilityIdentifier("connection-port-field")
                    if proto == .ftp || proto == .webdav {
                        Toggle("Use TLS / HTTPS", isOn: $useTls)
                            .accessibilityIdentifier("connection-tls-toggle")
                    }
                    TextField("Remote path", text: $remotePath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("connection-path-field")
                }

                if proto == .smb {
                    Section("SMB Share") {
                        TextField("Share name", text: $shareName)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("connection-share-field")
                        TextField("Domain (optional)", text: $domain)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("connection-domain-field")
                    }
                }

                Section("Credentials") {
                    TextField("Username", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("connection-username-field")
                    HStack {
                        if showPassword {
                            TextField("Password", text: $password)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .accessibilityIdentifier("connection-password-field")
                        } else {
                            SecureField("Password", text: $password)
                                .accessibilityIdentifier("connection-password-secure-field")
                        }
                        Button {
                            showPassword.toggle()
                        } label: {
                            Image(systemName: showPassword ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    if proto == .sftp {
                        Button {
                            let generated = SshKeyGenerator.generateEd25519()
                            appModel.browserVM.toast = ToastMessage(text: "Generated key: \(generated.fingerprintSHA256)")
                        } label: {
                            Label("Generate SSH key pair", systemImage: "key.horizontal")
                        }
                        Button {
                            appModel.showHostKeysSheet = true
                        } label: {
                            Label("Manage trusted host keys", systemImage: "checkmark.shield")
                        }
                    }
                }

                if !validationErrors.isEmpty {
                    Section("Validation") {
                        ForEach(validationErrors, id: \.self) { err in
                            Text(err)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                }
            }
            .navigationTitle(existing == nil ? "New connection" : "Edit connection")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("connection-cancel-button")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .accessibilityIdentifier("connection-save-button")
                }
            }
            .onAppear {
                if let existing {
                    name = existing.name
                    proto = existing.connectionProtocol
                    host = existing.host
                    portText = "\(existing.port)"
                    useTls = existing.useTls
                    username = existing.username
                    password = existing.password
                    remotePath = existing.remotePath
                    shareName = existing.shareName ?? ""
                    domain = existing.domain ?? ""
                }
            }
        }
    }

    private func save() {
        let errors = ConnectionFormValidator.validate(
            name: name,
            host: host,
            portText: portText,
            username: username,
            shareName: shareName,
            connectionProtocol: proto
        )
        if !errors.isEmpty {
            validationErrors = errors
            return
        }
        let port = Int(portText) ?? proto.defaultPort
        let connection = RemoteConnection(
            id: existing?.id ?? 0,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            connectionProtocol: proto,
            host: host.trimmingCharacters(in: .whitespacesAndNewlines),
            port: port,
            useTls: useTls,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password,
            remotePath: PathUtilities.normalize(remotePath),
            shareName: shareName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : shareName.trimmingCharacters(in: .whitespacesAndNewlines),
            domain: domain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : domain.trimmingCharacters(in: .whitespacesAndNewlines),
            lastConnected: existing?.lastConnected ?? 0,
            isFavorite: existing?.isFavorite ?? false
        )
        appModel.saveConnection(connection)
        dismiss()
    }
}

public struct SharedStorageSearchScreen: View {
    @EnvironmentObject var appModel: VoyagerAppModel
    @StateObject private var searchVM = StorageSearchViewModel()
    let initialQuery: String

    public init(initialQuery: String) {
        self.initialQuery = initialQuery
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search shared storage", text: $searchVM.query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("shared-search-field")
                    .onSubmit { performSearch() }
                Button("Search") { performSearch() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .accessibilityIdentifier("shared-search-button")
            }
            .padding(10)
            .background(Color(uiColor: .secondarySystemGroupedBackground))

            HStack {
                Picker("Type", selection: $searchVM.fileTypeFilter) {
                    ForEach(FileTypeFilter.allCases) { filter in
                        Text(filter.label).tag(filter)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("shared-search-type-picker")

                Picker("Sort", selection: $searchVM.sortBy) {
                    ForEach(SortBy.allCases, id: \.self) { sort in
                        Text(sort.label).tag(sort)
                    }
                }
                .pickerStyle(.menu)
                Spacer()
                if searchVM.isSearching {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)

            if searchVM.hasSearched && searchVM.results.isEmpty {
                EmptyStateCard(
                    icon: "magnifyingglass",
                    title: "No matches found",
                    message: "No files or folders in shared storage matched \"\(searchVM.query)\"."
                )
                Spacer()
            } else {
                List(searchVM.results) { item in
                    HStack(spacing: 12) {
                        FileIconView(file: item.file, size: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.file.name)
                                .font(.body)
                                .lineLimit(1)
                            Text(item.parentDirectory)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button(item.file.isDirectory ? "Open" : "Show") {
                            let targetDir = item.file.isDirectory ? item.file.path : item.parentDirectory
                            appModel.selectedTab = .browser
                            Task { await appModel.browserVM.openLocalSession(path: targetDir) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Search shared storage")
        .onAppear {
            if searchVM.query.isEmpty {
                searchVM.query = initialQuery
                performSearch()
            }
        }
        .onChange(of: searchVM.fileTypeFilter) { _, _ in performSearch() }
        .onChange(of: searchVM.sortBy) { _, _ in performSearch() }
    }

    private func performSearch() {
        let roots = [appModel.storageRootURL]
        let showHidden = appModel.settings.showHiddenFiles
        Task {
            await searchVM.search(roots: roots, showHidden: showHidden)
        }
    }
}
