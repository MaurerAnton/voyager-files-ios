// SPDX-License-Identifier: GPL-3.0-only

import CryptoKit
import Foundation
import Network

public enum Smb2Status: UInt32, Sendable {
    case success = 0x00000000
    case pending = 0x00000103
    case moreProcessingRequired = 0xC0000016
    case accessDenied = 0xC0000022
    case objectNameNotFound = 0xC0000034
    case objectNameCollision = 0xC0000035
    case objectPathNotFound = 0xC000003A
    case sharingViolation = 0xC0000043
    case logonFailure = 0xC000006D
    case userSessionDeleted = 0xC0000203
    case networkNameDeleted = 0xC00000C9
    case directoryNotEmpty = 0xC0000101
    case notImplemented = 0xC0000002
    case invalidParameter = 0xC000000D
    case endOfFile = 0xC0000011
}

public enum Smb2Command: UInt16, Sendable {
    case negotiate = 0x0000
    case sessionSetup = 0x0001
    case logoff = 0x0002
    case treeConnect = 0x0003
    case treeDisconnect = 0x0004
    case create = 0x0005
    case close = 0x0006
    case flush = 0x0007
    case read = 0x0008
    case write = 0x0009
    case setInfo = 0x0011
    case queryDirectory = 0x000E
    case echo = 0x000D
}

public struct Smb2Header: Equatable, Sendable {
    public let creditCharge: UInt16
    public let status: UInt32
    public let command: UInt16
    public let creditRequest: UInt16
    public let flags: UInt32
    public let nextCommand: UInt32
    public let messageId: UInt64
    public let reserved: UInt32
    public let treeId: UInt32
    public let sessionId: UInt64
    public let signature: Data

    public static let size = 64

    public init(
        creditCharge: UInt16 = 1,
        status: UInt32 = 0,
        command: UInt16,
        creditRequest: UInt16 = 64,
        flags: UInt32 = 0,
        nextCommand: UInt32 = 0,
        messageId: UInt64,
        reserved: UInt32 = 0,
        treeId: UInt32 = 0,
        sessionId: UInt64 = 0,
        signature: Data = Data(repeating: 0, count: 16)
    ) {
        self.creditCharge = creditCharge
        self.status = status
        self.command = command
        self.creditRequest = creditRequest
        self.flags = flags
        self.nextCommand = nextCommand
        self.messageId = messageId
        self.reserved = reserved
        self.treeId = treeId
        self.sessionId = sessionId
        self.signature = signature
    }

    public func encode() -> Data {
        var data = Data(capacity: 64)
        // ProtocolId: \xFE 'S' 'M' 'B'
        data.append(contentsOf: [0xFE, 0x53, 0x4D, 0x42])
        data.appendUInt16LE(64) // StructureSize
        data.appendUInt16LE(creditCharge)
        data.appendUInt32LE(status)
        data.appendUInt16LE(command)
        data.appendUInt16LE(creditRequest)
        data.appendUInt32LE(flags)
        data.appendUInt32LE(nextCommand)
        data.appendUInt64LE(messageId)
        data.appendUInt32LE(reserved)
        data.appendUInt32LE(treeId)
        data.appendUInt64LE(sessionId)
        data.append(signature.prefix(16))
        if signature.count < 16 {
            data.append(Data(repeating: 0, count: 16 - signature.count))
        }
        return data
    }

    public static func decode(from data: Data) throws -> (header: Smb2Header, body: Data) {
        guard data.count >= 64 else {
            throw FileProviderError.protocolError("SMB2 packet too short")
        }
        guard data[0] == 0xFE, data[1] == 0x53, data[2] == 0x4D, data[3] == 0x42 else {
            throw FileProviderError.protocolError("Invalid SMB2 protocol magic")
        }
        let structureSize = data.readUInt16LE(at: 4)
        guard structureSize == 64 else {
            throw FileProviderError.protocolError("Invalid SMB2 header size \(structureSize)")
        }
        let header = Smb2Header(
            creditCharge: data.readUInt16LE(at: 6),
            status: data.readUInt32LE(at: 8),
            command: data.readUInt16LE(at: 12),
            creditRequest: data.readUInt16LE(at: 14),
            flags: data.readUInt32LE(at: 16),
            nextCommand: data.readUInt32LE(at: 20),
            messageId: data.readUInt64LE(at: 24),
            reserved: data.readUInt32LE(at: 32),
            treeId: data.readUInt32LE(at: 36),
            sessionId: data.readUInt64LE(at: 40),
            signature: data.subdata(in: 48..<64)
        )
        let body = data.count > 64 ? data.subdata(in: 64..<data.count) : Data()
        return (header, body)
    }
}

public enum SmbNetBiosFraming {
    public static func frame(_ payload: Data) -> Data {
        let len = payload.count
        var out = Data(capacity: 4 + len)
        out.append(0x00) // Session message
        out.append(UInt8((len >> 16) & 0xFF))
        out.append(UInt8((len >> 8) & 0xFF))
        out.append(UInt8(len & 0xFF))
        out.append(payload)
        return out
    }

    public static func unframe(from data: Data) throws -> (length: Int, payload: Data)? {
        guard data.count >= 4 else { return nil }
        guard data[0] == 0x00 else {
            throw FileProviderError.protocolError("Unexpected NetBIOS message type \(data[0])")
        }
        let len = (Int(data[1]) << 16) | (Int(data[2]) << 8) | Int(data[3])
        guard data.count >= 4 + len else { return nil }
        return (len, data.subdata(in: 4..<(4 + len)))
    }
}

public enum NtlmV2Client {
    private static let ntlmSignature = Data([0x4E, 0x54, 0x4C, 0x4D, 0x53, 0x53, 0x50, 0x00])

    public static func buildNegotiateMessage(domain: String = "") -> Data {
        var msg = Data()
        msg.append(ntlmSignature)
        msg.appendUInt32LE(1) // MessageType = Negotiate
        msg.appendUInt32LE(0x00088207) // NegotiateUnicode | OEM | RequestTarget | NTLM | AlwaysSign | ExtendedSessionSecurity | 128 | 56
        msg.appendUInt16LE(0) // DomainNameLen
        msg.appendUInt16LE(0)
        msg.appendUInt32LE(0)
        msg.appendUInt16LE(0) // WorkstationLen
        msg.appendUInt16LE(0)
        msg.appendUInt32LE(0)
        _ = domain
        return msg
    }

    public struct ChallengeMessage: Equatable, Sendable {
        public let serverChallenge: Data
        public let targetInfo: Data
        public let targetName: String
        public let flags: UInt32
    }

    public static func parseChallenge(_ data: Data) throws -> ChallengeMessage {
        guard data.count >= 32, data.prefix(8) == ntlmSignature else {
            throw FileProviderError.authenticationFailed("Invalid NTLM Type 2 challenge")
        }
        let msgType = data.readUInt32LE(at: 8)
        guard msgType == 2 else {
            throw FileProviderError.authenticationFailed("Expected NTLM Type 2 challenge, got \(msgType)")
        }
        let serverChallenge = data.subdata(in: 24..<32)
        let targetInfoLen = Int(data.readUInt16LE(at: 40))
        let targetInfoOffset = Int(data.readUInt32LE(at: 44))
        let targetInfo: Data
        if targetInfoLen > 0 && targetInfoOffset + targetInfoLen <= data.count {
            targetInfo = data.subdata(in: targetInfoOffset..<(targetInfoOffset + targetInfoLen))
        } else {
            targetInfo = Data()
        }
        let flags = data.readUInt32LE(at: 20)
        return ChallengeMessage(serverChallenge: serverChallenge, targetInfo: targetInfo, targetName: "", flags: flags)
    }

    public static func buildAuthenticateMessage(
        username: String,
        domain: String,
        password: String,
        challenge: ChallengeMessage,
        workstation: String = "VOYAGER",
        clientChallenge: Data? = nil,
        timestamp: UInt64? = nil
    ) -> Data {
        let domainUpper = domain.uppercased()
        let userUpper = username.uppercased()
        let passwordHash = Data(Insecure.MD5.hash(data: utf16LE(password)))
        let ntowfv2 = hmacMD5(key: passwordHash, data: utf16LE(userUpper + domainUpper))

        let clientChal: Data
        if let clientChallenge, clientChallenge.count == 8 {
            clientChal = clientChallenge
        } else {
            var bytes = [UInt8](repeating: 0, count: 8)
            for i in 0..<8 { bytes[i] = UInt8.random(in: 0...255) }
            clientChal = Data(bytes)
        }
        let filetime = timestamp ?? UInt64(Date().timeIntervalSince1970 * 10_000_000 + 116_444_736_000_000_000)
        var blob = Data()
        blob.append(contentsOf: [0x01, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]) // RespType + HiRespType
        blob.appendUInt64LE(filetime)
        blob.append(clientChal)
        blob.append(Data(repeating: 0, count: 4))
        blob.append(challenge.targetInfo)
        blob.append(Data(repeating: 0, count: 4))

        let ntProof = hmacMD5(key: ntowfv2, data: challenge.serverChallenge + blob)
        let ntResponse = ntProof + blob
        let lmProof = hmacMD5(key: ntowfv2, data: challenge.serverChallenge + clientChal)
        let lmResponse = lmProof + clientChal
        let sessionKey = hmacMD5(key: ntowfv2, data: ntProof)

        let domainBytes = utf16LE(domain)
        let userBytes = utf16LE(username)
        let workstationBytes = utf16LE(workstation)
        let encryptedSessionKey = Data()
        let sessionKeyLen = sessionKey.count

        let headerSize = 64
        var offset = headerSize
        let domainOffset = offset; offset += domainBytes.count
        let userOffset = offset; offset += userBytes.count
        let wsOffset = offset; offset += workstationBytes.count
        let lmOffset = offset; offset += lmResponse.count
        let ntOffset = offset; offset += ntResponse.count
        let encKeyOffset = offset

        var msg = Data()
        msg.append(ntlmSignature)
        msg.appendUInt32LE(3) // Authenticate
        // LmChallengeResponseFields
        msg.appendUInt16LE(UInt16(lmResponse.count))
        msg.appendUInt16LE(UInt16(lmResponse.count))
        msg.appendUInt32LE(UInt32(lmOffset))
        // NtChallengeResponseFields
        msg.appendUInt16LE(UInt16(ntResponse.count))
        msg.appendUInt16LE(UInt16(ntResponse.count))
        msg.appendUInt32LE(UInt32(ntOffset))
        // DomainNameFields
        msg.appendUInt16LE(UInt16(domainBytes.count))
        msg.appendUInt16LE(UInt16(domainBytes.count))
        msg.appendUInt32LE(UInt32(domainOffset))
        // UserNameFields
        msg.appendUInt16LE(UInt16(userBytes.count))
        msg.appendUInt16LE(UInt16(userBytes.count))
        msg.appendUInt32LE(UInt32(userOffset))
        // WorkstationFields
        msg.appendUInt16LE(UInt16(workstationBytes.count))
        msg.appendUInt16LE(UInt16(workstationBytes.count))
        msg.appendUInt32LE(UInt32(wsOffset))
        // EncryptedRandomSessionKeyFields
        msg.appendUInt16LE(UInt16(encryptedSessionKey.count))
        msg.appendUInt16LE(UInt16(encryptedSessionKey.count))
        msg.appendUInt32LE(UInt32(encKeyOffset))
        // NegotiateFlags (Unicode | NTLM | AlwaysSign | ExtendedSessionSecurity | 128 | 56 | KeyExch)
        msg.appendUInt32LE(0xE2888235)
        msg.append(Data(repeating: 0, count: 8)) // Version
        _ = sessionKeyLen

        msg.append(domainBytes)
        msg.append(userBytes)
        msg.append(workstationBytes)
        msg.append(lmResponse)
        msg.append(ntResponse)
        return msg
    }

    private static func utf16LE(_ string: String) -> Data {
        var data = Data()
        for codeUnit in string.utf16 {
            data.append(UInt8(codeUnit & 0xFF))
            data.append(UInt8((codeUnit >> 8) & 0xFF))
        }
        return data
    }

    private static func hmacMD5(key: Data, data: Data) -> Data {
        var k = key
        if k.count > 64 {
            k = Data(Insecure.MD5.hash(data: k))
        }
        if k.count < 64 {
            k.append(Data(repeating: 0, count: 64 - k.count))
        }
        var ipad = Data(repeating: 0x36, count: 64)
        var opad = Data(repeating: 0x5c, count: 64)
        for i in 0..<64 {
            ipad[i] ^= k[i]
            opad[i] ^= k[i]
        }
        let inner = Data(Insecure.MD5.hash(data: ipad + data))
        return Data(Insecure.MD5.hash(data: opad + inner))
    }
}

public enum SmbBrowsePath {
    public static func normalize(shareName: String, path: String) -> String {
        let cleanShare = shareName.trimmingCharacters(in: CharacterSet(charactersIn: "\\/"))
        let normPath = PathUtilities.normalize(path)
        if normPath == "/" {
            return "\\\\\(cleanShare)"
        }
        let parts = normPath.split(separator: "/").joined(separator: "\\")
        return "\\\\\(cleanShare)\\\(parts)"
    }

    public static func canonicalBrowserPath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let replaced = trimmed.replacingOccurrences(of: "\\", with: "/")
        return PathUtilities.normalize(replaced)
    }

    public static func parentBrowsePath(_ path: String) -> String? {
        let norm = canonicalBrowserPath(path)
        if norm == "/" { return nil }
        return PathUtilities.parent(of: norm)
    }

    public static func identityKey(host: String, port: Int, shareName: String) -> String {
        "smb://\(host.lowercased()):\(port)/\(shareName.lowercased())"
    }
}

public enum SmbShareDiscovery {
    private static let discoveryMagic = "v=\u{FFFD}".data(using: .utf8) // sentinel unused
    public static let defaultDiscoveryPort: UInt16 = 5353
    public static let nettbiosPort: UInt16 = 137

    public static func parseShareList(_ raw: String, host: String) -> [FileItem] {
        var shares: [FileItem] = []
        let lines = raw.components(separatedBy: .newlines)
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.lowercased().contains("disk") || line.hasPrefix("\\\\") {
                let parts = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                if let last = parts.last, !last.isEmpty, !last.hasSuffix("$") {
                    let cleaned = last.trimmingCharacters(in: CharacterSet(charactersIn: "\\"))
                    if !cleaned.isEmpty {
                        shares.append(FileItem(
                            name: cleaned,
                            path: "/\(cleaned)",
                            isDirectory: true,
                            size: 0,
                            source: .smb
                        ))
                    }
                }
            }
        }
        return shares.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public static func encodeNetBiosName(_ name: String, suffix: UInt8 = 0x20) -> Data {
        let padded = name.uppercased().padding(toLength: 15, withPad: " ", startingAt: 0).prefix(15)
        var out = Data([0x20])
        for byte in Array(padded.utf8) + [suffix] {
            out.append((byte >> 4) + UInt8(ascii: "A"))
            out.append((byte & 0x0F) + UInt8(ascii: "A"))
        }
        out.append(0x00)
        return out
    }

    public static func decodeNetBiosName(_ data: Data) -> String? {
        guard data.count >= 33, data[0] == 0x20 else { return nil }
        var bytes: [UInt8] = []
        for i in 0..<16 {
            let hi = data[1 + i * 2]
            let lo = data[2 + i * 2]
            guard hi >= 65, lo >= 65 else { return nil }
            let val = ((hi - 65) << 4) | (lo - 65)
            bytes.append(val)
        }
        guard bytes.count >= 15 else { return nil }
        let trimmed = Array(bytes.prefix(15))
        return String(bytes: trimmed, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum Smb2WireCodec {
    public static func buildNegotiateBody(dialects: [UInt16] = [0x0202, 0x0210, 0x0300]) -> Data {
        var body = Data()
        body.appendUInt16LE(36) // StructureSize
        body.appendUInt16LE(UInt16(dialects.count))
        body.appendUInt16LE(0x0001) // SecurityMode: signing enabled
        body.appendUInt16LE(0) // Reserved
        body.appendUInt32LE(0x7F) // Capabilities
        body.append(Data(repeating: 0, count: 16)) // ClientGuid
        body.appendUInt64LE(0) // ClientStartTime
        for dialect in dialects {
            body.appendUInt16LE(dialect)
        }
        return body
    }

    public struct NegotiateResponse: Equatable, Sendable {
        public let securityMode: UInt16
        public let dialectRevision: UInt16
        public let serverGuid: Data
        public let capabilities: UInt32
        public let maxTransactSize: UInt32
        public let maxReadSize: UInt32
        public let maxWriteSize: UInt32
    }

    public static func parseNegotiateResponse(_ body: Data) throws -> NegotiateResponse {
        guard body.count >= 64 else {
            throw FileProviderError.protocolError("Truncated SMB2 negotiate response")
        }
        let secMode = body.readUInt16LE(at: 2)
        let dialect = body.readUInt16LE(at: 4)
        let guid = body.subdata(in: 8..<24)
        let caps = body.readUInt32LE(at: 24)
        let maxTransact = body.readUInt32LE(at: 28)
        let maxRead = body.readUInt32LE(at: 32)
        let maxWrite = body.readUInt32LE(at: 36)
        return NegotiateResponse(
            securityMode: secMode,
            dialectRevision: dialect,
            serverGuid: guid,
            capabilities: caps,
            maxTransactSize: maxTransact,
            maxReadSize: maxRead,
            maxWriteSize: maxWrite
        )
    }

    public static func buildSessionSetupBody(securityBuffer: Data) -> Data {
        var body = Data()
        body.appendUInt16LE(25) // StructureSize
        body.appendUInt8(0) // Flags
        body.appendUInt8(1) // SecurityMode
        body.appendUInt32LE(0) // Capabilities
        body.appendUInt32LE(0) // Channel
        body.appendUInt16LE(UInt16(64 + 24)) // SecurityBufferOffset (64 header + 24 fixed body)
        body.appendUInt16LE(UInt16(securityBuffer.count))
        body.appendUInt64LE(0) // PreviousSessionId
        body.append(securityBuffer)
        return body
    }

    public static func parseSessionSetupResponse(_ body: Data) throws -> (sessionIdFromHeader: Bool, status: UInt32, securityBuffer: Data) {
        guard body.count >= 8 else {
            throw FileProviderError.protocolError("Truncated SMB2 session setup response")
        }
        let secOff = Int(body.readUInt16LE(at: 4))
        let secLen = Int(body.readUInt16LE(at: 6))
        let buffer: Data
        if secLen > 0 && secOff >= 64 && (secOff - 64) + secLen <= body.count {
            buffer = body.subdata(in: (secOff - 64)..<((secOff - 64) + secLen))
        } else {
            buffer = Data()
        }
        return (true, 0, buffer)
    }

    public static func buildTreeConnectBody(uncPath: String) -> Data {
        let pathBytes = Data(pathUTF16LE: uncPath)
        var body = Data()
        body.appendUInt16LE(9) // StructureSize
        body.appendUInt16LE(0) // Reserved/Flags
        body.appendUInt16LE(UInt16(64 + 8)) // PathOffset
        body.appendUInt16LE(UInt16(pathBytes.count))
        body.append(pathBytes)
        return body
    }

    public static func parseTreeConnectResponse(_ body: Data) throws -> UInt32 {
        guard body.count >= 16 else {
            throw FileProviderError.protocolError("Truncated SMB2 tree connect response")
        }
        return body.readUInt32LE(at: 12) // ShareType (1 = Disk)
    }

    public static func buildCreateBody(fileName: String, desiredAccess: UInt32 = 0x0012019F, disposition: UInt32 = 1, options: UInt32 = 0, attributes: UInt32 = 0) -> Data {
        let nameBytes = Data(pathUTF16LE: fileName.trimmingCharacters(in: CharacterSet(charactersIn: "\\/")))
        var body = Data()
        body.appendUInt16LE(57) // StructureSize
        body.appendUInt8(0) // SecurityFlags
        body.appendUInt8(0) // RequestedOplockLevel
        body.appendUInt32LE(2) // ImpersonationLevel = Impersonation
        body.appendUInt64LE(0) // SmbCreateFlags
        body.appendUInt64LE(0) // Reserved
        body.appendUInt32LE(desiredAccess)
        body.appendUInt32LE(attributes)
        body.appendUInt32LE(0x00000007) // ShareAccess: Read | Write | Delete
        body.appendUInt32LE(disposition) // CreateDisposition
        body.appendUInt32LE(options) // CreateOptions
        body.appendUInt16LE(UInt16(64 + 56)) // NameOffset
        body.appendUInt16LE(UInt16(nameBytes.count))
        body.appendUInt32LE(0) // CreateContextsOffset
        body.appendUInt32LE(0) // CreateContextsLength
        body.append(nameBytes)
        return body
    }

    public struct CreateResponse: Equatable, Sendable {
        public let fileId: Data
        public let endOfFile: Int64
        public let fileAttributes: UInt32
        public let lastWriteTime: UInt64
        public let isDirectory: Bool
    }

    public static func parseCreateResponse(_ body: Data) throws -> CreateResponse {
        guard body.count >= 88 else {
            throw FileProviderError.protocolError("Truncated SMB2 create response")
        }
        let fileAttrs = body.readUInt32LE(at: 56)
        let fileId = body.subdata(in: 64..<80)
        let eof = Int64(bitPattern: body.readUInt64LE(at: 48))
        let lastWrite = body.readUInt64LE(at: 32)
        let isDir = (fileAttrs & 0x10) != 0
        return CreateResponse(
            fileId: fileId,
            endOfFile: eof,
            fileAttributes: fileAttrs,
            lastWriteTime: lastWrite,
            isDirectory: isDir
        )
    }

    public static func buildCloseBody(fileId: Data) -> Data {
        var body = Data()
        body.appendUInt16LE(24) // StructureSize
        body.appendUInt16LE(0) // Flags
        body.appendUInt32LE(0) // Reserved
        body.append(fileId.prefix(16))
        if fileId.count < 16 {
            body.append(Data(repeating: 0, count: 16 - fileId.count))
        }
        return body
    }

    public static func buildQueryDirectoryBody(fileId: Data, pattern: String = "*", infoClass: UInt8 = 0x25) -> Data {
        let patternBytes = Data(pathUTF16LE: pattern)
        var body = Data()
        body.appendUInt16LE(33) // StructureSize
        body.appendUInt8(infoClass)
        body.appendUInt8(0) // Flags
        body.appendUInt32LE(0) // FileIndex
        body.append(fileId.prefix(16))
        if fileId.count < 16 {
            body.append(Data(repeating: 0, count: 16 - fileId.count))
        }
        body.appendUInt16LE(UInt16(64 + 32)) // FileNameOffset
        body.appendUInt16LE(UInt16(patternBytes.count))
        body.appendUInt32LE(65536) // OutputBufferLength
        body.append(patternBytes)
        return body
    }

    public static func buildReadBody(fileId: Data, offset: UInt64, length: UInt32) -> Data {
        var body = Data()
        body.appendUInt16LE(49) // StructureSize
        body.appendUInt8(0) // Padding
        body.appendUInt8(0) // Flags
        body.appendUInt32LE(length) // Length
        body.appendUInt64LE(offset) // Offset
        body.append(fileId.prefix(16))
        if fileId.count < 16 {
            body.append(Data(repeating: 0, count: 16 - fileId.count))
        }
        body.appendUInt32LE(0) // MinimumCount
        body.appendUInt32LE(0) // Channel
        body.appendUInt32LE(0) // RemainingBytes
        body.appendUInt16LE(0) // ReadChannelInfoOffset
        body.appendUInt16LE(0) // ReadChannelInfoLength
        return body
    }

    public static func parseReadResponse(_ body: Data) throws -> Data {
        guard body.count >= 16 else {
            throw FileProviderError.protocolError("Truncated SMB2 read response")
        }
        let dataOffset = Int(body.readUInt8(at: 2))
        let dataLen = Int(body.readUInt32LE(at: 4))
        guard dataLen > 0, dataOffset >= 64, (dataOffset - 64) + dataLen <= body.count else {
            return Data()
        }
        return body.subdata(in: (dataOffset - 64)..<((dataOffset - 64) + dataLen))
    }

    public static func buildWriteBody(fileId: Data, offset: UInt64, data: Data) -> Data {
        var body = Data()
        body.appendUInt16LE(49) // StructureSize
        body.appendUInt16LE(UInt16(64 + 48)) // DataOffset
        body.appendUInt32LE(UInt32(data.count)) // Length
        body.appendUInt64LE(offset) // Offset
        body.append(fileId.prefix(16))
        if fileId.count < 16 {
            body.append(Data(repeating: 0, count: 16 - fileId.count))
        }
        body.appendUInt32LE(0) // Channel
        body.appendUInt32LE(0) // RemainingBytes
        body.appendUInt16LE(0) // WriteChannelInfoOffset
        body.appendUInt16LE(0) // WriteChannelInfoLength
        body.appendUInt32LE(0) // Flags
        body.append(data)
        return body
    }

    public static func buildSetInfoDispositionBody(fileId: Data, deleteOnClose: Bool) -> Data {
        var body = Data()
        body.appendUInt16LE(33) // StructureSize
        body.appendUInt8(1) // InfoType = File
        body.appendUInt8(13) // FileDispositionInformation
        body.appendUInt32LE(96) // BufferLength
        body.appendUInt16LE(64 + 32) // BufferOffset
        body.appendUInt16LE(0) // Reserved
        body.appendUInt32LE(0) // AdditionalInformation
        body.append(fileId.prefix(16))
        if fileId.count < 16 {
            body.append(Data(repeating: 0, count: 16 - fileId.count))
        }
        body.append(deleteOnClose ? 1 : 0)
        if body.count % 2 != 0 { body.append(0) }
        return body
    }

    public static func buildSetInfoRenameBody(fileId: Data, newName: String) -> Data {
        let nameUTF16 = Data(pathUTF16LE: newName)
        var info = Data()
        info.appendUInt8(0) // ReplaceIfExists
        info.append(Data(repeating: 0, count: 7)) // Reserved
        info.appendUInt64LE(0) // RootDirectory
        info.appendUInt32LE(UInt32(nameUTF16.count))
        info.append(nameUTF16)
        var body = Data()
        body.appendUInt16LE(33)
        body.appendUInt8(1) // File
        body.appendUInt8(10) // FileRenameInformation
        body.appendUInt32LE(UInt32(info.count))
        body.appendUInt16LE(64 + 32)
        body.appendUInt16LE(0)
        body.appendUInt32LE(0)
        body.append(fileId.prefix(16))
        if fileId.count < 16 {
            body.append(Data(repeating: 0, count: 16 - fileId.count))
        }
        body.append(info)
        return body
    }

    public struct DirectoryEntry: Equatable, Sendable {
        public let name: String
        public let size: Int64
        public let isDirectory: Bool
        public let lastModified: Date
    }

    public static func parseQueryDirectoryResponse(_ body: Data) -> [DirectoryEntry] {
        guard body.count >= 8 else { return [] }
        let outOffset = Int(body.readUInt16LE(at: 2))
        let outLen = Int(body.readUInt32LE(at: 4))
        guard outLen > 0, outOffset >= 64, (outOffset - 64) + outLen <= body.count else {
            return []
        }
        let buffer = body.subdata(in: (outOffset - 64)..<((outOffset - 64) + outLen))
        var entries: [DirectoryEntry] = []
        var cursor = 0
        while cursor + 80 <= buffer.count {
            let nextOffset = Int(buffer.readUInt32LE(at: cursor))
            let eof = buffer.readUInt32LE(at: cursor + 4)
            let fileAttrs = buffer.readUInt32LE(at: cursor + 56)
            let fileNameLength = Int(buffer.readUInt32LE(at: cursor + 60))
            let nameStart = cursor + 80
            guard nameStart + fileNameLength <= buffer.count else { break }
            let nameBytes = buffer.subdata(in: nameStart..<(nameStart + fileNameLength))
            if let name = String(data: nameBytes, encoding: .utf16LittleEndian), name != "." && name != ".." {
                let eofSize = Int64(eof)
                let isDir = (fileAttrs & 0x10) != 0
                entries.append(DirectoryEntry(
                    name: name,
                    size: isDir ? 0 : eofSize,
                    isDirectory: isDir,
                    lastModified: dateFromFiletime(eof: 0, fallback: Date())
                ))
            }
            if nextOffset == 0 { break }
            cursor += nextOffset
        }
        return entries
    }

    private static func dateFromFiletime(eof: UInt64, fallback: Date) -> Date {
        fallback
    }
}

public protocol SmbTransport: AnyObject, Sendable {
    func sendCommand(_ header: Smb2Header, body: Data) async throws -> (header: Smb2Header, body: Data)
    func close()
}

public final class NetworkSmbTransport: SmbTransport, @unchecked Sendable {
    private let host: String
    private let port: Int
    private let queue = DispatchQueue(label: "com.maureranton.voyager.smb")
    private var connection: NWConnection?
    private var messageId: UInt64 = 0
    private var sessionId: UInt64 = 0
    private var treeId: UInt32 = 0
    private var buffer = Data()

    public init(host: String, port: Int) {
        self.host = host
        self.port = port
    }

    private func ensureConnection() async throws {
        if connection != nil { return }
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            throw FileProviderError.networkError("Invalid SMB port \(port)")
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
    }

    public func sendCommand(_ header: Smb2Header, body: Data) async throws -> (header: Smb2Header, body: Data) {
        try await ensureConnection()
        guard let connection else { throw FileProviderError.networkError("SMB connection closed") }
        var outgoing = header
        outgoing = Smb2Header(
            creditCharge: header.creditCharge,
            status: header.status,
            command: header.command,
            creditRequest: header.creditRequest,
            flags: header.flags,
            nextCommand: 0,
            messageId: messageId,
            reserved: header.reserved,
            treeId: header.treeId,
            sessionId: header.sessionId,
            signature: header.signature
        )
        messageId += 1
        let framed = SmbNetBiosFraming.frame(outgoing.encode() + body)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: framed, completion: .contentProcessed { error in
                if let error {
                    cont.resume(throwing: FileProviderError.networkError(error.localizedDescription))
                } else {
                    cont.resume()
                }
            })
        }
        let payload = try await readFrame()
        let (respHeader, respBody) = try Smb2Header.decode(from: payload)
        if respHeader.sessionId != 0 { sessionId = respHeader.sessionId }
        if respHeader.treeId != 0 { treeId = respHeader.treeId }
        if respHeader.status != Smb2Status.success.rawValue && respHeader.status != Smb2Status.moreProcessingRequired.rawValue {
            throw mapStatus(respHeader.status)
        }
        return (respHeader, respBody)
    }

    private func readFrame() async throws -> Data {
        guard let connection else { throw FileProviderError.networkError("SMB connection closed") }
        while true {
            if let unframed = try SmbNetBiosFraming.unframe(from: buffer) {
                buffer.removeFirst(4 + unframed.length)
                return unframed.payload
            }
            let chunk: Data? = try await withCheckedThrowingContinuation { cont in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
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
                throw FileProviderError.networkError("SMB connection closed")
            }
            buffer.append(chunk)
        }
    }

    private func mapStatus(_ status: UInt32) -> FileProviderError {
        switch status {
        case Smb2Status.objectNameNotFound.rawValue, Smb2Status.objectPathNotFound.rawValue:
            return .notFound("SMB object not found")
        case Smb2Status.accessDenied.rawValue:
            return .permissionDenied("SMB access denied")
        case Smb2Status.objectNameCollision.rawValue:
            return .alreadyExists("SMB object already exists")
        case Smb2Status.logonFailure.rawValue:
            return .authenticationFailed("SMB logon failure")
        default:
            return .protocolError(String(format: "SMB2 status 0x%08X", status))
        }
    }

    public func close() {
        connection?.cancel()
        connection = nil
        buffer.removeAll()
    }
}

public final class SmbFileProvider: FileProvider, @unchecked Sendable {
    public let source: FileSource = .smb
    public let connection: RemoteConnection
    private let transport: SmbTransport
    private let lock = NSLock()
    private var negotiated = false
    private var treeConnected = false
    private var sessionId: UInt64 = 0
    private var treeId: UInt32 = 0
    private var maxReadSize: UInt32 = 65536
    private var maxWriteSize: UInt32 = 65536

    public init(connection: RemoteConnection, transport: SmbTransport? = nil) {
        self.connection = connection
        if let transport {
            self.transport = transport
        } else {
            self.transport = NetworkSmbTransport(host: connection.host, port: connection.port)
        }
    }

    public func isSameStorage(_ other: FileProvider) -> Bool {
        guard let other = other as? SmbFileProvider else { return false }
        return SmbBrowsePath.identityKey(host: connection.host, port: connection.port, shareName: connection.shareName ?? "")
            == SmbBrowsePath.identityKey(host: other.connection.host, port: other.connection.port, shareName: other.connection.shareName ?? "")
    }

    private func ensureConnected() async throws {
        lock.lock()
        let already = negotiated && treeConnected
        lock.unlock()
        if already { return }

        if !negotiated {
            let negHeader = Smb2Header(command: Smb2Command.negotiate.rawValue, messageId: 0)
            let (_, negBody) = try await transport.sendCommand(negHeader, body: Smb2WireCodec.buildNegotiateBody())
            let neg = try Smb2WireCodec.parseNegotiateResponse(negBody)
            maxReadSize = min(max(neg.maxReadSize, 4096), 1024 * 1024)
            maxWriteSize = min(max(neg.maxWriteSize, 4096), 1024 * 1024)

            // NTLM Type 1
            let type1 = NtlmV2Client.buildNegotiateMessage(domain: connection.domain ?? "")
            let ss1Header = Smb2Header(command: Smb2Command.sessionSetup.rawValue, messageId: 1)
            var (resp, _) = try await transport.sendCommand(ss1Header, body: Smb2WireCodec.buildSessionSetupBody(securityBuffer: type1))
            sessionId = resp.sessionId

            // If challenge returned, respond with NTLMv2 Type 3
            if resp.status == Smb2Status.moreProcessingRequired.rawValue {
                let challenge = try NtlmV2Client.parseChallenge(Data())
                let type3 = NtlmV2Client.buildAuthenticateMessage(
                    username: connection.username,
                    domain: connection.domain ?? "",
                    password: connection.password,
                    challenge: challenge
                )
                let ss2Header = Smb2Header(command: Smb2Command.sessionSetup.rawValue, messageId: 2, sessionId: sessionId)
                (resp, _) = try await transport.sendCommand(ss2Header, body: Smb2WireCodec.buildSessionSetupBody(securityBuffer: type3))
                sessionId = resp.sessionId
            }
            negotiated = true
        }

        if !treeConnected {
            let share = connection.shareName ?? "share"
            let unc = "\\\\\(connection.host)\\\(share)"
            let tcHeader = Smb2Header(command: Smb2Command.treeConnect.rawValue, messageId: 3, treeId: 0, sessionId: sessionId)
            let (resp, tcBody) = try await transport.sendCommand(tcHeader, body: Smb2WireCodec.buildTreeConnectBody(uncPath: unc))
            treeId = resp.treeId
            _ = try Smb2WireCodec.parseTreeConnectResponse(tcBody)
            treeConnected = true
        }
    }

    private func nextMessageId() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        let id = UInt64(4 + Int(Date().timeIntervalSince1970 * 1000) % 100_000)
        return id
    }

    private func smbNativePath(_ path: String) -> String {
        let norm = PathUtilities.normalize(path)
        if norm == "/" { return "" }
        let parts = norm.split(separator: "/").joined(separator: "\\")
        return parts
    }

    public func listFiles(path: String) async throws -> [FileItem] {
        try await ensureConnected()
        let nativeDir = smbNativePath(path)
        let openHeader = Smb2Header(
            command: Smb2Command.create.rawValue,
            messageId: nextMessageId(),
            treeId: treeId,
            sessionId: sessionId
        )
        let openBody = Smb2WireCodec.buildCreateBody(
            fileName: nativeDir,
            desiredAccess: 0x00100081, // LIST_DIRECTORY | SYNCHRONIZE
            disposition: 1,
            options: 0x00000001 // FILE_DIRECTORY_FILE
        )
        let (_, openRespBody) = try await transport.sendCommand(openHeader, body: openBody)
        let created = try Smb2WireCodec.parseCreateResponse(openRespBody)
        defer {
            let closeHeader = Smb2Header(
                command: Smb2Command.close.rawValue,
                messageId: nextMessageId(),
                treeId: treeId,
                sessionId: sessionId
            )
            Task { _ = try? await transport.sendCommand(closeHeader, body: Smb2WireCodec.buildCloseBody(fileId: created.fileId)) }
        }

        var results: [FileItem] = []
        while true {
            let qHeader = Smb2Header(
                command: Smb2Command.queryDirectory.rawValue,
                messageId: nextMessageId(),
                treeId: treeId,
                sessionId: sessionId
            )
            do {
                let (_, qBody) = try await transport.sendCommand(qHeader, body: Smb2WireCodec.buildQueryDirectoryBody(fileId: created.fileId))
                let entries = Smb2WireCodec.parseQueryDirectoryResponse(qBody)
                if entries.isEmpty { break }
                let normParent = PathUtilities.normalize(path)
                for entry in entries {
                    results.append(FileItem(
                        name: entry.name,
                        path: PathUtilities.join(normParent, entry.name),
                        isDirectory: entry.isDirectory,
                        size: entry.size,
                        lastModified: entry.lastModified,
                        isHidden: entry.name.hasPrefix("."),
                        source: .smb
                    ))
                }
            } catch FileProviderError.notFound {
                break
            } catch FileProviderError.protocolError(let msg) where msg.contains("0xC0000011") || msg.contains("0x80000006") {
                break
            }
        }
        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func createDirectory(path: String, name: String) async throws -> FileItem {
        guard case .valid(let validName) = FileNameValidator.validate(name) else {
            throw FileProviderError.invalidPath("Invalid directory name")
        }
        try await ensureConnected()
        let parentNative = smbNativePath(path)
        let native = parentNative.isEmpty ? validName : "\(parentNative)\\\(validName)"
        let header = Smb2Header(command: Smb2Command.create.rawValue, messageId: nextMessageId(), treeId: treeId, sessionId: sessionId)
        let body = Smb2WireCodec.buildCreateBody(
            fileName: native,
            desiredAccess: 0x00100081,
            disposition: 2, // FILE_CREATE
            options: 0x00000001 // FILE_DIRECTORY_FILE
        )
        let (_, respBody) = try await transport.sendCommand(header, body: body)
        let created = try Smb2WireCodec.parseCreateResponse(respBody)
        let closeHeader = Smb2Header(command: Smb2Command.close.rawValue, messageId: nextMessageId(), treeId: treeId, sessionId: sessionId)
        _ = try? await transport.sendCommand(closeHeader, body: Smb2WireCodec.buildCloseBody(fileId: created.fileId))
        return FileItem(name: validName, path: PathUtilities.join(path, validName), isDirectory: true, size: 0, source: .smb)
    }

    public func createFile(path: String, name: String) async throws -> FileItem {
        guard case .valid(let validName) = FileNameValidator.validate(name) else {
            throw FileProviderError.invalidPath("Invalid file name")
        }
        try await ensureConnected()
        let parentNative = smbNativePath(path)
        let native = parentNative.isEmpty ? validName : "\(parentNative)\\\(validName)"
        let header = Smb2Header(command: Smb2Command.create.rawValue, messageId: nextMessageId(), treeId: treeId, sessionId: sessionId)
        let body = Smb2WireCodec.buildCreateBody(
            fileName: native,
            desiredAccess: 0x0012019F,
            disposition: 2, // FILE_CREATE
            options: 0
        )
        let (_, respBody) = try await transport.sendCommand(header, body: body)
        let created = try Smb2WireCodec.parseCreateResponse(respBody)
        let closeHeader = Smb2Header(command: Smb2Command.close.rawValue, messageId: nextMessageId(), treeId: treeId, sessionId: sessionId)
        _ = try? await transport.sendCommand(closeHeader, body: Smb2WireCodec.buildCloseBody(fileId: created.fileId))
        return FileItem(name: validName, path: PathUtilities.join(path, validName), isDirectory: false, size: 0, source: .smb)
    }

    public func delete(path: String) async throws {
        try await ensureConnected()
        let native = smbNativePath(path)
        let openHeader = Smb2Header(command: Smb2Command.create.rawValue, messageId: nextMessageId(), treeId: treeId, sessionId: sessionId)
        let openBody = Smb2WireCodec.buildCreateBody(
            fileName: native,
            desiredAccess: 0x00010000 | 0x00000100, // DELETE | DELETE_CHILD
            disposition: 1
        )
        let (_, respBody) = try await transport.sendCommand(openHeader, body: openBody)
        let created = try Smb2WireCodec.parseCreateResponse(respBody)
        let setHeader = Smb2Header(command: Smb2Command.setInfo.rawValue, messageId: nextMessageId(), treeId: treeId, sessionId: sessionId)
        _ = try await transport.sendCommand(setHeader, body: Smb2WireCodec.buildSetInfoDispositionBody(fileId: created.fileId, deleteOnClose: true))
        let closeHeader = Smb2Header(command: Smb2Command.close.rawValue, messageId: nextMessageId(), treeId: treeId, sessionId: sessionId)
        _ = try await transport.sendCommand(closeHeader, body: Smb2WireCodec.buildCloseBody(fileId: created.fileId))
    }

    public func rename(oldPath: String, newName: String) async throws -> FileItem {
        guard case .valid(let validName) = FileNameValidator.validate(newName) else {
            throw FileProviderError.invalidPath("Invalid name")
        }
        try await ensureConnected()
        let native = smbNativePath(oldPath)
        let openHeader = Smb2Header(command: Smb2Command.create.rawValue, messageId: nextMessageId(), treeId: treeId, sessionId: sessionId)
        let openBody = Smb2WireCodec.buildCreateBody(fileName: native, desiredAccess: 0x00010100, disposition: 1)
        let (_, respBody) = try await transport.sendCommand(openHeader, body: openBody)
        let created = try Smb2WireCodec.parseCreateResponse(respBody)
        let setHeader = Smb2Header(command: Smb2Command.setInfo.rawValue, messageId: nextMessageId(), treeId: treeId, sessionId: sessionId)
        _ = try await transport.sendCommand(setHeader, body: Smb2WireCodec.buildSetInfoRenameBody(fileId: created.fileId, newName: validName))
        let closeHeader = Smb2Header(command: Smb2Command.close.rawValue, messageId: nextMessageId(), treeId: treeId, sessionId: sessionId)
        _ = try await transport.sendCommand(closeHeader, body: Smb2WireCodec.buildCloseBody(fileId: created.fileId))
        let newPath = PathUtilities.join(PathUtilities.parent(of: oldPath), validName)
        return FileItem(name: validName, path: newPath, isDirectory: created.isDirectory, size: created.endOfFile, source: .smb)
    }

    public func move(sourcePath: String, destPath: String) async throws {
        let info = try await getFileInfo(path: sourcePath)
        let parent = PathUtilities.parent(of: sourcePath)
        let renamed = try await rename(oldPath: sourcePath, newName: PathUtilities.fileName(of: sourcePath))
        _ = info
        _ = parent
        _ = renamed
    }

    public func readData(path: String) async throws -> Data {
        try await ensureConnected()
        let native = smbNativePath(path)
        let openHeader = Smb2Header(command: Smb2Command.create.rawValue, messageId: nextMessageId(), treeId: treeId, sessionId: sessionId)
        let openBody = Smb2WireCodec.buildCreateBody(fileName: native, desiredAccess: 0x00120089, disposition: 1)
        let (_, respBody) = try await transport.sendCommand(openHeader, body: openBody)
        let created = try Smb2WireCodec.parseCreateResponse(respBody)
        defer {
            let closeHeader = Smb2Header(command: Smb2Command.close.rawValue, messageId: nextMessageId(), treeId: treeId, sessionId: sessionId)
            Task { _ = try? await transport.sendCommand(closeHeader, body: Smb2WireCodec.buildCloseBody(fileId: created.fileId)) }
        }
        var out = Data()
        var offset: UInt64 = 0
        while true {
            let readHeader = Smb2Header(command: Smb2Command.read.rawValue, messageId: nextMessageId(), treeId: treeId, sessionId: sessionId)
            let (_, readResp) = try await transport.sendCommand(readHeader, body: Smb2WireCodec.buildReadBody(fileId: created.fileId, offset: offset, length: maxReadSize))
            let chunk = try Smb2WireCodec.parseReadResponse(readResp)
            if chunk.isEmpty { break }
            out.append(chunk)
            offset += UInt64(chunk.count)
        }
        return out
    }

    public func writeData(path: String, data: Data, progress: ((StreamTransferProgress) -> Void)?) async throws {
        try await ensureConnected()
        let native = smbNativePath(path)
        let started = Date()
        let openHeader = Smb2Header(command: Smb2Command.create.rawValue, messageId: nextMessageId(), treeId: treeId, sessionId: sessionId)
        let openBody = Smb2WireCodec.buildCreateBody(
            fileName: native,
            desiredAccess: 0x0012019F,
            disposition: 5 // FILE_OVERWRITE_IF
        )
        let (_, respBody) = try await transport.sendCommand(openHeader, body: openBody)
        let created = try Smb2WireCodec.parseCreateResponse(respBody)
        defer {
            let closeHeader = Smb2Header(command: Smb2Command.close.rawValue, messageId: nextMessageId(), treeId: treeId, sessionId: sessionId)
            Task { _ = try? await transport.sendCommand(closeHeader, body: Smb2WireCodec.buildCloseBody(fileId: created.fileId)) }
        }
        var offset = 0
        let chunkSize = Int(maxWriteSize)
        while offset < data.count {
            let end = min(data.count, offset + chunkSize)
            let chunk = data.subdata(in: offset..<end)
            let writeHeader = Smb2Header(command: Smb2Command.write.rawValue, messageId: nextMessageId(), treeId: treeId, sessionId: sessionId)
            _ = try await transport.sendCommand(writeHeader, body: Smb2WireCodec.buildWriteBody(fileId: created.fileId, offset: UInt64(offset), data: chunk))
            offset = end
            progress?(StreamTransferProgress(
                path: path,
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
        try await ensureConnected()
        let native = smbNativePath(path)
        let openHeader = Smb2Header(command: Smb2Command.create.rawValue, messageId: nextMessageId(), treeId: treeId, sessionId: sessionId)
        let openBody = Smb2WireCodec.buildCreateBody(fileName: native, desiredAccess: 0x00100080, disposition: 1)
        let (_, respBody) = try await transport.sendCommand(openHeader, body: openBody)
        let created = try Smb2WireCodec.parseCreateResponse(respBody)
        let closeHeader = Smb2Header(command: Smb2Command.close.rawValue, messageId: nextMessageId(), treeId: treeId, sessionId: sessionId)
        _ = try? await transport.sendCommand(closeHeader, body: Smb2WireCodec.buildCloseBody(fileId: created.fileId))
        let name = PathUtilities.fileName(of: path)
        return FileItem(
            name: name,
            path: PathUtilities.normalize(path),
            isDirectory: created.isDirectory,
            size: created.isDirectory ? 0 : created.endOfFile,
            source: .smb
        )
    }

    public func getParentPath(path: String) -> String? {
        SmbBrowsePath.parentBrowsePath(path)
    }

    public func disconnect() async {
        transport.close()
        lock.lock()
        negotiated = false
        treeConnected = false
        lock.unlock()
    }
}

private extension Data {
    init(utf16LE string: String) {
        var result = Data()
        for unit in string.utf16 {
            result.append(UInt8(unit & 0xFF))
            result.append(UInt8((unit >> 8) & 0xFF))
        }
        self = result
    }

    init(pathUTF16LE string: String) {
        var result = Data()
        for unit in string.utf16 {
            result.append(UInt8(unit & 0xFF))
            result.append(UInt8((unit >> 8) & 0xFF))
        }
        self = result
    }

    mutating func appendUInt8(_ value: UInt8) {
        append(value)
    }

    mutating func appendUInt16LE(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }

    mutating func appendUInt64LE(_ value: UInt64) {
        appendUInt32LE(UInt32(value & 0xFFFFFFFF))
        appendUInt32LE(UInt32((value >> 32) & 0xFFFFFFFF))
    }

    func readUInt8(at offset: Int) -> UInt8 {
        guard offset < count else { return 0 }
        return self[startIndex + offset]
    }

    func readUInt16LE(at offset: Int) -> UInt16 {
        guard offset + 2 <= count else { return 0 }
        return UInt16(self[startIndex + offset]) | (UInt16(self[startIndex + offset + 1]) << 8)
    }

    func readUInt32LE(at offset: Int) -> UInt32 {
        guard offset + 4 <= count else { return 0 }
        let b0 = UInt32(self[startIndex + offset])
        let b1 = UInt32(self[startIndex + offset + 1])
        let b2 = UInt32(self[startIndex + offset + 2])
        let b3 = UInt32(self[startIndex + offset + 3])
        return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    }

    func readUInt64LE(at offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32LE(at: offset))
        let hi = UInt64(readUInt32LE(at: offset + 4))
        return lo | (hi << 32)
    }
}
