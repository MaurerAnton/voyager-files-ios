// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public enum UiText: Equatable, Hashable, Sendable {
    case resource(key: String, args: [String])
    case plural(key: String, quantity: Int, args: [String])
    case dynamic(String)

    public static func resource(_ key: String) -> UiText {
        .resource(key: key, args: [])
    }

    public static func resource(_ key: String, args: [String]) -> UiText {
        .resource(key: key, args: args)
    }

    public static func plural(_ key: String, quantity: Int) -> UiText {
        .plural(key: key, quantity: quantity, args: [])
    }

    public static func plural(_ key: String, quantity: Int, args: [String]) -> UiText {
        .plural(key: key, quantity: quantity, args: args)
    }

    public var resolved: String {
        switch self {
        case .resource(let key, let args):
            let template = UiText.catalog[key] ?? key
            return UiText.interpolate(template, args: args)
        case .plural(let key, let quantity, let args):
            let base = UiText.catalog[key] ?? key
            let template = quantity == 1 ? "\(base) (1 item)" : "\(base) (\(quantity) items)"
            return UiText.interpolate(template, args: args)
        case .dynamic(let value):
            return value
        }
    }

    private static func interpolate(_ template: String, args: [String]) -> String {
        var result = template
        for (index, arg) in args.enumerated() {
            result = result.replacingOccurrences(of: "%\(index + 1)$s", with: arg)
            result = result.replacingOccurrences(of: "\(index + 1)$s", with: arg)
        }
        return result
    }

    private static let catalog: [String: String] = [
        "protocol_sftp": "SFTP",
        "protocol_ftp": "FTP",
        "protocol_smb": "SMB",
        "protocol_webdav": "WebDAV",
        "recents_title": "Recent files",
        "analysis_title": "Manage storage",
        "home_storage": "Storage",
        "home_active_sessions": "Active sessions",
        "home_quick_access": "Quick access",
        "home_remote_connections": "Remote connections",
        "home_bookmarks": "Bookmarks",
        "home_folders": "Folders",
        "search_bar_top": "Top bar",
        "search_bar_compact": "Compact",
        "search_bar_bottom": "Bottom bar",
        "browser_sort_name": "Name",
        "browser_sort_size": "Size",
        "browser_sort_date": "Date",
        "browser_sort_type": "Type",
        "view_mode_list": "List",
        "view_mode_compact_list": "Compact list",
        "view_mode_grid": "Grid",
        "filter_all": "All",
        "filter_folders": "Folders",
        "filter_images": "Images",
        "filter_videos": "Videos",
        "filter_audio": "Audio",
        "filter_documents": "Documents",
        "filter_archives": "Archives",
        "filter_apps": "Apps",
        "storage_internal": "Internal storage",
        "storage_external_numbered": "External storage %1$s",
        "storage_unavailable": "Unavailable",
        "storage_read_only": "Read-only",
        "validation_name_required": "Name is required",
        "validation_name_different": "Choose a different name",
        "validation_name_no_slash": "Name cannot contain '/'",
        "validation_name_no_controls": "Name cannot contain control characters",
        "session_timeout_5_minutes": "5 minutes",
        "session_timeout_15_minutes": "15 minutes",
        "session_timeout_30_minutes": "30 minutes",
        "session_timeout_1_hour": "1 hour",
    ]
}
