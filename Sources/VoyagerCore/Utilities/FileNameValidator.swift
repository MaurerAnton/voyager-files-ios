// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public enum FileNameValidationResult: Equatable, Sendable {
    case valid(String)
    case invalid(message: String)

    public var validName: String? {
        if case .valid(let name) = self { return name }
        return nil
    }
}

public enum FileNameValidator {
    public static func validate(_ name: String) -> FileNameValidationResult {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .invalid(message: "Name is required")
        }
        if trimmed == "." || trimmed == ".." {
            return .invalid(message: "Choose a different name")
        }
        if trimmed.contains("/") {
            return .invalid(message: "Name cannot contain '/'")
        }
        if trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return .invalid(message: "Name cannot contain control characters")
        }
        return .valid(trimmed)
    }
}

public enum FileSizeFormatter {
    public static func format(_ size: Int64) -> String {
        if size <= 0 { return "0 B" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        let value = Double(size)
        let digitGroups = min(units.count - 1, max(0, Int(log10(value) / log10(1024.0))))
        let scaled = value / pow(1024.0, Double(digitGroups))
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = scaled < 10 && digitGroups > 0 ? 1 : 0
        formatter.maximumFractionDigits = 1
        let formatted = formatter.string(from: NSNumber(value: scaled)) ?? String(format: "%.1f", scaled)
        return "\(formatted) \(units[digitGroups])"
    }
}

public enum ShareIntentKind: String, Equatable, Sendable {
    case single = "SINGLE"
    case multiple = "MULTIPLE"
}

public struct ShareIntentPlan: Equatable, Sendable {
    public let kind: ShareIntentKind
    public let mimeType: String

    public static func forFiles(_ files: [FileItem]) -> ShareIntentPlan? {
        guard !files.isEmpty else { return nil }
        let shareableSources: Set<FileSource> = [.local, .saf]
        if files.contains(where: { $0.isDirectory || !shareableSources.contains($0.source) }) {
            return nil
        }
        let mimeTypes = Array(Set(files.map(\.mimeType))).sorted()
        let topLevelTypes = Array(Set(mimeTypes.compactMap { $0.split(separator: "/").first.map(String.init) })).sorted()
        let mimeType: String
        if mimeTypes.count == 1 {
            mimeType = mimeTypes[0]
        } else if topLevelTypes.count == 1 {
            mimeType = "\(topLevelTypes[0])/*"
        } else {
            mimeType = "*/*"
        }
        return ShareIntentPlan(
            kind: files.count == 1 ? .single : .multiple,
            mimeType: mimeType
        )
    }
}

public enum PathUtilities {
    public static func normalize(_ path: String) -> String {
        var normalized = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.isEmpty { return "/" }
        let components = normalized.split(separator: "/").filter { !$0.isEmpty && $0 != "." }
        var stack: [String] = []
        for component in components {
            if component == ".." {
                if !stack.isEmpty { stack.removeLast() }
            } else {
                stack.append(String(component))
            }
        }
        return "/" + stack.joined(separator: "/")
    }

    public static func parent(of path: String) -> String {
        let norm = normalize(path)
        if norm == "/" { return "/" }
        let components = norm.split(separator: "/")
        if components.count <= 1 { return "/" }
        return "/" + components.dropLast().joined(separator: "/")
    }

    public static func fileName(of path: String) -> String {
        let norm = normalize(path)
        if norm == "/" { return "/" }
        return norm.split(separator: "/").last.map(String.init) ?? "/"
    }

    public static func join(_ directory: String, _ name: String) -> String {
        let trimmedName = name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if directory == "/" { return "/\(trimmedName)" }
        let base = directory.hasSuffix("/") ? String(directory.dropLast()) : directory
        return "\(base)/\(trimmedName)"
    }

    public static func isDescendant(_ candidate: String, of ancestor: String) -> Bool {
        let normCandidate = normalize(candidate)
        let normAncestor = normalize(ancestor)
        if normAncestor == "/" { return normCandidate != "/" }
        return normCandidate.hasPrefix(normAncestor + "/")
    }

    public static func breadcrumbs(for path: String) -> [(title: String, path: String)] {
        let norm = normalize(path)
        if norm == "/" { return [("/", "/")] }
        let parts = norm.split(separator: "/").map(String.init)
        var result: [(String, String)] = [("/", "/")]
        var accumulated = ""
        for part in parts {
            accumulated += "/\(part)"
            result.append((part, accumulated))
        }
        return result
    }

    public static func destinationPath(for name: String, in destinationDirectory: String) -> String {
        let dir = normalize(destinationDirectory)
        return join(dir, name)
    }

    public static func uniqueDestinationURL(for fileName: String, in directory: URL) -> URL {
        let baseURL = directory.appendingPathComponent(fileName)
        if !FileManager.default.fileExists(atPath: baseURL.path) {
            return baseURL
        }
        let nsName = fileName as NSString
        let ext = nsName.pathExtension
        let stem = nsName.deletingPathExtension
        var counter = 1
        while counter < 10_000 {
            let candidateName = ext.isEmpty ? "\(stem) (\(counter))" : "\(stem) (\(counter)).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            counter += 1
        }
        return directory.appendingPathComponent("\(stem)-\(UUID().uuidString).\(ext)")
    }
}

public enum ArchiveNameValidator {
    public static func validate(_ rawName: String, format: ArchiveFormat) -> FileNameValidationResult {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .invalid(message: "Archive name is required")
        }
        let candidate = ensureExtension(trimmed, format: format)
        return FileNameValidator.validate(candidate)
    }

    public static func ensureExtension(_ name: String, format: ArchiveFormat) -> String {
        let lower = name.lowercased()
        let expected = format.defaultExtension
        if format == .tarGzip && lower.hasSuffix(".tar.gz") { return name }
        if format == .tarBzip2 && lower.hasSuffix(".tar.bz2") { return name }
        if format == .tarXz && lower.hasSuffix(".tar.xz") { return name }
        if format == .tarLz4 && lower.hasSuffix(".tar.lz4") { return name }
        if format == .tarZstd && lower.hasSuffix(".tar.zst") { return name }
        if lower.hasSuffix("." + expected) { return name }
        return "\(name).\(expected)"
    }
}

public enum ConnectionFormValidator {
    public static func validate(
        name: String,
        host: String,
        portText: String,
        username: String,
        shareName: String,
        connectionProtocol: ConnectionProtocol
    ) -> [String] {
        var errors: [String] = []
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errors.append("Connection name is required")
        }
        if host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errors.append("Server host is required")
        }
        guard let port = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...65535).contains(port) else {
            errors.append("Port must be between 1 and 65535")
            return errors
        }
        if connectionProtocol == .smb {
            if shareName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errors.append("SMB share name is required")
            }
            if username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errors.append("SMB username is required")
            }
        }
        return errors
    }
}
