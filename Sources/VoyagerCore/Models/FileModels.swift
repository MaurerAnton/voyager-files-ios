// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import UniformTypeIdentifiers

public enum FileSource: String, Codable, CaseIterable, Sendable, Hashable {
    case local = "LOCAL"
    case root = "ROOT"
    case shizuku = "SHIZUKU"
    case saf = "SAF"
    case sftp = "SFTP"
    case ftp = "FTP"
    case smb = "SMB"
    case webdav = "WEBDAV"

    public var isNetwork: Bool {
        switch self {
        case .sftp, .ftp, .smb, .webdav:
            return true
        case .local, .root, .shizuku, .saf:
            return false
        }
    }

    public var displayName: String {
        switch self {
        case .local: return "Local Storage"
        case .root: return "Root"
        case .shizuku: return "Shizuku"
        case .saf: return "Document Tree"
        case .sftp: return "SFTP"
        case .ftp: return "FTP"
        case .smb: return "SMB"
        case .webdav: return "WebDAV"
        }
    }
}

public struct LocalFileIdentity: Equatable, Hashable, Codable, Sendable {
    public let modifiedTimestamp: TimeInterval
    public let fileSize: Int64
    public let fileKey: String?

    public init(modifiedTimestamp: TimeInterval, fileSize: Int64, fileKey: String? = nil) {
        self.modifiedTimestamp = modifiedTimestamp
        self.fileSize = fileSize
        self.fileKey = fileKey
    }
}

public struct FileItem: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let isDirectory: Bool
    public let size: Int64
    public let lastModified: Date
    public let isHidden: Bool
    public let permissions: String?
    public let owner: String?
    public let source: FileSource
    public let localIdentity: LocalFileIdentity?

    public init(
        name: String,
        path: String,
        isDirectory: Bool,
        size: Int64 = 0,
        lastModified: Date = Date(),
        isHidden: Bool = false,
        permissions: String? = nil,
        owner: String? = nil,
        source: FileSource = .local,
        localIdentity: LocalFileIdentity? = nil
    ) {
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.size = size
        self.lastModified = lastModified
        self.isHidden = isHidden
        self.permissions = permissions
        self.owner = owner
        self.source = source
        self.localIdentity = localIdentity
    }

    public var extensionName: String {
        guard !isDirectory else { return "" }
        guard let dotIndex = name.lastIndex(of: ".") else { return "" }
        if dotIndex == name.startIndex { return "" }
        return String(name[name.index(after: dotIndex)...]).lowercased()
    }

    public var mimeType: String {
        if isDirectory { return "inode/directory" }
        return FileMimeTypes.mimeType(forExtension: extensionName)
    }

    public var isImage: Bool {
        mimeType.hasPrefix("image/")
    }

    public var isVideo: Bool {
        mimeType.hasPrefix("video/")
    }

    public var isAudio: Bool {
        mimeType.hasPrefix("audio/")
    }

    public var isText: Bool {
        mimeType.hasPrefix("text/") || FileMimeTypes.textExtensions.contains(extensionName)
    }

    public var isArchive: Bool {
        FileMimeTypes.archiveExtensions.contains(extensionName)
    }

    public var isApk: Bool {
        extensionName == "apk"
    }

    public var isPdf: Bool {
        !isDirectory && extensionName == "pdf"
    }

    public var isOfficeDocument: Bool {
        !isDirectory && ["docx", "pptx", "xlsx"].contains(extensionName)
    }

    public var usesLocalImageThumbnail: Bool {
        source == .local && isImage
    }

    public var formattedSize: String {
        FileSizeFormatter.format(size)
    }
}

public enum FileMimeTypes {
    public static let textExtensions: Set<String> = [
        "txt", "json", "xml", "yaml", "yml", "toml", "ini", "cfg", "conf",
        "properties", "md", "rst", "log", "csv", "tsv", "sh", "bash",
        "zsh", "fish", "py", "kt", "java", "js", "ts", "html", "css",
        "sql", "gradle", "kts", "swift", "c", "h", "cpp", "rs", "go",
    ]

    public static let archiveExtensions: Set<String> = [
        "zip", "tar", "tgz", "gz", "tbz2", "bz2", "xz", "txz", "7z", "rar",
        "zst", "zstd", "tzst", "lz4",
    ]

    public static let documentExtensions: Set<String> = [
        "pdf", "doc", "docx", "odt", "rtf", "xls", "xlsx", "ods", "ppt", "pptx", "odp", "epub",
    ]

    public static let mimeTypeOverrides: [String: String] = [
        "apk": "application/vnd.android.package-archive",
        "avif": "image/avif",
        "heic": "image/heic",
        "heif": "image/heif",
        "jpg": "image/jpeg",
        "jpeg": "image/jpeg",
        "m4a": "audio/mp4",
        "mp3": "audio/mpeg",
        "mp4": "video/mp4",
        "png": "image/png",
        "webp": "image/webp",
        "gif": "image/gif",
        "pdf": "application/pdf",
        "zip": "application/zip",
        "tar": "application/x-tar",
        "gz": "application/gzip",
        "bz2": "application/x-bzip2",
        "xz": "application/x-xz",
        "7z": "application/x-7z-compressed",
        "rar": "application/vnd.rar",
        "zst": "application/zstd",
        "lz4": "application/x-lz4",
        "txt": "text/plain",
        "md": "text/markdown",
        "json": "application/json",
        "xml": "application/xml",
        "html": "text/html",
        "css": "text/css",
        "js": "text/javascript",
        "svg": "image/svg+xml",
        "doc": "application/msword",
        "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xls": "application/vnd.ms-excel",
        "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "ppt": "application/vnd.ms-powerpoint",
        "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        "epub": "application/epub+zip",
        "wav": "audio/wav",
        "flac": "audio/flac",
        "ogg": "audio/ogg",
        "mkv": "video/x-matroska",
        "mov": "video/quicktime",
        "webm": "video/webm",
    ]

    public static func mimeType(forExtension ext: String) -> String {
        let normalized = ext.lowercased()
        if let override = mimeTypeOverrides[normalized] {
            return override
        }
        if let utType = UTType(filenameExtension: normalized), let mime = utType.preferredMIMEType {
            return mime
        }
        return "application/octet-stream"
    }
}

public enum SortBy: String, Codable, CaseIterable, Sendable, Hashable {
    case name = "NAME"
    case size = "SIZE"
    case date = "DATE"
    case type = "TYPE"

    public var label: String {
        switch self {
        case .name: return "Name"
        case .size: return "Size"
        case .date: return "Date"
        case .type: return "Type"
        }
    }
}

public enum SortOrder: String, Codable, CaseIterable, Sendable, Hashable {
    case ascending = "ASCENDING"
    case descending = "DESCENDING"

    public var label: String {
        switch self {
        case .ascending: return "Ascending"
        case .descending: return "Descending"
        }
    }
}

public enum ViewMode: String, Codable, CaseIterable, Sendable, Hashable {
    case list = "LIST"
    case compact = "COMPACT"
    case grid = "GRID"

    public var label: String {
        switch self {
        case .list: return "List"
        case .compact: return "Compact list"
        case .grid: return "Grid"
        }
    }
}

public struct CategorySort: Equatable, Codable, Sendable {
    public var by: SortBy
    public var order: SortOrder

    public init(by: SortBy = .name, order: SortOrder = .ascending) {
        self.by = by
        self.order = order
    }

    public func applyTo(_ files: [FileItem]) -> [FileItem] {
        let directed: (FileItem, FileItem) -> Bool
        switch by {
        case .name:
            directed = { $0.name.localizedCaseInsensitiveCompare($1.name) == (order == .ascending ? .orderedAscending : .orderedDescending) }
        case .size:
            directed = { order == .ascending ? $0.size < $1.size : $0.size > $1.size }
        case .date:
            directed = { order == .ascending ? $0.lastModified < $1.lastModified : $0.lastModified > $1.lastModified }
        case .type:
            directed = { $0.extensionName.localizedCaseInsensitiveCompare($1.extensionName) == (order == .ascending ? .orderedAscending : .orderedDescending) }
        }
        return files.sorted { lhs, rhs in
            let lExt = lhs.extensionName.lowercased()
            let rExt = rhs.extensionName.lowercased()
            let lName = lhs.name.lowercased()
            let rName = rhs.name.lowercased()
            if by == .name {
                if lName != rName { return order == .ascending ? lName < rName : lName > rName }
                if lhs.name != rhs.name { return lhs.name < rhs.name }
                return lhs.path < rhs.path
            }
            if by == .size {
                if lhs.size != rhs.size { return order == .ascending ? lhs.size < rhs.size : lhs.size > rhs.size }
            } else if by == .date {
                if lhs.lastModified != rhs.lastModified {
                    return order == .ascending ? lhs.lastModified < rhs.lastModified : lhs.lastModified > rhs.lastModified
                }
            } else if by == .type {
                if lExt != rExt { return order == .ascending ? lExt < rExt : lExt > rExt }
            }
            if lName != rName { return lName < rName }
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            return lhs.path < rhs.path
        }
    }
}

public struct BrowseState: Equatable, Sendable {
    public var currentPath: String
    public var files: [FileItem]
    public var isLoading: Bool
    public var error: UiText?
    public var selectedFiles: Set<String>
    public var sortBy: SortBy
    public var sortOrder: SortOrder
    public var showHidden: Bool
    public var viewMode: ViewMode
    public var source: FileSource
    public var searchQuery: String
    public var fileTypeFilter: FileTypeFilter

    public init(
        currentPath: String = "/",
        files: [FileItem] = [],
        isLoading: Bool = false,
        error: UiText? = nil,
        selectedFiles: Set<String> = [],
        sortBy: SortBy = .name,
        sortOrder: SortOrder = .ascending,
        showHidden: Bool = false,
        viewMode: ViewMode = .list,
        source: FileSource = .local,
        searchQuery: String = "",
        fileTypeFilter: FileTypeFilter = .all
    ) {
        self.currentPath = currentPath
        self.files = files
        self.isLoading = isLoading
        self.error = error
        self.selectedFiles = selectedFiles
        self.sortBy = sortBy
        self.sortOrder = sortOrder
        self.showHidden = showHidden
        self.viewMode = viewMode
        self.source = source
        self.searchQuery = searchQuery
        self.fileTypeFilter = fileTypeFilter
    }

    public var visibleFiles: [FileItem] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return files.filter { file in
            (query.isEmpty || file.name.range(of: query, options: .caseInsensitive) != nil)
                && fileTypeFilter.matches(file)
        }
    }

    public var reconciledSelection: Set<String> {
        let visiblePaths = Set(visibleFiles.map(\.path))
        return selectedFiles.intersection(visiblePaths)
    }
}

public enum LocalFileVisibility {
    public static func targetName(for file: FileItem) -> String? {
        guard file.source == .local, !file.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let target: String
        if file.name.hasPrefix(".") {
            target = String(file.name.drop(while: { $0 == "." }))
        } else {
            target = "." + file.name
        }
        if target.isEmpty || target == "." || target == ".." || target.contains("/") {
            return nil
        }
        if target.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return nil
        }
        return target
    }
}
