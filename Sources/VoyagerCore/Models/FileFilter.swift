// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public enum FileTypeFilter: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case all = "ALL"
    case folders = "FOLDERS"
    case images = "IMAGES"
    case videos = "VIDEOS"
    case audio = "AUDIO"
    case documents = "DOCUMENTS"
    case archives = "ARCHIVES"
    case apps = "APPS"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: return "All"
        case .folders: return "Folders"
        case .images: return "Images"
        case .videos: return "Videos"
        case .audio: return "Audio"
        case .documents: return "Documents"
        case .archives: return "Archives"
        case .apps: return "Apps"
        }
    }

    public func matches(_ file: FileItem) -> Bool {
        switch self {
        case .all:
            return true
        case .folders:
            return file.isDirectory
        case .images:
            return !file.isDirectory && file.isImage
        case .videos:
            return !file.isDirectory && file.isVideo
        case .audio:
            return !file.isDirectory && file.isAudio
        case .documents:
            return !file.isDirectory && (file.isText || FileMimeTypes.documentExtensions.contains(file.extensionName))
        case .archives:
            return !file.isDirectory && file.isArchive
        case .apps:
            return !file.isDirectory && file.isApk
        }
    }
}
