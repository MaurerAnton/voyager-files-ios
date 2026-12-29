// SPDX-License-Identifier: GPL-3.0-only

import XCTest
@testable import VoyagerCore

private final class MockWebDavTransport: WebDavHTTPTransport, @unchecked Sendable {
    var requests: [WebDavHTTPRequest] = []
    var respond: (WebDavHTTPRequest) -> WebDavHTTPResponse

    init(respond: @escaping (WebDavHTTPRequest) -> WebDavHTTPResponse) {
        self.respond = respond
    }

    func send(_ request: WebDavHTTPRequest) async throws -> WebDavHTTPResponse {
        requests.append(request)
        return respond(request)
    }
}

private final class MockFtpControlTransport: FtpControlTransport, @unchecked Sendable {
    final class MockDataConn: FtpDataConnection, @unchecked Sendable {
        var written = Data()
        var readPayload: Data
        var closed = false
        init(readPayload: Data) { self.readPayload = readPayload }
        func write(_ data: Data) async throws { written.append(data) }
        func readAll() async throws -> Data { readPayload }
        func closeWrite() {}
        func close() { closed = true }
    }

    var commands: [String] = []
    var dataToRead: Data
    var handler: (String) -> FtpReply
    var lastDataConn: MockDataConn?

    init(dataToRead: Data = Data(), handler: @escaping (String) -> FtpReply) {
        self.dataToRead = dataToRead
        self.handler = handler
    }

    func connect(host: String, port: Int, useTls: Bool) async throws {}
    func sendCommand(_ line: String) async throws -> FtpReply {
        commands.append(line)
        return handler(line)
    }
    func readMultilineReply() async throws -> FtpReply { FtpReply(code: 226, lines: ["Transfer complete"]) }
    func openDataConnection(host: String, port: Int) async throws -> FtpDataConnection {
        let conn = MockDataConn(readPayload: dataToRead)
        lastDataConn = conn
        return conn
    }
    func close() {}
}

private final class MockSftpTransport: SftpTransport, @unchecked Sendable {
    var frames: [Data] = []
    var responder: (Data) -> Data

    init(responder: @escaping (Data) -> Data) {
        self.responder = responder
    }

    func exchangeSftpPacket(_ frame: Data) async throws -> Data {
        frames.append(frame)
        let length = (Int(frame[0]) << 24) | (Int(frame[1]) << 16) | (Int(frame[2]) << 8) | Int(frame[3])
        let body = frame.subdata(in: 4..<(4 + length))
        return responder(body)
    }
    func close() {}
}

private final class MockSmbTransport: SmbTransport, @unchecked Sendable {
    var sentCommands: [(UInt16, Data)] = []

    func sendCommand(_ header: Smb2Header, body: Data) async throws -> (header: Smb2Header, body: Data) {
        sentCommands.append((header.command, body))
        switch header.command {
        case Smb2Command.negotiate.rawValue:
            var b = Data(repeating: 0, count: 64)
            b.replaceSubrange(2..<4, with: [0x01, 0x00])
            b.replaceSubrange(4..<6, with: [0x10, 0x02]) // 0x0210
            // maxReadSize at 32 = 65536
            b.replaceSubrange(32..<36, with: [0x00, 0x00, 0x01, 0x00])
            return (Smb2Header(status: 0, command: header.command, messageId: header.messageId), b)
        case Smb2Command.sessionSetup.rawValue:
            let resp = Smb2Header(status: 0, command: header.command, messageId: header.messageId, sessionId: 0x11223344)
            var b = Data(repeating: 0, count: 8)
            b.replaceSubrange(4..<6, with: [0x40, 0x00])
            return (resp, b)
        case Smb2Command.treeConnect.rawValue:
            var b = Data(repeating: 0, count: 16)
            b.replaceSubrange(12..<16, with: [0x01, 0x00, 0x00, 0x00])
            let resp = Smb2Header(status: 0, command: header.command, messageId: header.messageId, treeId: 77, sessionId: 0x11223344)
            return (resp, b)
        case Smb2Command.create.rawValue:
            var b = Data(repeating: 0, count: 88)
            b.replaceSubrange(48..<56, with: [0x00, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]) // eof 16384
            b.replaceSubrange(64..<66, with: [0xAA, 0xBB])
            let resp = Smb2Header(status: 0, command: header.command, messageId: header.messageId, treeId: 77, sessionId: 0x11223344)
            return (resp, b)
        default:
            let resp = Smb2Header(status: 0, command: header.command, messageId: header.messageId, treeId: 77, sessionId: 0x11223344)
            return (resp, Data(repeating: 0, count: 16))
        }
    }
    func close() {}
}

final class RemoteProtocolClientTests: XCTestCase {
    // MARK: - WebDAV

    func testWebDavMultistatusParserAndListFiles() async throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:multistatus xmlns:d="DAV:">
          <d:response>
            <d:href>/dav/</d:href>
            <d:propstat><d:prop><d:displayname>dav</d:displayname><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat>
          </d:response>
          <d:response>
            <d:href>/dav/Notes/</d:href>
            <d:propstat><d:prop><d:displayname>Notes</d:displayname><d:resourcetype><d:collection/></d:resourcetype><d:getlastmodified>Mon, 01 Jan 2024 12:00:00 GMT</d:getlastmodified></d:prop></d:propstat>
          </d:response>
          <d:response>
            <d:href>/dav/hello.txt</d:href>
            <d:propstat><d:prop><d:displayname>hello.txt</d:displayname><d:getcontentlength>42</d:getcontentlength><d:getlastmodified>Tue, 02 Jan 2024 12:00:00 GMT</d:getlastmodified></d:prop></d:propstat>
          </d:response>
        </d:multistatus>
        """
        let transport = MockWebDavTransport { request in
            if request.method == "PUT" && request.url.path.hasSuffix("new.txt") {
                return WebDavHTTPResponse(statusCode: 201)
            }
            if request.method == "MKCOL" {
                return WebDavHTTPResponse(statusCode: 201)
            }
            if request.method == "DELETE" {
                return WebDavHTTPResponse(statusCode: 204)
            }
            return WebDavHTTPResponse(statusCode: 207, body: Data(xml.utf8))
        }
        let conn = RemoteConnection(
            name: "Dav",
            connectionProtocol: .webdav,
            host: "dav.example.com",
            port: 443,
            useTls: true,
            username: "alice",
            password: "secret",
            remotePath: "/dav"
        )
        let provider = WebDavFileProvider(connection: conn, transport: transport)

        let items = try await provider.listFiles(path: "/")
        XCTAssertEqual(items.map(\.name), ["hello.txt", "Notes"])
        XCTAssertEqual(items.first(where: { $0.name == "hello.txt" })?.size, 42)
        XCTAssertTrue(items.first(where: { $0.name == "Notes" })?.isDirectory ?? false)
        XCTAssertEqual(transport.requests.first?.headers["Authorization"], WebDavAuthHelper.basicHeader(username: "alice", password: "secret"))

        let createdDir = try await provider.createDirectory(path: "/", name: "Uploads")
        XCTAssertTrue(createdDir.isDirectory)
        try await provider.writeData(path: "/new.txt", data: Data("abc".utf8), progress: nil)
        try await provider.delete(path: "/new.txt")
    }

    func testWebDavDigestAuthChallengeAndRangeSource() async throws {
        let transport = MockWebDavTransport { request in
            if request.headers["Authorization"]?.hasPrefix("Digest ") == true {
                return WebDavHTTPResponse(
                    statusCode: 206,
                    headers: ["Content-Range": "bytes 0-0/4096", "Content-Type": "image/png"],
                    body: Data([0x89])
                )
            }
            return WebDavHTTPResponse(
                statusCode: 401,
                headers: ["WWW-Authenticate": "Digest realm=\"Voyager\", nonce=\"deadbeef\", qop=\"auth\""]
            )
        }
        let conn = RemoteConnection(
            name: "DigestDav",
            connectionProtocol: .webdav,
            host: "digest.example.com",
            port: 443,
            useTls: true,
            username: "bob",
            password: "pw"
        )
        let provider = WebDavFileProvider(connection: conn, transport: transport)
        let data = try await provider.readRange(path: "/img.png", offset: 0, length: 1)
        XCTAssertEqual(data, Data([0x89]))
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertTrue(transport.requests[1].headers["Authorization"]?.hasPrefix("Digest ") ?? false)
        XCTAssertTrue(transport.requests[1].headers["Authorization"]?.contains("username=\"bob\"") ?? false)

        let rangeSource = WebDavRangeSource(url: URL(string: "https://digest.example.com/img.png")!, username: "bob", password: "pw", transport: transport)
        let meta = try await rangeSource.probe()
        XCTAssertEqual(meta.contentLength, 4096)
        XCTAssertTrue(meta.supportsRange)
        XCTAssertEqual(meta.contentType, "image/png")
    }

    // MARK: - FTP

    func testFtpReplyAndListParsers() {
        let multi = FtpReplyParser.parseMultiline("220-Welcome\r\n220 Ready\r\n")
        XCTAssertEqual(multi?.code, 220)
        XCTAssertEqual(multi?.lines, ["Welcome", "Ready"])

        let mlsd = """
        type=file;size=1024;modify=20240101120000; notes.txt
        type=dir;modify=20240102083000; Documents
        """
        let mlsdEntries = FtpListParser.parseMLSD(mlsd)
        XCTAssertEqual(mlsdEntries.count, 2)
        XCTAssertFalse(mlsdEntries[0].isDirectory)
        XCTAssertEqual(mlsdEntries[0].size, 1024)
        XCTAssertTrue(mlsdEntries[1].isDirectory)

        let list = """
        drwxr-xr-x 2 alice staff 4096 Jan 15 10:30 Photos
        -rw-r--r-- 1 alice staff 2048 Jan 15 2024 readme.md
        01-15-24  03:04PM       <DIR>          WindowsDir
        """
        let listEntries = FtpListParser.parseLIST(list)
        XCTAssertEqual(listEntries.count, 3)
        XCTAssertTrue(listEntries[0].isDirectory)
        XCTAssertEqual(listEntries[1].size, 2048)

        XCTAssertEqual(FtpPassiveAddress.parsePASV("227 Entering Passive Mode (10,0,0,1,195,80)")?.host, "10.0.0.1")
        XCTAssertEqual(FtpPassiveAddress.parsePASV("227 Entering Passive Mode (10,0,0,1,195,80)")?.port, 50000)
        XCTAssertEqual(FtpPassiveAddress.parseEPSV("229 Entering Extended Passive Mode (|||2121|)") , 2121)

        let features = FtpServerFeatures.parse([" MLSD", " MLST type*;size*;", " UTF8", " AUTH TLS"])
        XCTAssertTrue(features.supportsMLSD)
        XCTAssertTrue(features.supportsMLST)
        XCTAssertTrue(features.supportsUTF8)
        XCTAssertTrue(features.supportsTLS)
    }

    func testFtpFileProviderWorkflow() async throws {
        let mlsdListing = "type=file;size=12;modify=20240101120000; hello.txt\ntype=dir;modify=20240101120000; Sub"
        let mock = MockFtpControlTransport(dataToRead: Data(mlsdListing.utf8)) { cmd in
            if cmd.hasPrefix("USER ") { return FtpReply(code: 331, lines: ["Password required"]) }
            if cmd.hasPrefix("PASS ") { return FtpReply(code: 230, lines: ["Logged in"]) }
            if cmd == "FEAT" { return FtpReply(code: 211, lines: ["MLSD", "MLST", "EPSV"]) }
            if cmd == "TYPE I" { return FtpReply(code: 200, lines: ["OK"]) }
            if cmd.hasPrefix("EPSV") { return FtpReply(code: 229, lines: ["Entering EPSV (|||2121|)"]) }
            if cmd.hasPrefix("MLSD") { return FtpReply(code: 150, lines: ["Opening data"]) }
            if cmd.hasPrefix("MKD ") { return FtpReply(code: 257, lines: ["Created"]) }
            if cmd.hasPrefix("RNFR ") { return FtpReply(code: 350, lines: ["Ready"]) }
            if cmd.hasPrefix("RNTO ") { return FtpReply(code: 250, lines: ["Renamed"]) }
            if cmd.hasPrefix("DELE ") { return FtpReply(code: 250, lines: ["Deleted"]) }
            if cmd.hasPrefix("STOR ") { return FtpReply(code: 150, lines: ["Ready for transfer"]) }
            return FtpReply(code: 200, lines: ["OK"])
        }
        let conn = RemoteConnection(name: "FTP", connectionProtocol: .ftp, host: "ftp.example.com", port: 21, username: "u", password: "p")
        let provider = FtpFileProvider(connection: conn, transport: mock)

        let listed = try await provider.listFiles(path: "/pub")
        XCTAssertEqual(listed.map(\.name), ["hello.txt", "Sub"])
        let listedDir = try await provider.createDirectory(path: "/pub", name: "NewDir")
        XCTAssertEqual(listedDir.path, "/pub/NewDir")
        try await provider.writeData(path: "/pub/upload.txt", data: Data("hello ftp".utf8), progress: nil)
        XCTAssertEqual(mock.lastDataConn?.written, Data("hello ftp".utf8))
        let renamed = try await provider.rename(oldPath: "/pub/upload.txt", newName: "upload2.txt")
        XCTAssertEqual(renamed.name, "upload2.txt")
        try await provider.delete(path: "/pub/upload2.txt")
    }

    // MARK: - SFTP & SSH

    func testSshPacketFramingAndKeyGeneration() throws {
        var state = SshEncryptionState()
        state.macName = "hmac-sha2-256"
        state.macKey = Data(repeating: 0x42, count: 32)
        state.encrypted = true

        let payload = Data("hello-ssh-world".utf8)
        let encoded = SshPacketCodec.encode(payload: payload, state: &state)
        var buffer = encoded
        let decoded = try SshPacketCodec.decode(from: &buffer, state: &state)
        XCTAssertEqual(decoded, payload)
        XCTAssertTrue(buffer.isEmpty)

        // Tampered MAC must fail
        var tampered = encoded
        tampered[tampered.count - 1] ^= 0xFF
        var buffer2 = tampered
        XCTAssertThrowsError(try SshPacketCodec.decode(from: &buffer2, state: &state))

        let kex = SshKexInitMessage.createDefault()
        let parsed = try SshKexInitMessage.parsePayload(kex.encodePayload())
        XCTAssertEqual(parsed.kexAlgorithms, kex.kexAlgorithms)
        XCTAssertEqual(parsed.serverHostKeyAlgorithms, kex.serverHostKeyAlgorithms)

        let generated = SshKeyGenerator.generateEd25519()
        XCTAssertTrue(generated.publicKeyOpenSSH.hasPrefix("ssh-ed25519 "))
        XCTAssertTrue(generated.fingerprintSHA256.hasPrefix("SHA256:"))

        let block = ChaCha20Cipher.block(key: Data(repeating: 0, count: 32), counter: 0, nonce: Data(repeating: 0, count: 12))
        XCTAssertEqual(block.count, 64)
        let xorRoundTrip = ChaCha20Cipher.xor(key: Data(repeating: 7, count: 32), counter: 10, nonce: Data(repeating: 3, count: 12), input: Data("abcdef1234567890".utf8))
        let xorBack = ChaCha20Cipher.xor(key: Data(repeating: 7, count: 32), counter: 10, nonce: Data(repeating: 3, count: 12), input: xorRoundTrip)
        XCTAssertEqual(String(decoding: xorBack, as: UTF8.self), "abcdef1234567890")
    }

    func testSftpFileProviderOverMockTransport() async throws {
        let dirHandle = Data([0x01, 0x02])
        let fileHandle = Data([0x03, 0x04])
        let fileBytes = Data("sftp-payload-data".utf8)

        let mock = MockSftpTransport { reqBody in
            var reader = SshBinaryReader(reqBody)
            let type = (try? reader.readUInt8()) ?? 0
            switch type {
            case SftpWireCodec.fxpOpen:
                let id = (try? reader.readUInt32()) ?? 1
                let path = (try? reader.readString()) ?? ""
                let handle = path.contains(".") ? fileHandle : dirHandle
                var w = SshBinaryWriter()
                w.writeUInt8(SftpWireCodec.fxHandle)
                w.writeUInt32(id)
                w.writeStringData(handle)
                return w.data
            case SftpWireCodec.fxpOpendir:
                let id = (try? reader.readUInt32()) ?? 1
                var w = SshBinaryWriter()
                w.writeUInt8(SftpWireCodec.fxHandle)
                w.writeUInt32(id)
                w.writeStringData(dirHandle)
                return w.data
            case SftpWireCodec.fxpReaddir:
                let id = (try? reader.readUInt32()) ?? 1
                var w = SshBinaryWriter()
                w.writeUInt8(SftpWireCodec.fxpName)
                w.writeUInt32(id)
                w.writeUInt32(2)
                w.writeString("notes.txt")
                w.writeString("-rw-r--r-- 1 user group 17 Jan 1 2024 notes.txt")
                var attrs = SftpAttributes()
                attrs.flags = SftpAttributes.flagSize | SftpAttributes.flagPermissions | SftpAttributes.flagTimes
                attrs.size = 17
                attrs.permissions = 0o100644
                attrs.mtime = 1_700_000_000
                attrs.encode(to: &w)
                w.writeString("Docs")
                w.writeString("drwxr-xr-x 2 user group 4096 Jan 1 2024 Docs")
                var dirAttrs = SftpAttributes()
                dirAttrs.flags = SftpAttributes.flagSize | SftpAttributes.flagPermissions
                dirAttrs.permissions = 0o040755
                dirAttrs.encode(to: &w)
                return w.data
            case SftpWireCodec.fxpStat:
                let id = (try? reader.readUInt32()) ?? 1
                let path = (try? reader.readString()) ?? ""
                var w = SshBinaryWriter()
                if path.contains("missing") {
                    w.writeUInt8(SftpWireCodec.fxpStatus)
                    w.writeUInt32(id)
                    w.writeUInt32(SftpStatus.noSuchFile.rawValue)
                    w.writeString("No such file")
                    return w.data
                }
                w.writeUInt8(SftpWireCodec.fxpAttrs)
                w.writeUInt32(id)
                var attrs = SftpAttributes()
                attrs.flags = SftpAttributes.flagSize | SftpAttributes.flagPermissions | SftpAttributes.flagTimes
                attrs.size = Int64(fileBytes.count)
                attrs.permissions = 0o100644
                attrs.mtime = 1_700_000_000
                attrs.encode(to: &w)
                return w.data
            case SftpWireCodec.fxpRead:
                let id = (try? reader.readUInt32()) ?? 1
                let offset = (try? reader.readUInt64()) ?? 0
                let len = (try? reader.readUInt32()) ?? 0
                var w = SshBinaryWriter()
                let start = Int(offset)
                let remaining = max(0, fileBytes.count - start)
                let take = min(remaining, Int(len))
                if take > 0 {
                    w.writeUInt8(SftpWireCodec.fxpData)
                    w.writeUInt32(id)
                    w.writeStringData(fileBytes.subdata(in: start..<(start + take)))
                } else {
                    w.writeUInt8(SftpWireCodec.fxpStatus)
                    w.writeUInt32(id)
                    w.writeUInt32(SftpStatus.eof.rawValue)
                }
                return w.data
            default:
                let id = (try? reader.readUInt32()) ?? 1
                var w = SshBinaryWriter()
                w.writeUInt8(SftpWireCodec.fxpStatus)
                w.writeUInt32(id)
                w.writeUInt32(SftpStatus.ok.rawValue)
                return w.data
            }
        }

        let conn = RemoteConnection(name: "SFTP", connectionProtocol: .sftp, host: "sftp.example.com", port: 22, username: "u", password: "p")
        let provider = SftpFileProvider(connection: conn, transport: mock)

        let items = try await provider.listFiles(path: "/")
        XCTAssertEqual(items.map(\.name), ["Docs", "notes.txt"])
        XCTAssertTrue(items[0].isDirectory)
        XCTAssertFalse(items[1].isDirectory)
        XCTAssertEqual(items[1].size, 17)

        let info = try await provider.getFileInfo(path: "/notes.txt")
        XCTAssertEqual(info.size, 17)
        let missingExists = try await provider.exists(path: "/missing")
        XCTAssertFalse(missingExists)

        let data = try await provider.readData(path: "/notes.txt")
        XCTAssertEqual(data, fileBytes)
        let dir = try await provider.createDirectory(path: "/", name: "NewDir")
        XCTAssertTrue(dir.isDirectory)
    }

    // MARK: - SMB2 / NTLMv2

    func testSmb2HeaderNetBiosNtlmV2AndProvider() async throws {
        let header = Smb2Header(command: Smb2Command.negotiate.rawValue, messageId: 42, treeId: 7, sessionId: 99)
        let encoded = header.encode()
        let decoded = try Smb2Header.decode(from: encoded + Data([1, 2, 3]))
        XCTAssertEqual(decoded.header.command, Smb2Command.negotiate.rawValue)
        XCTAssertEqual(decoded.header.messageId, 42)
        XCTAssertEqual(decoded.header.sessionId, 99)
        XCTAssertEqual(decoded.body, Data([1, 2, 3]))

        let framed = SmbNetBiosFraming.frame(encoded)
        let unframed = try SmbNetBiosFraming.unframe(from: framed)
        XCTAssertEqual(unframed?.payload, encoded)

        let type1 = NtlmV2Client.buildNegotiateMessage()
        XCTAssertEqual(type1.prefix(8), Data([0x4E, 0x54, 0x4C, 0x4D, 0x53, 0x53, 0x50, 0x00]))

        var type2 = Data([0x4E, 0x54, 0x4C, 0x4D, 0x53, 0x53, 0x50, 0x00])
        type2.appendUInt32LE(2)
        type2.append(Data(repeating: 0, count: 12))
        type2.append(Data(repeating: 0x11, count: 8)) // challenge at offset 24
        type2.append(Data(repeating: 0, count: 8))
        let challenge = try NtlmV2Client.parseChallenge(type2)
        XCTAssertEqual(challenge.serverChallenge, Data(repeating: 0x11, count: 8))

        let type3 = NtlmV2Client.buildAuthenticateMessage(
            username: "alice",
            domain: "WORKGROUP",
            password: "password123",
            challenge: challenge
        )
        XCTAssertGreaterThan(type3.count, 64)
        XCTAssertEqual(type3.prefix(8), Data([0x4E, 0x54, 0x4C, 0x4D, 0x53, 0x53, 0x50, 0x00]))

        let nameEncoded = SmbShareDiscovery.encodeNetBiosName("VOYAGER", suffix: 0x20)
        let nameDecoded = SmbShareDiscovery.decodeNetBiosName(nameEncoded)
        XCTAssertEqual(nameDecoded, "VOYAGER")

        XCTAssertEqual(SmbBrowsePath.normalize(shareName: "Public", path: "/Docs/2024"), "\\\\Public\\Docs\\2024")
        XCTAssertEqual(SmbBrowsePath.parentBrowsePath("/Docs/2024"), "/Docs")

        let mock = MockSmbTransport()
        let conn = RemoteConnection(
            name: "NAS",
            connectionProtocol: .smb,
            host: "192.168.1.20",
            port: 445,
            username: "alice",
            password: "secret",
            remotePath: "/",
            shareName: "Public"
        )
        let provider = SmbFileProvider(connection: conn, transport: mock)
        let createdDir = try await provider.createDirectory(path: "/", name: "Media")
        XCTAssertTrue(createdDir.isDirectory)
        let info = try await provider.getFileInfo(path: "/Media")
        XCTAssertFalse(info.isDirectory)
        XCTAssertEqual(mock.sentCommands.map(\.0), [
            Smb2Command.negotiate.rawValue,
            Smb2Command.sessionSetup.rawValue,
            Smb2Command.treeConnect.rawValue,
            Smb2Command.create.rawValue,
            Smb2Command.close.rawValue,
            Smb2Command.create.rawValue,
            Smb2Command.close.rawValue,
        ])
    }
}

private extension Data {
    mutating func appendUInt32LE(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}
