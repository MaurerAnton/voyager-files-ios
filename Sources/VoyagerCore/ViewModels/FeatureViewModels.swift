// SPDX-License-Identifier: GPL-3.0-only

import Combine
import Foundation

@MainActor
public final class StorageAnalysisViewModel: ObservableObject {
    @Published public var isScanning: Bool = false
    @Published public var analysis: StorageAnalysis = StorageAnalysis()
    @Published public var largestDirectories: [FileItem] = []
    @Published public var selectedReview: StorageReview?
    @Published public var errorMessage: String?
    @Published public var scannedRoot: URL?

    public init() {}

    public func scan(root: URL, showHidden: Bool = false) async {
        isScanning = true
        errorMessage = nil
        scannedRoot = root
        selectedReview = nil
        let entries = await Task.detached(priority: .userInitiated) {
            StorageCategoryIndex.indexFiles(in: root, showHidden: showHidden)
        }.value
        let summary = StorageAnalyzer.summarize(entries: entries)
        var mutableSummary = summary
        let largest = mutableSummary.computeLargestDirectories()
        self.analysis = mutableSummary
        self.largestDirectories = largest
        self.isScanning = false
    }

    public func selectReview(_ review: StorageReview?) {
        selectedReview = review
    }

    public func filesForSelectedReview() -> [FileItem] {
        guard let selectedReview else { return analysis.files }
        return analysis.reviews[selectedReview] ?? []
    }
}

@MainActor
public final class StorageSearchViewModel: ObservableObject {
    @Published public var query: String = ""
    @Published public var fileTypeFilter: FileTypeFilter = .all
    @Published public var sortBy: SortBy = .name
    @Published public var sortOrder: SortOrder = .ascending
    @Published public var results: [SearchResultItem] = []
    @Published public var isSearching: Bool = false
    @Published public var hasSearched: Bool = false

    public init() {}

    public func search(roots: [URL], showHidden: Bool = false) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            results = []
            hasSearched = false
            return
        }
        isSearching = true
        let filter = fileTypeFilter
        let by = sortBy
        let order = sortOrder
        let found = await Task.detached(priority: .userInitiated) {
            SharedStorageSearch.search(
                roots: roots,
                query: trimmed,
                showHidden: showHidden,
                fileTypeFilter: filter,
                sortBy: by,
                sortOrder: order
            )
        }.value
        self.results = found
        self.isSearching = false
        self.hasSearched = true
    }

    public func clear() {
        query = ""
        results = []
        hasSearched = false
    }
}

@MainActor
public final class RecentFilesViewModel: ObservableObject {
    @Published public var allFiles: [FileItem] = []
    @Published public var query: String = ""
    @Published public var selectedPeriod: RecentPeriod?
    @Published public var isLoading: Bool = false
    private let loader = RecentFilesLoader()

    public init() {}

    public func load(roots: [URL], showHidden: Bool = false) async {
        isLoading = true
        let loaded = await loader.loadRecentFiles(roots: roots, showHidden: showHidden)
        self.allFiles = loaded
        self.isLoading = false
    }

    public var filteredFiles: [FileItem] {
        RecentFileDateGrouping.filter(files: allFiles, query: query, folder: nil)
    }

    public var groupedFiles: [(period: RecentPeriod, files: [FileItem])] {
        let base = filteredFiles
        let groups = RecentFileDateGrouping.group(files: base)
        if let selectedPeriod {
            return groups.filter { $0.period == selectedPeriod }
        }
        return groups
    }
}

@MainActor
public final class StorageCategoryViewModel: ObservableObject {
    @Published public var filter: FileTypeFilter
    @Published public var sort: CategorySort
    @Published public var items: [FileItem] = []
    @Published public var currentPath: String = "/"
    @Published public var isLoading: Bool = false
    private let provider: FileProvider
    private var rootFiles: [FileItem] = []

    public init(
        filter: FileTypeFilter,
        sort: CategorySort = CategorySort(),
        provider: FileProvider = LocalFileProvider()
    ) {
        self.filter = filter
        self.sort = sort
        self.provider = provider
    }

    public func load(rootURL: URL, showHidden: Bool = false) async {
        isLoading = true
        currentPath = rootURL.path
        let indexed = await Task.detached(priority: .userInitiated) {
            StorageCategoryIndex.indexFiles(in: rootURL, showHidden: showHidden)
        }.value
        apply(filter: filter, files: indexed)
        isLoading = false
    }

    public func loadDirectory(_ path: String) async {
        isLoading = true
        currentPath = path
        do {
            let listed = try await provider.listFiles(path: path)
            apply(filter: filter, files: listed)
        } catch {
            items = []
        }
        isLoading = false
    }

    public func setFilter(_ newFilter: FileTypeFilter) {
        filter = newFilter
        apply(filter: newFilter, files: rootFiles)
    }

    public func setSort(_ newSort: CategorySort) {
        sort = newSort
        items = newSort.applyTo(items)
    }

    private func apply(filter: FileTypeFilter, files: [FileItem]) {
        rootFiles = files
        if currentPath != "/" && !files.isEmpty {
            items = sort.applyTo(files.filter { filter.matches($0) })
        } else {
            items = sort.applyTo(files.filter { filter.matches($0) })
        }
    }
}

@MainActor
public final class DuplicateViewModel: ObservableObject {
    @Published public var scan: DuplicateScan?
    @Published public var isScanning: Bool = false
    @Published public var progress: DuplicateScanProgress?
    @Published public var selectedPaths: Set<String> = []
    @Published public var errorMessage: String?
    @Published public var statusMessage: String?
    @Published public var excludedKeywords: Set<String> = DuplicateScanner.defaultExcludedDirectoryKeywords

    private let scanner: DuplicateScanner
    private let cancellation = TransferCancellation()

    public init(scanner: DuplicateScanner = DuplicateScanner()) {
        self.scanner = scanner
    }

    public func startScan(root: URL) async {
        isScanning = true
        errorMessage = nil
        statusMessage = nil
        selectedPaths = []
        do {
            let result = try await scanner.scan(
                root: root,
                excludedDirectoryKeywords: excludedKeywords,
                cancellation: cancellation,
                onProgress: { [weak self] p in
                    Task { @MainActor in self?.progress = p }
                }
            )
            self.scan = result
        } catch {
            errorMessage = error.localizedDescription
        }
        isScanning = false
    }

    public func toggleSelection(_ path: String) {
        if selectedPaths.contains(path) {
            selectedPaths.remove(path)
        } else {
            selectedPaths.insert(path)
        }
    }

    public func removeSelectedDuplicates() async {
        guard let groups = scan?.groups else { return }
        let selected = selectedPaths
        do {
            let result = try await DuplicateRemoval.removeVerified(
                groups: groups,
                selected: selected,
                scanner: scanner,
                cancellation: cancellation,
                remove: { path in
                    try FileManager.default.removeItem(atPath: path)
                }
            )
            var remainingGroups: [DuplicateGroup] = []
            for group in groups {
                let kept = group.files.filter { !result.removed.contains($0.path) }
                if kept.count > 1 {
                    remainingGroups.append(DuplicateGroup(hash: group.hash, files: kept))
                }
            }
            scan = DuplicateScan(
                groups: remainingGroups,
                filesExamined: scan?.filesExamined ?? 0,
                unreadable: scan?.unreadable ?? 0,
                missing: scan?.missing ?? 0,
                changed: scan?.changed ?? 0,
                linksSkipped: scan?.linksSkipped ?? 0,
                excludedDirectories: scan?.excludedDirectories ?? 0,
                limited: scan?.limited ?? false
            )
            selectedPaths.subtract(result.removed)
            if result.failures.isEmpty {
                statusMessage = "Removed \(result.removed.count) duplicate files"
            } else {
                statusMessage = "Removed \(result.removed.count), \(result.failures.count) failed"
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

@MainActor
public final class HomeLayoutState: ObservableObject {
    @Published public var layout: HomeLayout
    private let preferences: PreferencesManager

    public init(preferences: PreferencesManager) {
        self.preferences = preferences
        self.layout = preferences.homeLayout()
    }

    public func setSectionVisible(_ section: HomeSection, visible: Bool) {
        layout = layout.withVisibility(section: section, visible: visible)
        preferences.setHomeLayout(layout)
    }

    public func moveSection(_ section: HomeSection, offset: Int) {
        layout = layout.move(section: section, offset: offset)
        preferences.setHomeLayout(layout)
    }

    public func reset() {
        layout = .defaultLayout
        preferences.setHomeLayout(layout)
    }
}
