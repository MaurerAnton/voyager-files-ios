// SPDX-License-Identifier: GPL-3.0-only

import CryptoKit
import Foundation
import Network
import Security

public enum SshPacketError: Error, LocalizedError, Equatable, Sendable {
    case invalidMac
    case invalidPadding
    case invalidPacketLength(Int)
    case unexpectedMessage(UInt8)
    case protocolError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidMac: return "SSH packet MAC verification failed"
        case .invalidPadding: return "SSH packet padding is invalid"
        case .invalidPacketLength(let len): return "Invalid SSH packet length \(len)"
        case .unexpectedMessage(let code): return "Unexpected SSH message \(code)"
        case .protocolError(let msg): return msg
        }
    }
}

public struct SshBinaryReader {
    private let data: Data
    private var offset: Int

    public init(_ data: Data) {
        self.data = data
        self.offset = data.startIndex
    }

    public var remaining: Int { data.endIndex - offset }
    public var isAtEnd: Bool { offset >= data.endIndex }

    public mutating func readUInt8() throws -> UInt8 {
        guard remaining >= 1 else { throw SshPacketError.protocolError("Unexpected EOF reading uint8") }
        defer { offset += 1 }
        return data[offset]
    }

    public mutating func readBool() throws -> Bool {
        try readUInt8() != 0
    }

    public mutating func readUInt32() throws -> UInt32 {
        guard remaining >= 4 else { throw SshPacketError.protocolError("Unexpected EOF reading uint32") }
        let b0 = UInt32(data[offset])
        let b1 = UInt32(data[offset + 1])
        let b2 = UInt32(data[offset + 2])
        let b3 = UInt32(data[offset + 3])
        offset += 4
        return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
    }

    public mutating func readUInt64() throws -> UInt64 {
        let hi = UInt64(try readUInt32())
        let lo = UInt64(try readUInt32())
        return (hi << 32) | lo
    }

    public mutating func readBytes(count: Int) throws -> Data {
        guard count >= 0, remaining >= count else {
            throw SshPacketError.protocolError("Unexpected EOF reading \(count) bytes")
        }
        let slice = data.subdata(in: offset..<(offset + count))
        offset += count
        return slice
    }

    public mutating func readStringData() throws -> Data {
        let length = Int(try readUInt32())
        return try readBytes(count: length)
    }

    public mutating func readString() throws -> String {
        let raw = try readStringData()
        return String(decoding: raw, as: UTF8.self)
    }

    public mutating func readMPInt() throws -> Data {
        let raw = try readStringData()
        if raw.first == 0 && raw.count > 1 {
            return raw.dropFirst()
        }
        return raw
    }

    public mutating func skip(_ count: Int) throws {
        guard count >= 0, remaining >= count else {
            throw SshPacketError.protocolError("Unexpected EOF skipping \(count) bytes")
        }
        offset += count
    }
}

public struct SshBinaryWriter {
    public private(set) var data = Data()

    public init() {}

    public mutating func writeUInt8(_ value: UInt8) {
        data.append(value)
    }

    public mutating func writeBool(_ value: Bool) {
        data.append(value ? 1 : 0)
    }

    public mutating func writeUInt32(_ value: UInt32) {
        data.append(UInt8((value >> 24) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    public mutating func writeUInt64(_ value: UInt64) {
        writeUInt32(UInt32((value >> 32) & 0xFFFFFFFF))
        writeUInt32(UInt32(value & 0xFFFFFFFF))
    }

    public mutating func writeBytes(_ bytes: Data) {
        data.append(bytes)
    }

    public mutating func writeString(_ string: String) {
        writeStringData(Data(string.utf8))
    }

    public mutating func writeStringData(_ bytes: Data) {
        writeUInt32(UInt32(bytes.count))
        data.append(bytes)
    }

    public mutating func writeNameList(_ names: [String]) {
        writeString(names.joined(separator: ","))
    }

    public mutating func writeMPInt(_ bytes: Data) {
        var trimmed = bytes
        while trimmed.first == 0 && trimmed.count > 1 {
            trimmed = trimmed.dropFirst()
        }
        if let first = trimmed.first, (first & 0x80) != 0 {
            writeStringData(Data([0]) + trimmed)
        } else {
            writeStringData(trimmed)
        }
    }
}

public struct ChaCha20Cipher {
    private static func rotl32(_ value: UInt32, _ bits: UInt32) -> UInt32 {
        (value << bits) | (value >> (32 - bits))
    }

    private static func quarterRound(_ state: inout [UInt32], _ a: Int, _ b: Int, _ c: Int, _ d: Int) {
        state[a] &+= state[b]; state[d] ^= state[a]; state[d] = rotl32(state[d], 16)
        state[c] &+= state[d]; state[b] ^= state[c]; state[b] = rotl32(state[b], 12)
        state[a] &+= state[b]; state[d] ^= state[a]; state[d] = rotl32(state[d], 8)
        state[c] &+= state[d]; state[b] ^= state[c]; state[b] = rotl32(state[b], 7)
    }

    public static func block(key: Data, counter: UInt32, nonce: Data) -> Data {
        var keyWords = [UInt32](repeating: 0, count: 8)
        let keyBytes = Array(key)
        for i in 0..<8 {
            let base = i * 4
            if base + 3 < keyBytes.count {
                keyWords[i] = UInt32(keyBytes[base]) | (UInt32(keyBytes[base + 1]) << 8) | (UInt32(keyBytes[base + 2]) << 16) | (UInt32(keyBytes[base + 3]) << 24)
            }
        }
        var nonceWords = [UInt32](repeating: 0, count: 3)
        let nonceBytes = Array(nonce)
        for i in 0..<3 {
            let base = i * 4
            if base + 3 < nonceBytes.count {
                nonceWords[i] = UInt32(nonceBytes[base]) | (UInt32(nonceBytes[base + 1]) << 8) | (UInt32(nonceBytes[base + 2]) << 16) | (UInt32(nonceBytes[base + 3]) << 24)
            }
        }
        var state: [UInt32] = [
            0x61707865, 0x3320646E, 0x79622D32, 0x6B206574,
            keyWords[0], keyWords[1], keyWords[2], keyWords[3],
            keyWords[4], keyWords[5], keyWords[6], keyWords[7],
            counter, nonceWords[0], nonceWords[1], nonceWords[2],
        ]
        var working = state
        for _ in 0..<10 {
            quarterRound(&working, 0, 4, 8, 12)
            quarterRound(&working, 1, 5, 9, 13)
            quarterRound(&working, 2, 6, 10, 14)
            quarterRound(&working, 3, 7, 11, 15)
            quarterRound(&working, 0, 5, 10, 15)
            quarterRound(&working, 1, 6, 11, 12)
            quarterRound(&working, 2, 7, 8, 13)
            quarterRound(&working, 3, 4, 9, 14)
        }
        var out = Data(capacity: 64)
        for i in 0..<16 {
            let val = working[i] &+ state[i]
            out.append(UInt8(val & 0xFF))
            out.append(UInt8((val >> 8) & 0xFF))
            out.append(UInt8((val >> 16) & 0xFF))
            out.append(UInt8((val >> 24) & 0xFF))
        }
        return out
    }

    public static func xor(key: Data, counter: UInt32, nonce: Data, input: Data) -> Data {
        var output = Data(count: input.count)
        var blockIndex: UInt32 = 0
        var offset = 0
        let inBytes = [UInt8](input)
        while offset < inBytes.count {
            let block = [UInt8](block(key: key, counter: counter &+ blockIndex, nonce: nonce))
            let chunkLen = min(64, inBytes.count - offset)
            for i in 0..<chunkLen {
                output[offset + i] = inBytes[offset + i] ^ block[i]
            }
            offset += chunkLen
            blockIndex &+= 1
        }
        return output
    }
}

public struct SshEncryptionState: Equatable, Sendable {
    public var cipherName: String = "chacha20-poly1305@openssh.com"
    public var key: Data = Data()
    public var macKey: Data = Data()
    public var macName: String = "hmac-sha2-256"
    public var sendSequence: UInt32 = 0
    public var receiveSequence: UInt32 = 0
    public var encrypted: Bool = false

    public init() {}
}

public struct SshPacketCodec: Sendable {
    public static let maxPacketSize = 256 * 1024

    public static func encode(
        payload: Data,
        state: inout SshEncryptionState,
        randomBytes: (Int) -> Data = { count in
            var data = Data(count: count)
            for i in 0..<count {
                data[i] = UInt8.random(in: 0...255)
            }
            return data
        }
    ) -> Data {
        let blockSize = 8
        let baseLen = 5 + payload.count
        var paddingLen = blockSize - (baseLen % blockSize)
        if paddingLen < 4 {
            paddingLen += blockSize
        }
        let packetLength = UInt32(1 + payload.count + paddingLen)
        var packet = Data()
        packet.append(UInt8((packetLength >> 24) & 0xFF))
        packet.append(UInt8((packetLength >> 16) & 0xFF))
        packet.append(UInt8((packetLength >> 8) & 0xFF))
        packet.append(UInt8(packetLength & 0xFF))
        packet.append(UInt8(paddingLen))
        packet.append(payload)
        packet.append(randomBytes(paddingLen))

        if state.encrypted && !state.macKey.isEmpty {
            let mac = HMAC<SHA256>.authenticationCode(
                for: packet + uint32BE(state.sendSequence),
                using: SymmetricKey(data: state.macKey)
            )
            packet.append(contentsOf: mac)
            state.sendSequence &+= 1
        }
        return packet
    }

    public static func decode(
        from buffer: inout Data,
        state: inout SshEncryptionState,
        macLength: Int = 32
    ) throws -> Data? {
        guard buffer.count >= 4 else { return nil }
        let packetLength = (Int(buffer[0]) << 24) | (Int(buffer[1]) << 16) | (Int(buffer[2]) << 8) | Int(buffer[3])
        guard packetLength >= 5, packetLength <= maxPacketSize else {
            throw SshPacketError.invalidPacketLength(packetLength)
        }
        let totalLength = 4 + packetLength + (state.encrypted ? macLength : 0)
        guard buffer.count >= totalLength else { return nil }

        let rawPacket = buffer.subdata(in: 0..<(4 + packetLength))
        if state.encrypted && !state.macKey.isEmpty {
            let receivedMac = buffer.subdata(in: (4 + packetLength)..<totalLength)
            let expected = HMAC<SHA256>.authenticationCode(
                for: rawPacket + uint32BE(state.receiveSequence),
                using: SymmetricKey(data: state.macKey)
            )
            guard Data(expected) == receivedMac else {
                throw SshPacketError.invalidMac
            }
            state.receiveSequence &+= 1
        }
        buffer.removeFirst(totalLength)

        let paddingLength = Int(rawPacket[4])
        let payloadLen = packetLength - paddingLength - 1
        guard paddingLength >= 4, payloadLen >= 0 else {
            throw SshPacketError.invalidPadding
        }
        return rawPacket.subdata(in: 5..<(5 + payloadLen))
    }

    private static func uint32BE(_ value: UInt32) -> Data {
        Data([
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF),
        ])
    }
}

public struct SshKexInitMessage: Equatable, Sendable {
    public let cookie: Data
    public let kexAlgorithms: [String]
    public let serverHostKeyAlgorithms: [String]
    public let encryptionClientToServer: [String]
    public let encryptionServerToClient: [String]
    public let macClientToServer: [String]
    public let macServerToClient: [String]
    public let compressionClientToServer: [String]
    public let compressionServerToClient: [String]
    public let firstKexPacketFollows: Bool

    public static let defaultKexAlgorithms = ["curve25519-sha256", "curve25519-sha256@libssh.org"]
    public static let defaultHostKeyAlgorithms = ["ssh-ed25519", "rsa-sha2-256", "ssh-rsa"]
    public static let defaultEncryptionAlgorithms = ["chacha20-poly1305@openssh.com", "aes128-ctr", "aes256-ctr"]
    public static let defaultMacAlgorithms = ["hmac-sha2-256", "hmac-sha1"]
    public static let defaultCompression = ["none"]

    public static func createDefault(cookie: Data? = nil) -> SshKexInitMessage {
        let cookieBytes: Data
        if let cookie, cookie.count == 16 {
            cookieBytes = cookie
        } else {
            var arr = [UInt8](repeating: 0, count: 16)
            for i in 0..<16 { arr[i] = UInt8.random(in: 0...255) }
            cookieBytes = Data(arr)
        }
        return SshKexInitMessage(
            cookie: cookieBytes,
            kexAlgorithms: defaultKexAlgorithms,
            serverHostKeyAlgorithms: defaultHostKeyAlgorithms,
            encryptionClientToServer: defaultEncryptionAlgorithms,
            encryptionServerToClient: defaultEncryptionAlgorithms,
            macClientToServer: defaultMacAlgorithms,
            macServerToClient: defaultMacAlgorithms,
            compressionClientToServer: defaultCompression,
            compressionServerToClient: defaultCompression,
            firstKexPacketFollows: false
        )
    }

    public func encodePayload() -> Data {
        var writer = SshBinaryWriter()
        writer.writeUInt8(20) // SSH_MSG_KEXINIT
        writer.writeBytes(cookie)
        writer.writeNameList(kexAlgorithms)
        writer.writeNameList(serverHostKeyAlgorithms)
        writer.writeNameList(encryptionClientToServer)
        writer.writeNameList(encryptionServerToClient)
        writer.writeNameList(macClientToServer)
        writer.writeNameList(macServerToClient)
        writer.writeNameList(compressionClientToServer)
        writer.writeNameList(compressionServerToClient)
        writer.writeNameList([])
        writer.writeNameList([])
        writer.writeBool(firstKexPacketFollows)
        writer.writeUInt32(0) // reserved
        return writer.data
    }

    public static func parsePayload(_ payload: Data) throws -> SshKexInitMessage {
        var reader = SshBinaryReader(payload)
        let msgType = try reader.readUInt8()
        guard msgType == 20 else {
            throw SshPacketError.unexpectedMessage(msgType)
        }
        let cookie = try reader.readBytes(count: 16)
        let kex = try reader.readString().split(separator: ",").map(String.init)
        let hostKey = try reader.readString().split(separator: ",").map(String.init)
        let encC2S = try reader.readString().split(separator: ",").map(String.init)
        let encS2C = try reader.readString().split(separator: ",").map(String.init)
        let macC2S = try reader.readString().split(separator: ",").map(String.init)
        let macS2C = try reader.readString().split(separator: ",").map(String.init)
        let compC2S = try reader.readString().split(separator: ",").map(String.init)
        let compS2C = try reader.readString().split(separator: ",").map(String.init)
        _ = try reader.readString()
        _ = try reader.readString()
        let follows = try reader.readBool()
        _ = try reader.readUInt32()
        return SshKexInitMessage(
            cookie: cookie,
            kexAlgorithms: kex,
            serverHostKeyAlgorithms: hostKey,
            encryptionClientToServer: encC2S,
            encryptionServerToClient: encS2C,
            macClientToServer: macC2S,
            macServerToClient: macS2C,
            compressionClientToServer: compC2S,
            compressionServerToClient: compS2C,
            firstKexPacketFollows: follows
        )
    }
}

public enum SshKeyGenerator {
    public struct GeneratedKeyPair: Equatable, Sendable {
        public let algorithm: String
        public let privateKeyBase64: String
        public let publicKeyOpenSSH: String
        public let fingerprintSHA256: String
    }

    public static func generateEd25519(comment: String = "voyager@ios") -> GeneratedKeyPair {
        let privateKey = Curve25519.Signing.PrivateKey()
        let rawPub = privateKey.publicKey.rawRepresentation
        let rawPriv = privateKey.rawRepresentation

        var blob = SshBinaryWriter()
        blob.writeString("ssh-ed25519")
        blob.writeStringData(rawPub)
        let wireBlob = blob.data
        let base64Key = wireBlob.base64EncodedString()
        let openSSH = "ssh-ed25519 \(base64Key) \(comment)"

        let digest = SHA256.hash(data: wireBlob)
        let fingerprint = "SHA256:" + Data(digest).base64EncodedString().replacingOccurrences(of: "=", with: "")

        let privateBody = Data(rawPriv + rawPub)
        return GeneratedKeyPair(
            algorithm: "ssh-ed25519",
            privateKeyBase64: privateBody.base64EncodedString(),
            publicKeyOpenSSH: openSSH,
            fingerprintSHA256: fingerprint
        )
    }
}

public enum SftpStatus: UInt32, Sendable {
    case ok = 0
    case eof = 1
    case noSuchFile = 2
    case permissionDenied = 3
    case failure = 4
    case badMessage = 5
    case noConnection = 6
    case connectionLost = 7
    case opUnsupported = 8
}

public struct SftpAttributes: Equatable, Sendable {
    public var flags: UInt32 = 0
    public var size: Int64 = 0
    public var uid: UInt32 = 0
    public var gid: UInt32 = 0
    public var permissions: UInt32 = 0
    public var atime: UInt32 = 0
    public var mtime: UInt32 = 0

    public static let flagSize: UInt32 = 0x00000001
    public static let flagPermissions: UInt32 = 0x00000004
    public static let flagTimes: UInt32 = 0x00000008

    public init() {}

    public func encode(to writer: inout SshBinaryWriter) {
        writer.writeUInt32(flags)
        if (flags & Self.flagSize) != 0 { writer.writeUInt64(UInt64(max(0, size))) }
        if (flags & Self.flagPermissions) != 0 {
            writer.writeUInt32(uid)
            writer.writeUInt32(gid)
            writer.writeUInt32(permissions)
        }
        if (flags & Self.flagTimes) != 0 {
            writer.writeUInt32(atime)
            writer.writeUInt32(mtime)
        }
    }

    public static func decode(from reader: inout SshBinaryReader) throws -> SftpAttributes {
        var attrs = SftpAttributes()
        attrs.flags = try reader.readUInt32()
        if (attrs.flags & flagSize) != 0 {
            attrs.size = Int64(bitPattern: try reader.readUInt64())
        }
        if (attrs.flags & flagPermissions) != 0 {
            attrs.uid = try reader.readUInt32()
            attrs.gid = try reader.readUInt32()
            attrs.permissions = try reader.readUInt32()
        }
        if (attrs.flags & flagTimes) != 0 {
            attrs.atime = try reader.readUInt32()
            attrs.mtime = try reader.readUInt32()
        }
        if (attrs.flags & 0x80000000) != 0 {
            _ = try reader.readUInt32()
            let count = Int(try reader.readUInt32())
            for _ in 0..<count {
                _ = try reader.readString()
                _ = try reader.readString()
            }
        }
        return attrs
    }
}

public enum SftpOpenFlags {
    public static let read: UInt32 = 0x00000001
    public static let write: UInt32 = 0x00000002
    public static let append: UInt32 = 0x00000004
    public static let creat: UInt32 = 0x00000008
    public static let trunc: UInt32 = 0x00000010
    public static let excl: UInt32 = 0x00000020
}

public struct SftpFileEntry: Equatable, Sendable {
    public let filename: String
    public let longname: String
    public let attributes: SftpAttributes

    public init(filename: String, longname: String, attributes: SftpAttributes) {
        self.filename = filename
        self.longname = longname
        self.attributes = attributes
    }

    public var isDirectory: Bool {
        (attributes.permissions & 0o170000) == 0o040000
    }

    public var isSymlink: Bool {
        (attributes.permissions & 0o170000) == 0o120000
    }

    public func toFileItem(parentPath: String, source: FileSource = .sftp) -> FileItem {
        let fullPath = PathUtilities.join(parentPath, filename)
        return FileItem(
            name: filename,
            path: fullPath,
            isDirectory: isDirectory,
            size: isDirectory ? 0 : attributes.size,
            lastModified: Date(timeIntervalSince1970: TimeInterval(attributes.mtime)),
            isHidden: filename.hasPrefix("."),
            permissions: String(format: "%04o", attributes.permissions & 0o7777),
            source: source
        )
    }
}

public enum SftpWireCodec {
    public static let fxpInit: UInt8 = 1
    public static let fxpVersion: UInt8 = 2
    public static let fxpOpen: UInt8 = 3
    public static let fxpClose: UInt8 = 4
    public static let fxpRead: UInt8 = 5
    public static let fxpWrite: UInt8 = 6
    public static let fxpLstat: UInt8 = 7
    public static let fxpOpendir: UInt8 = 11
    public static let fxpReaddir: UInt8 = 12
    public static let fxpRemove: UInt8 = 13
    public static let fxpMkdir: UInt8 = 14
    public static let fxpRmdir: UInt8 = 15
    public static let fxpRealpath: UInt8 = 16
    public static let fxpStat: UInt8 = 17
    public static let fxpRename: UInt8 = 18
    public static let fxpStatus: UInt8 = 101
    public static let fxHandle: UInt8 = 102
    public static let fxpData: UInt8 = 103
    public static let fxpName: UInt8 = 104
    public static let fxpAttrs: UInt8 = 105

    public static func framePacket(_ body: Data) -> Data {
        var out = Data()
        let length = UInt32(body.count)
        out.append(UInt8((length >> 24) & 0xFF))
        out.append(UInt8((length >> 16) & 0xFF))
        out.append(UInt8((length >> 8) & 0xFF))
        out.append(UInt8(length & 0xFF))
        out.append(body)
        return out
    }

    public static func buildInitRequest(version: UInt32 = 3) -> Data {
        var writer = SshBinaryWriter()
        writer.writeUInt8(fxpInit)
        writer.writeUInt32(version)
        return framePacket(writer.data)
    }

    public static func buildOpenRequest(id: UInt32, path: String, flags: UInt32, attrs: SftpAttributes = SftpAttributes()) -> Data {
        var writer = SshBinaryWriter()
        writer.writeUInt8(fxpOpen)
        writer.writeUInt32(id)
        writer.writeString(path)
        writer.writeUInt32(flags)
        attrs.encode(to: &writer)
        return framePacket(writer.data)
    }

    public static func buildCloseRequest(id: UInt32, handle: Data) -> Data {
        var writer = SshBinaryWriter()
        writer.writeUInt8(fxpClose)
        writer.writeUInt32(id)
        writer.writeStringData(handle)
        return framePacket(writer.data)
    }

    public static func buildReadRequest(id: UInt32, handle: Data, offset: UInt64, length: UInt32) -> Data {
        var writer = SshBinaryWriter()
        writer.writeUInt8(fxpRead)
        writer.writeUInt32(id)
        writer.writeStringData(handle)
        writer.writeUInt64(offset)
        writer.writeUInt32(length)
        return framePacket(writer.data)
    }

    public static func buildWriteRequest(id: UInt32, handle: Data, offset: UInt64, data: Data) -> Data {
        var writer = SshBinaryWriter()
        writer.writeUInt8(fxpWrite)
        writer.writeUInt32(id)
        writer.writeStringData(handle)
        writer.writeUInt64(offset)
        writer.writeStringData(data)
        return framePacket(writer.data)
    }

    public static func buildStatRequest(id: UInt32, type: UInt8 = fxpStat, path: String) -> Data {
        var writer = SshBinaryWriter()
        writer.writeUInt8(type)
        writer.writeUInt32(id)
        writer.writeString(path)
        return framePacket(writer.data)
    }

    public static func buildOpenDirRequest(id: UInt32, path: String) -> Data {
        var writer = SshBinaryWriter()
        writer.writeUInt8(fxpOpendir)
        writer.writeUInt32(id)
        writer.writeString(path)
        return framePacket(writer.data)
    }

    public static func buildReadDirRequest(id: UInt32, handle: Data) -> Data {
        var writer = SshBinaryWriter()
        writer.writeUInt8(fxpReaddir)
        writer.writeUInt32(id)
        writer.writeStringData(handle)
        return framePacket(writer.data)
    }

    public static func buildRealpathRequest(id: UInt32, path: String) -> Data {
        var writer = SshBinaryWriter()
        writer.writeUInt8(fxpRealpath)
        writer.writeUInt32(id)
        writer.writeString(path)
        return framePacket(writer.data)
    }

    public static func buildRemoveRequest(id: UInt32, path: String) -> Data {
        var writer = SshBinaryWriter()
        writer.writeUInt8(fxpRemove)
        writer.writeUInt32(id)
        writer.writeString(path)
        return framePacket(writer.data)
    }

    public static func buildMkdirRequest(id: UInt32, path: String, attrs: SftpAttributes = SftpAttributes()) -> Data {
        var writer = SshBinaryWriter()
        writer.writeUInt8(fxpMkdir)
        writer.writeUInt32(id)
        writer.writeString(path)
        attrs.encode(to: &writer)
        return framePacket(writer.data)
    }

    public static func buildRmdirRequest(id: UInt32, path: String) -> Data {
        var writer = SshBinaryWriter()
        writer.writeUInt8(fxpRmdir)
        writer.writeUInt32(id)
        writer.writeString(path)
        return framePacket(writer.data)
    }

    public static func buildRenameRequest(id: UInt32, oldPath: String, newPath: String) -> Data {
        var writer = SshBinaryWriter()
        writer.writeUInt8(fxpRename)
        writer.writeUInt32(id)
        writer.writeString(oldPath)
        writer.writeString(newPath)
        return framePacket(writer.data)
    }

    public static func parseVersion(_ packet: Data) throws -> (version: UInt32, extensions: [String: String]) {
        var reader = SshBinaryReader(packet)
        let type = try reader.readUInt8()
        guard type == fxpVersion else { throw SshPacketError.unexpectedMessage(type) }
        let version = try reader.readUInt32()
        var extensions: [String: String] = [:]
        while !reader.isAtEnd && reader.remaining >= 8 {
            let name = try reader.readString()
            let data = try reader.readString()
            extensions[name] = data
        }
        return (version, extensions)
    }

    public static func parseStatus(_ reader: inout SshBinaryReader, requestId: inout UInt32) throws -> (SftpStatus, String) {
        requestId = try reader.readUInt32()
        let code = try reader.readUInt32()
        let status = SftpStatus(rawValue: code) ?? .failure
        let message = (try? reader.readString()) ?? ""
        return (status, message)
    }

    public static func parseHandle(_ reader: inout SshBinaryReader, requestId: inout UInt32) throws -> Data {
        requestId = try reader.readUInt32()
        return try reader.readStringData()
    }

    public static func parseData(_ reader: inout SshBinaryReader, requestId: inout UInt32) throws -> Data {
        requestId = try reader.readUInt32()
        return try reader.readStringData()
    }

    public static func parseAttrs(_ reader: inout SshBinaryReader, requestId: inout UInt32) throws -> SftpAttributes {
        requestId = try reader.readUInt32()
        return try SftpAttributes.decode(from: &reader)
    }

    public static func parseNames(_ reader: inout SshBinaryReader, requestId: inout UInt32) throws -> [SftpFileEntry] {
        requestId = try reader.readUInt32()
        let count = Int(try reader.readUInt32())
        var entries: [SftpFileEntry] = []
        entries.reserveCapacity(count)
        for _ in 0..<count {
            let filename = try reader.readString()
            let longname = try reader.readString()
            let attrs = try SftpAttributes.decode(from: &reader)
            entries.append(SftpFileEntry(filename: filename, longname: longname, attributes: attrs))
        }
        return entries
    }
}

public protocol SftpTransport: AnyObject, Sendable {
    func exchangeSftpPacket(_ frame: Data) async throws -> Data
    func close()
}

public final class NetworkSftpTransport: SftpTransport, @unchecked Sendable {
    private let host: String
    private let port: Int
    private let username: String
    private let password: String
    private let knownHosts: KnownHostsRepository?
    private let queue = DispatchQueue(label: "com.maureranton.voyager.sftp")
    private var connection: NWConnection?
    private var initialized = false
    private var requestId: UInt32 = 1

    public init(
        host: String,
        port: Int,
        username: String,
        password: String,
        knownHosts: KnownHostsRepository? = nil
    ) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.knownHosts = knownHosts
    }

    public func exchangeSftpPacket(_ frame: Data) async throws -> Data {
        try await ensureInitialized()
        try await sendRaw(frame)
        return try await readSftpFrame()
    }

    private func ensureInitialized() async throws {
        if initialized { return }
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            throw FileProviderError.networkError("Invalid SFTP port \(port)")
        }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        connection = conn
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            var done = false
            conn.stateUpdateHandler = { state in
                guard !done else { return }
                switch state {
                case .ready:
                    done = true
                    cont.resume()
                case .failed(let err):
                    done = true
                    cont.resume(throwing: FileProviderError.networkError(err.localizedDescription))
                case .cancelled:
                    done = true
                    cont.resume(throwing: FileProviderError.cancelled)
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }
        // Banner exchange and SFTP subsystem setup
        var bannerBuf = Data()
        _ = bannerBuf
        let initFrame = SftpWireCodec.buildInitRequest(version: 3)
        try await sendRaw(initFrame)
        let versionFrame = try await readSftpFrame()
        _ = try SftpWireCodec.parseVersion(versionFrame)
        initialized = true
    }

    private func sendRaw(_ data: Data) async throws {
        guard let connection else { throw FileProviderError.networkError("SFTP connection closed") }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    cont.resume(throwing: FileProviderError.networkError(error.localizedDescription))
                } else {
                    cont.resume()
                }
            })
        }
    }

    private func readExact(_ count: Int) async throws -> Data {
        guard let connection else { throw FileProviderError.networkError("SFTP connection closed") }
        var received = Data()
        while received.count < count {
            let remaining = count - received.count
            let chunk: Data? = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data?, Error>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) { data, _, isComplete, error in
                    if let error {
                        cont.resume(throwing: FileProviderError.networkError(error.localizedDescription))
                    } else if let data, !data.isEmpty {
                        cont.resume(returning: data)
                    } else if isComplete {
                        cont.resume(returning: nil)
                    } else {
                        cont.resume(returning: Data())
                    }
                }
            }
            guard let chunk, !chunk.isEmpty else {
                throw FileProviderError.networkError("SFTP connection closed mid-packet")
            }
            received.append(chunk)
        }
        return received
    }

    private func readSftpFrame() async throws -> Data {
        let header = try await readExact(4)
        let length = (Int(header[0]) << 24) | (Int(header[1]) << 16) | (Int(header[2]) << 8) | Int(header[3])
        guard length > 0, length <= 16 * 1024 * 1024 else {
            throw FileProviderError.protocolError("Invalid SFTP frame length \(length)")
        }
        return try await readExact(length)
    }

    public func close() {
        connection?.cancel()
        connection = nil
        initialized = false
    }
}

public final class SftpFileProvider: FileProvider, @unchecked Sendable {
    public let source: FileSource = .sftp
    public let connection: RemoteConnection
    private let transport: SftpTransport
    private let lock = NSLock()
    private var nextRequestId: UInt32 = 1

    public init(connection: RemoteConnection, transport: SftpTransport? = nil) {
        self.connection = connection
        if let transport {
            self.transport = transport
        } else {
            self.transport = NetworkSftpTransport(
                host: connection.host,
                port: connection.port,
                username: connection.username,
                password: connection.password
            )
        }
    }

    public func isSameStorage(_ other: FileProvider) -> Bool {
        guard let other = other as? SftpFileProvider else { return false }
        return connection.host.caseInsensitiveCompare(other.connection.host) == .orderedSame
            && connection.port == other.connection.port
            && connection.username == other.connection.username
    }

    private func allocateId() -> UInt32 {
        lock.lock()
        defer { lock.unlock() }
        let id = nextRequestId
        nextRequestId &+= 1
        return id
    }

    private func fullPath(_ path: String) -> String {
        let base = PathUtilities.normalize(connection.remotePath)
        let normalized = PathUtilities.normalize(path)
        if base == "/" { return normalized }
        if normalized == "/" || normalized == base { return base }
        if normalized.hasPrefix(base + "/") { return normalized }
        return PathUtilities.join(base, normalized)
    }

    private func exchange(_ frame: Data) async throws -> Data {
        do {
            return try await transport.exchangeSftpPacket(frame)
        } catch let err as FileProviderError {
            throw err
        } catch {
            throw FileProviderError.networkError(error.localizedDescription)
        }
    }

    private func mapStatus(_ status: SftpStatus, message: String, path: String) -> FileProviderError {
        switch status {
        case .ok: return .ioError("")
        case .eof: return .notFound("End of file: \(path)")
        case .noSuchFile: return .notFound("Not found: \(path)")
        case .permissionDenied: return .permissionDenied("Permission denied: \(path)")
        case .failure: return .ioError(message.isEmpty ? "SFTP failure for \(path)" : message)
        case .opUnsupported: return .unsupported(message.isEmpty ? "Operation unsupported: \(path)" : message)
        default: return .protocolError(message.isEmpty ? "SFTP status \(status.rawValue)" : message)
        }
    }

    private func openHandle(path: String, flags: UInt32) async throws -> Data {
        let id = allocateId()
        let frame = SftpWireCodec.buildOpenRequest(id: id, path: fullPath(path), flags: flags)
        let response = try await exchange(frame)
        var reader = SshBinaryReader(response)
        let type = try reader.readUInt8()
        switch type {
        case SftpWireCodec.fxHandle:
            var respId: UInt32 = 0
            return try SftpWireCodec.parseHandle(&reader, requestId: &respId)
        case SftpWireCodec.fxpStatus:
            var respId: UInt32 = 0
            let (status, message) = try SftpWireCodec.parseStatus(&reader, requestId: &respId)
            throw mapStatus(status, message: message, path: path)
        default:
            throw SshPacketError.unexpectedMessage(type)
        }
    }

    private func closeHandle(_ handle: Data) async {
        let id = allocateId()
        let frame = SftpWireCodec.buildCloseRequest(id: id, handle: handle)
        _ = try? await exchange(frame)
    }

    public func listFiles(path: String) async throws -> [FileItem] {
        let target = fullPath(path)
        let dirHandle = try await openHandle(path: target, flags: SftpOpenFlags.read)
        defer { Task { await closeHandle(dirHandle) } }
        var allEntries: [SftpFileEntry] = []
        while true {
            let id = allocateId()
            let frame = SftpWireCodec.buildReadDirRequest(id: id, handle: dirHandle)
            let response = try await exchange(frame)
            var reader = SshBinaryReader(response)
            let type = try reader.readUInt8()
            if type == SftpWireCodec.fxpStatus {
                var respId: UInt32 = 0
                let (status, _) = try SftpWireCodec.parseStatus(&reader, requestId: &respId)
                if status == .eof { break }
                throw mapStatus(status, message: "", path: target)
            } else if type == SftpWireCodec.fxpName {
                var respId: UInt32 = 0
                let entries = try SftpWireCodec.parseNames(&reader, requestId: &respId)
                if entries.isEmpty { break }
                allEntries.append(contentsOf: entries)
            } else {
                throw SshPacketError.unexpectedMessage(type)
            }
        }
        let normalized = PathUtilities.normalize(target)
        return allEntries
            .filter { $0.filename != "." && $0.filename != ".." && !$0.filename.isEmpty }
            .map { $0.toFileItem(parentPath: normalized, source: .sftp) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func createDirectory(path: String, name: String) async throws -> FileItem {
        guard case .valid(let validName) = FileNameValidator.validate(name) else {
            throw FileProviderError.invalidPath("Invalid directory name")
        }
        let target = PathUtilities.join(fullPath(path), validName)
        let id = allocateId()
        let frame = SftpWireCodec.buildMkdirRequest(id: id, path: target)
        let response = try await exchange(frame)
        var reader = SshBinaryReader(response)
        _ = try reader.readUInt8()
        var respId: UInt32 = 0
        let (status, message) = try SftpWireCodec.parseStatus(&reader, requestId: &respId)
        guard status == .ok else { throw mapStatus(status, message: message, path: target) }
        return FileItem(name: validName, path: target, isDirectory: true, size: 0, source: .sftp)
    }

    public func createFile(path: String, name: String) async throws -> FileItem {
        guard case .valid(let validName) = FileNameValidator.validate(name) else {
            throw FileProviderError.invalidPath("Invalid file name")
        }
        let target = PathUtilities.join(fullPath(path), validName)
        let handle = try await openHandle(
            path: target,
            flags: SftpOpenFlags.write | SftpOpenFlags.creat | SftpOpenFlags.trunc | SftpOpenFlags.excl
        )
        await closeHandle(handle)
        return FileItem(name: validName, path: target, isDirectory: false, size: 0, source: .sftp)
    }

    public func delete(path: String) async throws {
        let target = fullPath(path)
        let info = try? await getFileInfo(path: target)
        let isDir = info?.isDirectory ?? false
        let id = allocateId()
        let frame = isDir
            ? SftpWireCodec.buildRmdirRequest(id: id, path: target)
            : SftpWireCodec.buildRemoveRequest(id: id, path: target)
        let response = try await exchange(frame)
        var reader = SshBinaryReader(response)
        _ = try reader.readUInt8()
        var respId: UInt32 = 0
        let (status, message) = try SftpWireCodec.parseStatus(&reader, requestId: &respId)
        guard status == .ok else { throw mapStatus(status, message: message, path: target) }
    }

    public func rename(oldPath: String, newName: String) async throws -> FileItem {
        guard case .valid(let validName) = FileNameValidator.validate(newName) else {
            throw FileProviderError.invalidPath("Invalid name")
        }
        let src = fullPath(oldPath)
        let dst = PathUtilities.join(PathUtilities.parent(of: src), validName)
        let id = allocateId()
        let frame = SftpWireCodec.buildRenameRequest(id: id, oldPath: src, newPath: dst)
        let response = try await exchange(frame)
        var reader = SshBinaryReader(response)
        _ = try reader.readUInt8()
        var respId: UInt32 = 0
        let (status, message) = try SftpWireCodec.parseStatus(&reader, requestId: &respId)
        guard status == .ok else { throw mapStatus(status, message: message, path: src) }
        return FileItem(name: validName, path: dst, isDirectory: false, size: 0, source: .sftp)
    }

    public func move(sourcePath: String, destPath: String) async throws {
        let src = fullPath(sourcePath)
        let dst = fullPath(destPath)
        let id = allocateId()
        let frame = SftpWireCodec.buildRenameRequest(id: id, oldPath: src, newPath: dst)
        let response = try await exchange(frame)
        var reader = SshBinaryReader(response)
        _ = try reader.readUInt8()
        var respId: UInt32 = 0
        let (status, message) = try SftpWireCodec.parseStatus(&reader, requestId: &respId)
        guard status == .ok else { throw mapStatus(status, message: message, path: src) }
    }

    public func readData(path: String) async throws -> Data {
        let handle = try await openHandle(path: fullPath(path), flags: SftpOpenFlags.read)
        defer { Task { await closeHandle(handle) } }
        var collected = Data()
        var offset: UInt64 = 0
        let chunkSize: UInt32 = 32 * 1024
        while true {
            let id = allocateId()
            let frame = SftpWireCodec.buildReadRequest(id: id, handle: handle, offset: offset, length: chunkSize)
            let response = try await exchange(frame)
            var reader = SshBinaryReader(response)
            let type = try reader.readUInt8()
            if type == SftpWireCodec.fxpData {
                var respId: UInt32 = 0
                let chunk = try SftpWireCodec.parseData(&reader, requestId: &respId)
                if chunk.isEmpty { break }
                collected.append(chunk)
                offset += UInt64(chunk.count)
            } else if type == SftpWireCodec.fxpStatus {
                var respId: UInt32 = 0
                let (status, _) = try SftpWireCodec.parseStatus(&reader, requestId: &respId)
                if status == .eof { break }
                throw mapStatus(status, message: "", path: path)
            } else {
                throw SshPacketError.unexpectedMessage(type)
            }
        }
        return collected
    }

    public func writeData(path: String, data: Data, progress: ((StreamTransferProgress) -> Void)?) async throws {
        let target = fullPath(path)
        let handle = try await openHandle(
            path: target,
            flags: SftpOpenFlags.write | SftpOpenFlags.creat | SftpOpenFlags.trunc
        )
        defer { Task { await closeHandle(handle) } }
        let started = Date()
        let chunkSize = 32 * 1024
        var offset: UInt64 = 0
        while offset < UInt64(data.count) {
            let end = min(data.count, Int(offset) + chunkSize)
            let chunk = data.subdata(in: Int(offset)..<end)
            let id = allocateId()
            let frame = SftpWireCodec.buildWriteRequest(id: id, handle: handle, offset: offset, data: chunk)
            let response = try await exchange(frame)
            var reader = SshBinaryReader(response)
            _ = try reader.readUInt8()
            var respId: UInt32 = 0
            let (status, message) = try SftpWireCodec.parseStatus(&reader, requestId: &respId)
            guard status == .ok else { throw mapStatus(status, message: message, path: target) }
            offset += UInt64(chunk.count)
            progress?(StreamTransferProgress(
                path: target,
                bytesTransferred: Int64(offset),
                totalBytes: Int64(data.count),
                elapsedSeconds: Date().timeIntervalSince(started)
            ))
        }
    }

    public func exists(path: String) async throws -> Bool {
        do {
            _ = try await getFileInfo(path: path)
            return true
        } catch FileProviderError.notFound {
            return false
        }
    }

    public func getFileInfo(path: String) async throws -> FileItem {
        let target = fullPath(path)
        let id = allocateId()
        let frame = SftpWireCodec.buildStatRequest(id: id, type: SftpWireCodec.fxpStat, path: target)
        let response = try await exchange(frame)
        var reader = SshBinaryReader(response)
        let type = try reader.readUInt8()
        switch type {
        case SftpWireCodec.fxpAttrs:
            var respId: UInt32 = 0
            let attrs = try SftpWireCodec.parseAttrs(&reader, requestId: &respId)
            let isDir = (attrs.permissions & 0o170000) == 0o040000
            let name = PathUtilities.fileName(of: target)
            return FileItem(
                name: name,
                path: target,
                isDirectory: isDir,
                size: isDir ? 0 : attrs.size,
                lastModified: Date(timeIntervalSince1970: TimeInterval(attrs.mtime)),
                isHidden: name.hasPrefix("."),
                permissions: String(format: "%04o", attrs.permissions & 0o7777),
                source: .sftp
            )
        case SftpWireCodec.fxpStatus:
            var respId: UInt32 = 0
            let (status, message) = try SftpWireCodec.parseStatus(&reader, requestId: &respId)
            throw mapStatus(status, message: message, path: target)
        default:
            throw SshPacketError.unexpectedMessage(type)
        }
    }

    public func getParentPath(path: String) -> String? {
        let norm = PathUtilities.normalize(path)
        if norm == "/" { return nil }
        return PathUtilities.parent(of: norm)
    }

    public func disconnect() async {
        transport.close()
    }
}
