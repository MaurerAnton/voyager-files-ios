// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public enum ConnectionProtocol: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case sftp = "SFTP"
    case ftp = "FTP"
    case smb = "SMB"
    case webdav = "WEBDAV"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sftp: return "SFTP"
        case .ftp: return "FTP"
        case .smb: return "SMB"
        case .webdav: return "WebDAV"
        }
    }

    public var defaultPort: Int {
        switch self {
        case .sftp: return 22
        case .ftp: return 21
        case .smb: return 445
        case .webdav: return 443
        }
    }

    public var defaultUseTls: Bool {
        self == .webdav
    }

    public var fileSource: FileSource {
        switch self {
        case .sftp: return .sftp
        case .ftp: return .ftp
        case .smb: return .smb
        case .webdav: return .webdav
        }
    }
}

public struct RemoteConnection: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: Int64
    public var name: String
    public var connectionProtocol: ConnectionProtocol
    public var host: String
    public var port: Int
    public var useTls: Bool
    public var username: String
    public var password: String
    public var privateKeyPath: String?
    public var remotePath: String
    public var shareName: String?
    public var domain: String?
    public var lastConnected: Int64
    public var isFavorite: Bool

    public init(
        id: Int64 = 0,
        name: String,
        connectionProtocol: ConnectionProtocol,
        host: String,
        port: Int? = nil,
        useTls: Bool? = nil,
        username: String = "",
        password: String = "",
        privateKeyPath: String? = nil,
        remotePath: String = "/",
        shareName: String? = nil,
        domain: String? = nil,
        lastConnected: Int64 = 0,
        isFavorite: Bool = false
    ) {
        self.id = id
        self.name = name
        self.connectionProtocol = connectionProtocol
        self.host = host
        let resolvedPort = port ?? connectionProtocol.defaultPort
        self.port = resolvedPort
        self.useTls = useTls ?? (resolvedPort == 443 || connectionProtocol.defaultUseTls)
        self.username = username
        self.password = password
        self.privateKeyPath = privateKeyPath
        self.remotePath = remotePath
        self.shareName = shareName
        self.domain = domain
        self.lastConnected = lastConnected
        self.isFavorite = isFavorite
    }

    public var fileSource: FileSource {
        connectionProtocol.fileSource
    }

    public var displaySummary: String {
        "\(connectionProtocol.displayName) · \(username.isEmpty ? "anonymous" : username)@\(host):\(port)"
    }
}

public struct SftpKnownHostKey: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: String { hostKeyId }
    public var host: String
    public var port: Int
    public var algorithm: String
    public var fingerprint: String
    public var publicKeyBase64: String
    public var firstSeenAt: Int64

    public init(
        host: String,
        port: Int,
        algorithm: String,
        fingerprint: String,
        publicKeyBase64: String,
        firstSeenAt: Int64 = Int64(Date().timeIntervalSince1970)
    ) {
        self.host = host
        self.port = port
        self.algorithm = algorithm
        self.fingerprint = fingerprint
        self.publicKeyBase64 = publicKeyBase64
        self.firstSeenAt = firstSeenAt
    }

    public var hostKeyId: String {
        "\(host.lowercased()):\(port):\(algorithm)"
    }
}

public enum SftpHostKeyMatchResult: Equatable, Sendable {
    case trusted
    case unknown(host: String, port: Int, algorithm: String, fingerprint: String)
    case mismatch(host: String, port: Int, algorithm: String, expectedFingerprint: String, actualFingerprint: String)
}

public struct SftpKnownHostsStore: Equatable, Sendable {
    public private(set) var keys: [String: SftpKnownHostKey]

    public init(keys: [SftpKnownHostKey] = []) {
        var map: [String: SftpKnownHostKey] = [:]
        for key in keys {
            map[key.hostKeyId] = key
        }
        self.keys = map
    }

    public mutating func trust(_ key: SftpKnownHostKey) {
        keys[key.hostKeyId] = key
    }

    public mutating func remove(host: String, port: Int, algorithm: String) {
        let id = "\(host.lowercased()):\(port):\(algorithm)"
        keys.removeValue(forKey: id)
    }

    public func verify(
        host: String,
        port: Int,
        algorithm: String,
        fingerprint: String,
        publicKeyBase64: String
    ) -> SftpHostKeyMatchResult {
        let normalizedHost = host.lowercased()
        let id = "\(normalizedHost):\(port):\(algorithm)"
        if let existing = keys[id] {
            if existing.fingerprint == fingerprint {
                return .trusted
            }
            return .mismatch(
                host: normalizedHost,
                port: port,
                algorithm: algorithm,
                expectedFingerprint: existing.fingerprint,
                actualFingerprint: fingerprint
            )
        }
        return .unknown(host: normalizedHost, port: port, algorithm: algorithm, fingerprint: fingerprint)
    }

    public var allKeys: [SftpKnownHostKey] {
        Array(keys.values).sorted { lhs, rhs in
            if lhs.host != rhs.host { return lhs.host < rhs.host }
            if lhs.port != rhs.port { return lhs.port < rhs.port }
            return lhs.algorithm < rhs.algorithm
        }
    }
}
