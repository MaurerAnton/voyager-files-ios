// SPDX-License-Identifier: GPL-3.0-only

import CryptoKit
import Foundation
import Security

public protocol CredentialCipher: Sendable {
    func isEncrypted(_ value: String) -> Bool
    func encrypt(_ plaintext: String) throws -> String
    func decrypt(_ value: String) throws -> String
}

public final class KeychainCredentialCipher: CredentialCipher, @unchecked Sendable {
    public static let formatPrefix = "voyager:v1:"
    private static let keyTag = "com.maureranton.voyagerfiles.credentials.key.v1".data(using: .utf8)!
    private let service: String
    private let account: String
    private let lock = NSLock()
    private var cachedKey: SymmetricKey?

    public init(service: String = "com.maureranton.voyagerfiles", account: String = "remote_credentials_master_key") {
        self.service = service
        self.account = account
    }

    public func isEncrypted(_ value: String) -> Bool {
        value.hasPrefix(Self.formatPrefix)
    }

    public func encrypt(_ plaintext: String) throws -> String {
        if plaintext.isEmpty { return "" }
        let key = try loadOrCreateKey()
        let nonce = AES.GCM.Nonce()
        let sealed = try AES.GCM.seal(Data(plaintext.utf8), using: key, nonce: nonce)
        let noncePart = Data(nonce).base64EncodedString()
        let combinedPart = (sealed.ciphertext + sealed.tag).base64EncodedString()
        return "\(Self.formatPrefix)\(noncePart):\(combinedPart)"
    }

    public func decrypt(_ value: String) throws -> String {
        if value.isEmpty || !isEncrypted(value) { return value }
        let stripped = String(value.dropFirst(Self.formatPrefix.count))
        let parts = stripped.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
              let nonceData = Data(base64Encoded: parts[0]),
              let combinedData = Data(base64Encoded: parts[1]),
              combinedData.count >= 16 else {
            throw FileProviderError.protocolError("Invalid encrypted credential")
        }
        let key = try loadOrCreateKey()
        let nonce = try AES.GCM.Nonce(data: nonceData)
        let ciphertext = combinedData.prefix(combinedData.count - 16)
        let tag = combinedData.suffix(16)
        let sealedBox = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
        let plain = try AES.GCM.open(sealedBox, using: key)
        return String(decoding: plain, as: UTF8.self)
    }

    private func loadOrCreateKey() throws -> SymmetricKey {
        lock.lock()
        defer { lock.unlock() }
        if let cachedKey { return cachedKey }

        if let existingData = readKeychainData() {
            let key = SymmetricKey(data: existingData)
            cachedKey = key
            return key
        }

        let key = SymmetricKey(size: .bits256)
        let raw = key.withUnsafeBytes { Data($0) }
        try saveKeychainData(raw)
        cachedKey = key
        return key
    }

    private func keychainQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private func readKeychainData() -> Data? {
        var query = keychainQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else { return nil }
        return item as? Data
    }

    private func saveKeychainData(_ data: Data) throws {
        var query = keychainQuery()
        SecItemDelete(query as CFDictionary)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw FileProviderError.ioError("Keychain error \(status)")
        }
    }
}

public final class InMemoryCredentialCipher: CredentialCipher, @unchecked Sendable {
    private let key: SymmetricKey
    public static let prefix = "voyager:v1:"

    public init(seed: String = "voyager-in-memory-credential-key-seed") {
        let hash = SHA256.hash(data: Data(seed.utf8))
        self.key = SymmetricKey(data: Data(hash))
    }

    public func isEncrypted(_ value: String) -> Bool {
        value.hasPrefix(Self.prefix)
    }

    public func encrypt(_ plaintext: String) throws -> String {
        if plaintext.isEmpty { return "" }
        let nonce = AES.GCM.Nonce()
        let sealed = try AES.GCM.seal(Data(plaintext.utf8), using: key, nonce: nonce)
        let combined = sealed.ciphertext + sealed.tag
        return "\(Self.prefix)\(Data(nonce).base64EncodedString()):\(combined.base64EncodedString())"
    }

    public func decrypt(_ value: String) throws -> String {
        if value.isEmpty || !isEncrypted(value) { return value }
        let stripped = String(value.dropFirst(Self.prefix.count))
        let parts = stripped.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2,
              let nonceData = Data(base64Encoded: parts[0]),
              let combined = Data(base64Encoded: parts[1]),
              combined.count >= 16 else {
            throw FileProviderError.protocolError("Invalid encrypted credential")
        }
        let ciphertext = combined.prefix(combined.count - 16)
        let tag = combined.suffix(16)
        let nonce = try AES.GCM.Nonce(data: nonceData)
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
        let plain = try AES.GCM.open(box, using: key)
        return String(decoding: plain, as: UTF8.self)
    }
}

public struct StoredPasswordRecord: Identifiable, Equatable, Codable, Sendable {
    public var id: Int64
    public var encryptedPassword: String

    public init(id: Int64, encryptedPassword: String) {
        self.id = id
        self.encryptedPassword = encryptedPassword
    }
}

public final class KeychainPasswordStore: @unchecked Sendable {
    private let service: String
    private let fallbackStoreURL: URL
    private let lock = NSLock()
    private var cache: [Int64: String] = [:]

    public init(service: String = "com.maureranton.voyagerfiles.connection-passwords", fallbackStoreURL: URL? = nil) {
        self.service = service
        self.fallbackStoreURL = fallbackStoreURL ?? FileManager.default.temporaryDirectory.appendingPathComponent("voyager-passwords.json")
        loadCache()
    }

    public func storePassword(_ password: String, forConnectionId id: Int64) {
        lock.lock()
        cache[id] = password
        lock.unlock()
        saveToKeychain(password: password, connectionId: id)
    }

    public func loadPassword(forConnectionId id: Int64) -> String? {
        lock.lock()
        if let cached = cache[id] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        if let fromKeychain = readFromKeychain(connectionId: id) {
            lock.lock()
            cache[id] = fromKeychain
            lock.unlock()
            return fromKeychain
        }
        return nil
    }

    public func deletePassword(forConnectionId id: Int64) {
        lock.lock()
        cache.removeValue(forKey: id)
        lock.unlock()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "conn-\(id)",
        ]
        SecItemDelete(query as CFDictionary)
        persistFallbackCache()
    }

    private func accountKey(for id: Int64) -> String {
        "conn-\(id)"
    }

    private func saveToKeychain(password: String, connectionId id: Int64) {
        let account = accountKey(for: id)
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(baseQuery as CFDictionary)
        if password.isEmpty { return }
        var addQuery = baseQuery
        addQuery[kSecValueData as String] = Data(password.utf8)
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status != errSecSuccess {
            persistFallbackCache()
        }
    }

    private func readFromKeychain(connectionId id: Int64) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountKey(for: id),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func loadCache() {
        guard let data = try? Data(contentsOf: fallbackStoreURL),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return
        }
        var map: [Int64: String] = [:]
        for (key, value) in decoded {
            if key.hasPrefix("conn-"), let id = Int64(key.dropFirst(5)) {
                map[id] = value
            }
        }
        cache = map
    }

    private func persistFallbackCache() {
        lock.lock()
        var encoded: [String: String] = [:]
        for (id, pwd) in cache {
            encoded[accountKey(for: id)] = pwd
        }
        lock.unlock()
        if let data = try? JSONEncoder().encode(encoded) {
            try? data.write(to: fallbackStoreURL, options: .atomic)
        }
    }
}
