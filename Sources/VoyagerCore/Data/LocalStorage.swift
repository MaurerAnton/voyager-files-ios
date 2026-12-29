// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public final class PreferencesManager: @unchecked Sendable {
    private let defaults: UserDefaults
    private let suiteName: String?
    private let lock = NSLock()

    public init(suiteName: String? = nil) {
        self.suiteName = suiteName
        if let suiteName, let custom = UserDefaults(suiteName: suiteName) {
            self.defaults = custom
        } else {
            self.defaults = .standard
        }
    }

    private enum Keys {
        static let searchBarMode = "search_bar_mode"
        static let themePalette = "theme_palette"
        static let customPrimary = "custom_primary_color"
        static let customBackground = "custom_background_color"
        static let customSurface = "custom_surface_color"
        static let showHidden = "show_hidden_files"
        static let sortBy = "sort_by"
        static let sortOrder = "sort_order"
        static let categorySortBy = "category_sort_by"
        static let categorySortOrder = "category_sort_order"
        static let viewMode = "view_mode"
        static let defaultPath = "default_path"
        static let autoCloseSessions = "auto_close_sessions"
        static let sessionAutoCloseTimeout = "session_auto_close_timeout"
        static let homeSectionOrder = "home_section_order"
        static let homeHiddenSections = "home_hidden_sections"
        static let remoteDownloadBehavior = "remote_download_behavior"
        static let duplicateExcludedFolders = "duplicate_excluded_folders"
    }

    public func loadSettings() -> AppSettings {
        lock.lock()
        defer { lock.unlock() }
        let searchMode = SearchBarMode.fromName(defaults.string(forKey: Keys.searchBarMode))
        let paletteRaw = defaults.string(forKey: Keys.themePalette)
        let palette = paletteRaw.flatMap(ThemePalette.init(rawValue:)) ?? .system
        let layout = HomeLayout.fromPersisted(
            order: defaults.string(forKey: Keys.homeSectionOrder),
            hidden: defaults.string(forKey: Keys.homeHiddenSections)
        )
        let downloadRaw = defaults.string(forKey: Keys.remoteDownloadBehavior)
        let downloadBehavior = downloadRaw.flatMap(RemoteDownloadBehavior.init(rawValue:)) ?? .ask
        let excluded = defaults.stringArray(forKey: Keys.duplicateExcludedFolders) ?? []
        let timeout = SessionAutoCloseTimeout.fromName(defaults.string(forKey: Keys.sessionAutoCloseTimeout))
        let autoClose = defaults.bool(forKey: Keys.autoCloseSessions)
        let showHidden = defaults.bool(forKey: Keys.showHidden)
        return AppSettings(
            searchBarMode: searchMode,
            themePalette: palette,
            homeLayout: layout,
            remoteDownloadBehavior: downloadBehavior,
            showHiddenFiles: showHidden,
            duplicateExcludedFolders: excluded,
            sessionAutoCloseTimeout: timeout,
            autoCloseIdleSessions: autoClose
        )
    }

    public func saveSettings(_ settings: AppSettings) {
        lock.lock()
        defer { lock.unlock() }
        defaults.set(settings.searchBarMode.rawValue, forKey: Keys.searchBarMode)
        defaults.set(settings.themePalette.rawValue, forKey: Keys.themePalette)
        defaults.set(settings.homeLayout.persistedOrder, forKey: Keys.homeSectionOrder)
        defaults.set(settings.homeLayout.persistedHidden, forKey: Keys.homeHiddenSections)
        defaults.set(settings.remoteDownloadBehavior.rawValue, forKey: Keys.remoteDownloadBehavior)
        defaults.set(settings.showHiddenFiles, forKey: Keys.showHidden)
        defaults.set(settings.duplicateExcludedFolders, forKey: Keys.duplicateExcludedFolders)
        defaults.set(settings.sessionAutoCloseTimeout.rawValue, forKey: Keys.sessionAutoCloseTimeout)
        defaults.set(settings.autoCloseIdleSessions, forKey: Keys.autoCloseSessions)
    }

    public func searchBarMode() -> SearchBarMode {
        SearchBarMode.fromName(defaults.string(forKey: Keys.searchBarMode))
    }

    public func setSearchBarMode(_ mode: SearchBarMode) {
        lock.lock()
        defaults.set(mode.rawValue, forKey: Keys.searchBarMode)
        lock.unlock()
    }

    public func themePalette() -> ThemePalette {
        guard let raw = defaults.string(forKey: Keys.themePalette) else { return .system }
        return ThemePalette(rawValue: raw) ?? .system
    }

    public func setThemePalette(_ palette: ThemePalette) {
        lock.lock()
        defaults.set(palette.rawValue, forKey: Keys.themePalette)
        lock.unlock()
    }

    public func customColors() -> (primary: Int64, background: Int64, surface: Int64)? {
        guard defaults.object(forKey: Keys.customPrimary) != nil,
              defaults.object(forKey: Keys.customBackground) != nil,
              defaults.object(forKey: Keys.customSurface) != nil else {
            return nil
        }
        return (
            defaults.object(forKey: Keys.customPrimary) as? Int64 ?? 0,
            defaults.object(forKey: Keys.customBackground) as? Int64 ?? 0,
            defaults.object(forKey: Keys.customSurface) as? Int64 ?? 0
        )
    }

    public func setCustomColors(primary: Int64, background: Int64, surface: Int64) {
        lock.lock()
        defaults.set(NSNumber(value: primary), forKey: Keys.customPrimary)
        defaults.set(NSNumber(value: background), forKey: Keys.customBackground)
        defaults.set(NSNumber(value: surface), forKey: Keys.customSurface)
        lock.unlock()
    }

    public func showHiddenFiles() -> Bool {
        defaults.bool(forKey: Keys.showHidden)
    }

    public func setShowHiddenFiles(_ show: Bool) {
        lock.lock()
        defaults.set(show, forKey: Keys.showHidden)
        lock.unlock()
    }

    public func sortBy() -> SortBy {
        guard let raw = defaults.string(forKey: Keys.sortBy) else { return .name }
        return SortBy(rawValue: raw) ?? .name
    }

    public func setSortBy(_ by: SortBy) {
        lock.lock()
        defaults.set(by.rawValue, forKey: Keys.sortBy)
        lock.unlock()
    }

    public func sortOrder() -> SortOrder {
        guard let raw = defaults.string(forKey: Keys.sortOrder) else { return .ascending }
        return SortOrder(rawValue: raw) ?? .ascending
    }

    public func setSortOrder(_ order: SortOrder) {
        lock.lock()
        defaults.set(order.rawValue, forKey: Keys.sortOrder)
        lock.unlock()
    }

    public func categorySort() -> CategorySort {
        let by = defaults.string(forKey: Keys.categorySortBy).flatMap(SortBy.init(rawValue:)) ?? .name
        let order = defaults.string(forKey: Keys.categorySortOrder).flatMap(SortOrder.init(rawValue:)) ?? .ascending
        return CategorySort(by: by, order: order)
    }

    public func setCategorySort(_ sort: CategorySort) {
        lock.lock()
        defaults.set(sort.by.rawValue, forKey: Keys.categorySortBy)
        defaults.set(sort.order.rawValue, forKey: Keys.categorySortOrder)
        lock.unlock()
    }

    public func viewMode() -> ViewMode {
        guard let raw = defaults.string(forKey: Keys.viewMode) else { return .list }
        return ViewMode(rawValue: raw) ?? .list
    }

    public func setViewMode(_ mode: ViewMode) {
        lock.lock()
        defaults.set(mode.rawValue, forKey: Keys.viewMode)
        lock.unlock()
    }

    public func defaultPath() -> String {
        defaults.string(forKey: Keys.defaultPath) ?? NSHomeDirectory()
    }

    public func setDefaultPath(_ path: String) {
        lock.lock()
        defaults.set(path, forKey: Keys.defaultPath)
        lock.unlock()
    }

    public func autoCloseSessions() -> Bool {
        defaults.bool(forKey: Keys.autoCloseSessions)
    }

    public func setAutoCloseSessions(_ enabled: Bool) {
        lock.lock()
        defaults.set(enabled, forKey: Keys.autoCloseSessions)
        lock.unlock()
    }

    public func sessionAutoCloseTimeout() -> SessionAutoCloseTimeout {
        SessionAutoCloseTimeout.fromName(defaults.string(forKey: Keys.sessionAutoCloseTimeout))
    }

    public func setSessionAutoCloseTimeout(_ timeout: SessionAutoCloseTimeout) {
        lock.lock()
        defaults.set(timeout.rawValue, forKey: Keys.sessionAutoCloseTimeout)
        lock.unlock()
    }

    public func homeLayout() -> HomeLayout {
        HomeLayout.fromPersisted(
            order: defaults.string(forKey: Keys.homeSectionOrder),
            hidden: defaults.string(forKey: Keys.homeHiddenSections)
        )
    }

    public func setHomeLayout(_ layout: HomeLayout) {
        lock.lock()
        defaults.set(layout.persistedOrder, forKey: Keys.homeSectionOrder)
        defaults.set(layout.persistedHidden, forKey: Keys.homeHiddenSections)
        lock.unlock()
    }

    public func setHomeSectionVisible(_ section: HomeSection, visible: Bool) {
        setHomeLayout(homeLayout().withVisibility(section: section, visible: visible))
    }

    public func moveHomeSection(_ section: HomeSection, offset: Int) {
        setHomeLayout(homeLayout().move(section: section, offset: offset))
    }

    public func remoteDownloadBehavior() -> RemoteDownloadBehavior {
        guard let raw = defaults.string(forKey: Keys.remoteDownloadBehavior) else { return .ask }
        return RemoteDownloadBehavior(rawValue: raw) ?? .ask
    }

    public func setRemoteDownloadBehavior(_ behavior: RemoteDownloadBehavior) {
        lock.lock()
        defaults.set(behavior.rawValue, forKey: Keys.remoteDownloadBehavior)
        lock.unlock()
    }

    public func duplicateExcludedFolders() -> [String] {
        defaults.stringArray(forKey: Keys.duplicateExcludedFolders) ?? []
    }

    public func setDuplicateExcludedFolders(_ folders: [String]) {
        lock.lock()
        defaults.set(folders, forKey: Keys.duplicateExcludedFolders)
        lock.unlock()
    }

    public func clearAll() {
        lock.lock()
        let keys = [
            Keys.searchBarMode, Keys.themePalette, Keys.customPrimary, Keys.customBackground,
            Keys.customSurface, Keys.showHidden, Keys.sortBy, Keys.sortOrder, Keys.categorySortBy,
            Keys.categorySortOrder, Keys.viewMode, Keys.defaultPath, Keys.autoCloseSessions,
            Keys.sessionAutoCloseTimeout, Keys.homeSectionOrder, Keys.homeHiddenSections,
            Keys.remoteDownloadBehavior, Keys.duplicateExcludedFolders
        ]
        for key in keys {
            defaults.removeObject(forKey: key)
        }
        lock.unlock()
    }
}

public final class ConnectionRepository: @unchecked Sendable {
    private let storageURL: URL
    private let credentialCipher: CredentialCipher
    private let passwordStore: KeychainPasswordStore
    private let lock = NSLock()
    private var connections: [RemoteConnection] = []

    public init(
        storageURL: URL,
        credentialCipher: CredentialCipher = KeychainCredentialCipher(),
        passwordStore: KeychainPasswordStore = KeychainPasswordStore()
    ) {
        self.storageURL = storageURL
        self.credentialCipher = credentialCipher
        self.passwordStore = passwordStore
        load()
    }

    public func getAll() -> [RemoteConnection] {
        lock.lock()
        defer { lock.unlock() }
        return connections.map(revealCredential)
    }

    public func getById(_ id: Int64) -> RemoteConnection? {
        getAll().first { $0.id == id }
    }

    @discardableResult
    public func save(connection: RemoteConnection) throws -> Int64 {
        let protected = protectCredential(connection)
        lock.lock()
        defer { lock.unlock() }
        if protected.id == 0 {
            let nextId = (connections.map(\.id).max() ?? 0) + 1
            var copy = protected
            copy.id = nextId
            connections.append(copy)
            persistLocked()
            if !connection.password.isEmpty {
                passwordStore.storePassword(connection.password, forConnectionId: nextId)
            }
            return nextId
        } else {
            if let idx = connections.firstIndex(where: { $0.id == protected.id }) {
                connections[idx] = protected
            } else {
                connections.append(protected)
            }
            persistLocked()
            if !connection.password.isEmpty {
                passwordStore.storePassword(connection.password, forConnectionId: protected.id)
            }
            return protected.id
        }
    }

    public func delete(connection: RemoteConnection) {
        lock.lock()
        connections.removeAll { $0.id == connection.id }
        persistLocked()
        lock.unlock()
        passwordStore.deletePassword(forConnectionId: connection.id)
    }

    public func delete(id: Int64) {
        lock.lock()
        connections.removeAll { $0.id == id }
        persistLocked()
        lock.unlock()
        passwordStore.deletePassword(forConnectionId: id)
    }

    public func updateLastConnected(id: Int64, timestamp: Int64) {
        lock.lock()
        if let idx = connections.firstIndex(where: { $0.id == id }) {
            connections[idx].lastConnected = timestamp
            persistLocked()
        }
        lock.unlock()
    }

    public func toggleFavorite(id: Int64) {
        lock.lock()
        if let idx = connections.firstIndex(where: { $0.id == id }) {
            connections[idx].isFavorite.toggle()
            persistLocked()
        }
        lock.unlock()
    }

    private func protectCredential(_ connection: RemoteConnection) -> RemoteConnection {
        var copy = connection
        if !copy.password.isEmpty && !credentialCipher.isEncrypted(copy.password) {
            if let encrypted = try? credentialCipher.encrypt(copy.password) {
                copy.password = encrypted
            }
        }
        return copy
    }

    private func revealCredential(_ connection: RemoteConnection) -> RemoteConnection {
        var copy = connection
        if let stored = passwordStore.loadPassword(forConnectionId: copy.id), !stored.isEmpty {
            copy.password = stored
            return copy
        }
        if !copy.password.isEmpty && credentialCipher.isEncrypted(copy.password) {
            copy.password = (try? credentialCipher.decrypt(copy.password)) ?? ""
        }
        return copy
    }

    private func load() {
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([RemoteConnection].self, from: data) else {
            connections = []
            return
        }
        connections = decoded
    }

    private func persistLocked() {
        guard let data = try? JSONEncoder().encode(connections) else { return }
        try? FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: storageURL, options: .atomic)
    }
}

public final class BookmarkRepository: @unchecked Sendable {
    private let storageURL: URL
    private let lock = NSLock()
    private var bookmarks: [Bookmark] = []

    public init(storageURL: URL) {
        self.storageURL = storageURL
        load()
    }

    public func getAll() -> [Bookmark] {
        lock.lock()
        defer { lock.unlock() }
        return bookmarks.sorted { lhs, rhs in
            if lhs.lastUsedAt != rhs.lastUsedAt {
                return lhs.lastUsedAt > rhs.lastUsedAt
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    @discardableResult
    public func save(_ bookmark: Bookmark) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        if bookmark.id == 0 {
            let nextId = (bookmarks.map(\.id).max() ?? 0) + 1
            var copy = bookmark
            copy.id = nextId
            bookmarks.append(copy)
            persistLocked()
            return nextId
        } else {
            if let idx = bookmarks.firstIndex(where: { $0.id == bookmark.id }) {
                bookmarks[idx] = bookmark
            } else {
                bookmarks.append(bookmark)
            }
            persistLocked()
            return bookmark.id
        }
    }

    public func delete(_ bookmark: Bookmark) {
        lock.lock()
        bookmarks.removeAll { $0.id == bookmark.id }
        persistLocked()
        lock.unlock()
    }

    public func delete(id: Int64) {
        lock.lock()
        bookmarks.removeAll { $0.id == id }
        persistLocked()
        lock.unlock()
    }

    public func markUsed(id: Int64, timestamp: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
        lock.lock()
        if let idx = bookmarks.firstIndex(where: { $0.id == id }) {
            bookmarks[idx].lastUsedAt = timestamp
            persistLocked()
        }
        lock.unlock()
    }

    private func load() {
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([Bookmark].self, from: data) else {
            bookmarks = []
            return
        }
        bookmarks = decoded
    }

    private func persistLocked() {
        guard let data = try? JSONEncoder().encode(bookmarks) else { return }
        try? FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: storageURL, options: .atomic)
    }
}

public final class KnownHostsRepository: @unchecked Sendable {
    private let storageURL: URL
    private let lock = NSLock()
    private var store: SftpKnownHostsStore

    public init(storageURL: URL) {
        self.storageURL = storageURL
        if let data = try? Data(contentsOf: storageURL),
           let keys = try? JSONDecoder().decode([SftpKnownHostKey].self, from: data) {
            self.store = SftpKnownHostsStore(keys: keys)
        } else {
            self.store = SftpKnownHostsStore()
        }
    }

    public func snapshot() -> SftpKnownHostsStore {
        lock.lock()
        defer { lock.unlock() }
        return store
    }

    public func verify(host: String, port: Int, algorithm: String, fingerprint: String, publicKeyBase64: String) -> SftpHostKeyMatchResult {
        lock.lock()
        defer { lock.unlock() }
        return store.verify(host: host, port: port, algorithm: algorithm, fingerprint: fingerprint, publicKeyBase64: publicKeyBase64)
    }

    public func trust(host: String, port: Int, algorithm: String, fingerprint: String, publicKeyBase64: String) {
        lock.lock()
        store.trust(SftpKnownHostKey(host: host, port: port, algorithm: algorithm, fingerprint: fingerprint, publicKeyBase64: publicKeyBase64))
        let keys = store.allKeys
        lock.unlock()
        persist(keys)
    }

    public func remove(host: String, port: Int, algorithm: String) {
        lock.lock()
        store.remove(host: host, port: port, algorithm: algorithm)
        let keys = store.allKeys
        lock.unlock()
        persist(keys)
    }

    private func persist(_ keys: [SftpKnownHostKey]) {
        guard let data = try? JSONEncoder().encode(keys) else { return }
        try? FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: storageURL, options: .atomic)
    }
}
