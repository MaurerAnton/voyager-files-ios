// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import Network

public struct FtpReply: Equatable, Sendable {
    public let code: Int
    public let lines: [String]

    public var isPositivePreliminary: Bool { (100...199).contains(code) }
    public var isPositiveCompletion: Bool { (200...299).contains(code) }
    public var isPositiveIntermediate: Bool { (300...399).contains(code) }
    public var isTransientNegative: Bool { (400...499).contains(code) }
    public var isPermanentNegative: Bool { (500...599).contains(code) }
    public var message: String { lines.joined(separator: "\n") }
}

public enum FtpReplyParser {
    public static func parseMultiline(_ text: String) -> FtpReply? {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter { !$0.isEmpty }
        guard let first = lines.first, first.count >= 3,
              let code = Int(first.prefix(3)) else {
            return nil
        }
        var collected: [String] = []
        for line in lines {
            guard line.count >= 3, Int(line.prefix(3)) == code else { continue }
            let rest: String
            if line.count > 4 {
                rest = String(line.dropFirst(4))
            } else if line.count == 4 {
                rest = String(line.dropFirst(3))
            } else {
                rest = ""
            }
            collected.append(rest)
            if line.count > 3, line[line.index(line.startIndex, offsetBy: 3)] == " " {
                return FtpReply(code: code, lines: collected)
            }
        }
        return nil
    }
}

public struct FtpEntry: Equatable, Sendable {
    public let name: String
    public let isDirectory: Bool
    public let size: Int64
    public let lastModified: Date?
    public let owner: String?
    public let permissions: String?

    public init(
        name: String,
        isDirectory: Bool,
        size: Int64,
        lastModified: Date?,
        owner: String? = nil,
        permissions: String? = nil
    ) {
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.lastModified = lastModified
        self.owner = owner
        self.permissions = permissions
    }

    public func toFileItem(path: String, source: FileSource = .ftp) -> FileItem {
        let trimmedPath = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        let finalName = name.isEmpty ? PathUtilities.fileName(of: trimmedPath) : name
        return FileItem(
            name: finalName,
            path: trimmedPath,
            isDirectory: isDirectory,
            size: isDirectory ? 0 : size,
            lastModified: lastModified ?? Date(),
            isHidden: finalName.hasPrefix("."),
            permissions: permissions,
            owner: owner,
            source: source
        )
    }
}

public enum FtpListParser {
    public static func parseMLSD(_ text: String) -> [FtpEntry] {
        var results: [FtpEntry] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            guard let spaceIdx = line.firstIndex(of: " ") else { continue }
            let factsPart = String(line[..<spaceIdx])
            let namePart = String(line[line.index(after: spaceIdx)...])
            if namePart.isEmpty || namePart == "." || namePart == ".." { continue }
            var facts: [String: String] = [:]
            for token in factsPart.split(separator: ";") {
                let pair = token.split(separator: "=", maxSplits: 1)
                if pair.count == 2 {
                    facts[pair[0].lowercased()] = pair[1].lowercased()
                }
            }
            let typeFact = facts["type"] ?? "file"
            let isDir = typeFact == "dir" || typeFact == "cdir" || typeFact == "pdir"
            let size = Int64(facts["size"] ?? "0") ?? 0
            let modDate = facts["modify"].flatMap(parseMLSDTimestamp)
            results.append(FtpEntry(
                name: namePart,
                isDirectory: isDir,
                size: isDir ? 0 : size,
                lastModified: modDate,
                owner: facts["unix.owner"],
                permissions: facts["unix.mode"]
            ))
        }
        return results
    }

    public static func parseLIST(_ text: String) -> [FtpEntry] {
        var results: [FtpEntry] = []
        let calendar = Calendar(identifier: .gregorian)
        let now = Date()
        let currentYear = calendar.component(.year, from: now)

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            let tokens = line.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: true).map(String.init)
            if tokens.count >= 9, tokens[0].count >= 10 {
                let perms = tokens[0]
                let isDir = perms.hasPrefix("d")
                let isLink = perms.hasPrefix("l")
                let size = Int64(tokens[4]) ?? 0
                let owner = tokens[2]
                let dateToken = tokens[5]
                let timeOrYear = tokens[6]
                let monthIndex = tokens[7]
                let dayIndex = tokens[8]
                let name = tokens[9]
                if isLink || name == "." || name == ".." { continue }
                let date = parseUnixListDate(month: monthIndex, day: dayIndex, timeOrYear: timeOrYear, yearFallback: currentYear)
                results.append(FtpEntry(
                    name: name,
                    isDirectory: isDir,
                    size: isDir ? 0 : size,
                    lastModified: date ?? now,
                    owner: owner,
                    permissions: perms
                ))
            } else if tokens.count >= 4 {
                // MS-DOS / Windows FTP LIST format: 01-02-26  03:04PM       <DIR>          dirname
                if let dirIndex = tokens.firstIndex(where: { $0.uppercased() == "<DIR>" }),
                   dirIndex + 1 < tokens.count {
                    let name = tokens[(dirIndex + 1)...].joined(separator: " ")
                    if name == "." || name == ".." { continue }
                    results.append(FtpEntry(name: name, isDirectory: true, size: 0, lastModified: now))
                    continue
                }
                if tokens.count >= 4, let size = Int64(tokens[2]), tokens[0].contains("-") {
                    let name = tokens[3...].joined(separator: " ")
                    if name == "." || name == ".." { continue }
                    results.append(FtpEntry(name: name, isDirectory: false, size: size, lastModified: now))
                }
            }
        }
        return results
    }

    private static func parseMLSDTimestamp(_ raw: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        let formats = [
            "yyyyMMddHHmmss",
            "yyyyMMddHHmmss.SSS",
            "yyyyMMddHHmm",
            "yyyyMMdd",
        ]
        for fmt in formats {
            formatter.dateFormat = fmt
            if let date = formatter.date(from: raw) {
                return date
            }
        }
        return nil
    }

    private static func parseUnixListDate(month: String, day: String, timeOrYear: String, yearFallback: Int) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        let dayNumber = Int(day) ?? 1
        let monthNum = monthNumber(month) ?? 1
        var comps = DateComponents()
        comps.month = monthNum
        comps.day = dayNumber
        if timeOrYear.contains(":") {
            let parts = timeOrYear.split(separator: ":").compactMap { Int($0) }
            comps.year = yearFallback
            comps.hour = parts.first ?? 0
            comps.minute = parts.count > 1 ? parts[1] : 0
        } else {
            comps.year = Int(timeOrYear) ?? yearFallback
            comps.hour = 0
            comps.minute = 0
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal.date(from: comps)
    }

    private static func monthNumber(_ token: String) -> Int? {
        let months = ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
                      "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12]
        return months[String(token.prefix(3)).lowercased()]
    }
}

public enum FtpPassiveAddress {
    public static func parsePASV(_ message: String) -> (host: String, port: UInt16)? {
        guard let open = message.lastIndex(of: "("),
              let close = message.lastIndex(of: ")"),
              open < close else {
            return nil
        }
        let inner = message[message.index(after: open)..<close]
        let numbers = inner.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard numbers.count == 6, numbers.allSatisfy({ (0...255).contains($0) }) else {
            return nil
        }
        let host = "\(numbers[0]).\(numbers[1]).\(numbers[2]).\(numbers[3])"
        let port = UInt16((numbers[4] << 8) | numbers[5])
        return (host, port)
    }

    public static func parseEPSV(_ message: String) -> UInt16? {
        guard let open = message.lastIndex(of: "("),
              let close = message.lastIndex(of: ")"),
              open < close else {
            return nil
        }
        let inner = message[message.index(after: open)..<close]
        let parts = inner.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count >= 4, let port = UInt16(parts[3]) else { return nil }
        return port
    }
}

public struct FtpServerFeatures: Equatable, Sendable {
    public var supportsMLSD: Bool = false
    public var supportsMLST: Bool = false
    public var supportsEPSV: Bool = false
    public var supportsUTF8: Bool = false
    public var supportsTLS: Bool = false

    public init() {}

    public static func parse(_ lines: [String]) -> FtpServerFeatures {
        var features = FtpServerFeatures()
        for line in lines {
            let upper = line.uppercased()
            if upper.contains("MLSD") { features.supportsMLSD = true }
            if upper.contains("MLST") { features.supportsMLST = true }
            if upper.contains("EPSV") { features.supportsEPSV = true }
            if upper.contains("UTF8") { features.supportsUTF8 = true }
            if upper.contains("AUTH TLS") || upper.contains("AUTH SSL") { features.supportsTLS = true }
        }
        return features
    }
}

public protocol FtpControlTransport: AnyObject, Sendable {
    func connect(host: String, port: Int, useTls: Bool) async throws
    func sendCommand(_ line: String) async throws -> FtpReply
    func readMultilineReply() async throws -> FtpReply
    func openDataConnection(host: String, port: Int) async throws -> FtpDataConnection
    func close()
}

public protocol FtpDataConnection: AnyObject, Sendable {
    func write(_ data: Data) async throws
    func readAll() async throws -> Data
    func closeWrite()
    func close()
}

public final class NetworkFtpDataConnection: FtpDataConnection, @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue

    public init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    public static func connect(host: String, port: Int, queue: DispatchQueue) async throws -> NetworkFtpDataConnection {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            throw FileProviderError.networkError("Invalid FTP data port \(port)")
        }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            var completed = false
            conn.stateUpdateHandler = { state in
                guard !completed else { return }
                switch state {
                case .ready:
                    completed = true
                    conn.stateUpdateHandler = nil
                    cont.resume()
                case .failed(let err):
                    completed = true
                    cont.resume(throwing: FileProviderError.networkError(err.localizedDescription))
                case .cancelled:
                    completed = true
                    cont.resume(throwing: FileProviderError.cancelled)
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }
        return NetworkFtpDataConnection(connection: conn, queue: queue)
    }

    public func write(_ data: Data) async throws {
        if data.isEmpty { return }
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

    public func readAll() async throws -> Data {
        var result = Data()
        while true {
            let chunk = try await receiveChunk(max: 64 * 1024)
            if chunk == nil { break }
            if let chunk { result.append(chunk) }
        }
        return result
    }

    private func receiveChunk(max: Int) async throws -> Data? {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data?, Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: max) { data, _, isComplete, error in
                if let error {
                    cont.resume(throwing: FileProviderError.networkError(error.localizedDescription))
                } else if let data, !data.isEmpty {
                    cont.resume(returning: data)
                } else if isComplete {
                    cont.resume(returning: nil)
                } else {
                    cont.resume(returning: nil)
                }
            }
        }
    }

    public func closeWrite() {
        connection.send(content: nil, contentContext: .defaultMessage, isComplete: true, completion: .idempotent)
    }

    public func close() {
        connection.cancel()
    }
}

public final class NetworkFtpControlTransport: FtpControlTransport, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.maureranton.voyager.ftp.control")
    private var connection: NWConnection?
    private var buffer = Data()

    public init() {}

    public func connect(host: String, port: Int, useTls: Bool) async throws {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            throw FileProviderError.networkError("Invalid FTP port \(port)")
        }
        let params: NWParameters
        if useTls {
            params = NWParameters(tls: NWProtocolTLS.Options(), tcp: NWProtocolTCP.Options())
        } else {
            params = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
        }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        self.connection = conn
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            var done = false
            conn.stateUpdateHandler = { state in
                guard !done else { return }
                switch state {
                case .ready:
                    done = true
                    conn.stateUpdateHandler = nil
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
        _ = try await readMultilineReply()
    }

    public func sendCommand(_ line: String) async throws -> FtpReply {
        guard let connection else {
            throw FileProviderError.networkError("FTP control connection is closed")
        }
        let payload = Data((line + "\r\n").utf8)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: payload, completion: .contentProcessed { error in
                if let error {
                    cont.resume(throwing: FileProviderError.networkError(error.localizedDescription))
                } else {
                    cont.resume()
                }
            })
        }
        return try await readMultilineReply()
    }

    public func readMultilineReply() async throws -> FtpReply {
        while true {
            if let text = String(data: buffer, encoding: .utf8),
               let reply = FtpReplyParser.parseMultiline(text),
               let consumed = consumeReplyBytes(from: text) {
                buffer.removeFirst(consumed)
                return reply
            }
            guard let connection else {
                throw FileProviderError.networkError("FTP control connection closed")
            }
            let chunk: Data? = try await withCheckedThrowingContinuation { cont in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, isComplete, error in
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
                if let text = String(data: buffer, encoding: .utf8),
                   let reply = FtpReplyParser.parseMultiline(text) {
                    buffer.removeAll()
                    return reply
                }
                throw FileProviderError.networkError("FTP server closed connection")
            }
            buffer.append(chunk)
        }
    }

    private func consumeReplyBytes(from text: String) -> Int? {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard let first = lines.first, first.count >= 3, Int(first.prefix(3)) != nil else { return nil }
        let code = String(first.prefix(3))
        var consumedLines = 0
        for line in lines {
            consumedLines += 1
            if line.hasPrefix(code + " ") {
                let joined = lines.prefix(consumedLines).joined(separator: "\r\n") + "\r\n"
                return joined.utf8.count
            }
        }
        return nil
    }

    public func openDataConnection(host: String, port: Int) async throws -> FtpDataConnection {
        try await NetworkFtpDataConnection.connect(host: host, port: port, queue: queue)
    }

    public func close() {
        connection?.cancel()
        connection = nil
        buffer.removeAll()
    }
}

public final class FtpFileProvider: FileProvider, @unchecked Sendable {
    public let source: FileSource = .ftp
    public let connection: RemoteConnection
    private let transport: FtpControlTransport
    private let lock = NSLock()
    private var connected = false
    private var features = FtpServerFeatures()

    public init(connection: RemoteConnection, transport: FtpControlTransport = NetworkFtpControlTransport()) {
        self.connection = connection
        self.transport = transport
    }

    public func isSameStorage(_ other: FileProvider) -> Bool {
        guard let other = other as? FtpFileProvider else { return false }
        return connection.host.caseInsensitiveCompare(other.connection.host) == .orderedSame
            && connection.port == other.connection.port
            && connection.username == other.connection.username
    }

    private func ensureConnected() async throws {
        lock.lock()
        let already = connected
        lock.unlock()
        if already { return }

        try await transport.connect(host: connection.host, port: connection.port, useTls: false)
        if connection.useTls {
            let authReply = try await transport.sendCommand("AUTH TLS")
            guard authReply.isPositiveCompletion || authReply.isPositiveIntermediate else {
                throw FileProviderError.authenticationFailed("Server refused TLS upgrade: \(authReply.message)")
            }
        }
        let user = connection.username.isEmpty ? "anonymous" : connection.username
        let userReply = try await transport.sendCommand("USER \(user)")
        if userReply.isPositiveIntermediate {
            let passReply = try await transport.sendCommand("PASS \(connection.password)")
            guard passReply.isPositiveCompletion else {
                throw FileProviderError.authenticationFailed("FTP login failed: \(passReply.message)")
            }
        } else if !userReply.isPositiveCompletion {
            throw FileProviderError.authenticationFailed("FTP USER failed: \(userReply.message)")
        }

        let featReply = try? await transport.sendCommand("FEAT")
        if let featReply, featReply.isPositiveCompletion {
            features = FtpServerFeatures.parse(featReply.lines)
        }
        if features.supportsUTF8 {
            _ = try? await transport.sendCommand("OPTS UTF8 ON")
        }
        _ = try? await transport.sendCommand("TYPE I")
        lock.lock()
        connected = true
        lock.unlock()
    }

    private func openPassiveData() async throws -> FtpDataConnection {
        let epsvReply = try? await transport.sendCommand("EPSV")
        if let epsvReply, epsvReply.isPositiveCompletion, let port = FtpPassiveAddress.parseEPSV(epsvReply.message) {
            return try await transport.openDataConnection(host: connection.host, port: Int(port))
        }
        let pasvReply = try await transport.sendCommand("PASV")
        guard pasvReply.isPositiveCompletion, let addr = FtpPassiveAddress.parsePASV(pasvReply.message) else {
            throw FileProviderError.protocolError("FTP server refused passive mode: \(pasvReply.message)")
        }
        let dataHost = addr.host == "0.0.0.0" ? connection.host : addr.host
        return try await transport.openDataConnection(host: dataHost, port: Int(addr.port))
    }

    private func resolvePath(_ path: String) -> String {
        let base = PathUtilities.normalize(connection.remotePath)
        let normalized = PathUtilities.normalize(path)
        if base == "/" { return normalized }
        if normalized == "/" || normalized == base { return base }
        if normalized.hasPrefix(base + "/") { return normalized }
        return PathUtilities.join(base, normalized)
    }

    public func listFiles(path: String) async throws -> [FileItem] {
        try await ensureConnected()
        let target = resolvePath(path)
        let dataConn = try await openPassiveData()
        let command = features.supportsMLSD ? "MLSD \(target)" : "LIST \(target)"
        let reply = try await transport.sendCommand(command)
        guard reply.isPositivePreliminary || reply.isPositiveCompletion else {
            dataConn.close()
            throw mapFtpError(reply, path: target)
        }
        let rawData = try await dataConn.readAll()
        dataConn.close()
        _ = try? await transport.readMultilineReply()
        let text = String(decoding: rawData, as: UTF8.self)
        let entries = features.supportsMLSD ? FtpListParser.parseMLSD(text) : FtpListParser.parseLIST(text)
        let normTarget = PathUtilities.normalize(target)
        return entries
            .map { entry in
                entry.toFileItem(path: PathUtilities.join(normTarget, entry.name), source: .ftp)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func createDirectory(path: String, name: String) async throws -> FileItem {
        guard case .valid(let validName) = FileNameValidator.validate(name) else {
            throw FileProviderError.invalidPath("Invalid directory name")
        }
        try await ensureConnected()
        let target = PathUtilities.join(resolvePath(path), validName)
        let reply = try await transport.sendCommand("MKD \(target)")
        guard reply.isPositiveCompletion else { throw mapFtpError(reply, path: target) }
        return FileItem(name: validName, path: target, isDirectory: true, size: 0, source: .ftp)
    }

    public func createFile(path: String, name: String) async throws -> FileItem {
        guard case .valid(let validName) = FileNameValidator.validate(name) else {
            throw FileProviderError.invalidPath("Invalid file name")
        }
        try await ensureConnected()
        let target = PathUtilities.join(resolvePath(path), validName)
        try await writeData(path: target, data: Data(), progress: nil)
        return FileItem(name: validName, path: target, isDirectory: false, size: 0, source: .ftp)
    }

    public func delete(path: String) async throws {
        try await ensureConnected()
        let target = resolvePath(path)
        var reply = try await transport.sendCommand("DELE \(target)")
        if reply.code == 550 {
            let rmd = try await transport.sendCommand("RMD \(target)")
            if rmd.isPositiveCompletion { return }
            reply = rmd
        }
        guard reply.isPositiveCompletion else { throw mapFtpError(reply, path: target) }
    }

    public func rename(oldPath: String, newName: String) async throws -> FileItem {
        guard case .valid(let validName) = FileNameValidator.validate(newName) else {
            throw FileProviderError.invalidPath("Invalid name")
        }
        try await ensureConnected()
        let sourcePath = resolvePath(oldPath)
        let destinationPath = PathUtilities.join(PathUtilities.parent(of: sourcePath), validName)
        let rnfr = try await transport.sendCommand("RNFR \(sourcePath)")
        guard rnfr.isPositiveIntermediate else { throw mapFtpError(rnfr, path: sourcePath) }
        let rnto = try await transport.sendCommand("RNTO \(destinationPath)")
        guard rnto.isPositiveCompletion else { throw mapFtpError(rnto, path: destinationPath) }
        return FileItem(name: validName, path: destinationPath, isDirectory: false, size: 0, source: .ftp)
    }

    public func copy(sourcePath: String, destPath: String) async throws {
        let data = try await readData(path: sourcePath)
        let target = resolvePath(destPath)
        try await writeData(path: target, data: data, progress: nil)
    }

    public func move(sourcePath: String, destPath: String) async throws {
        try await ensureConnected()
        let src = resolvePath(sourcePath)
        let dst = resolvePath(destPath)
        let rnfr = try await transport.sendCommand("RNFR \(src)")
        guard rnfr.isPositiveIntermediate else { throw mapFtpError(rnfr, path: src) }
        let rnto = try await transport.sendCommand("RNTO \(dst)")
        guard rnto.isPositiveCompletion else { throw mapFtpError(rnto, path: dst) }
    }

    public func readData(path: String) async throws -> Data {
        try await ensureConnected()
        let target = resolvePath(path)
        let dataConn = try await openPassiveData()
        let reply = try await transport.sendCommand("RETR \(target)")
        guard reply.isPositivePreliminary || reply.isPositiveCompletion else {
            dataConn.close()
            throw mapFtpError(reply, path: target)
        }
        let bytes = try await dataConn.readAll()
        dataConn.close()
        _ = try? await transport.readMultilineReply()
        return bytes
    }

    public func writeData(path: String, data: Data, progress: ((StreamTransferProgress) -> Void)?) async throws {
        try await ensureConnected()
        let target = resolvePath(path)
        let started = Date()
        let dataConn = try await openPassiveData()
        let reply = try await transport.sendCommand("STOR \(target)")
        guard reply.isPositivePreliminary || reply.isPositiveCompletion else {
            dataConn.close()
            throw mapFtpError(reply, path: target)
        }
        try await dataConn.write(data)
        dataConn.closeWrite()
        dataConn.close()
        let finalReply = try await transport.readMultilineReply()
        guard finalReply.isPositiveCompletion else {
            throw mapFtpError(finalReply, path: target)
        }
        progress?(StreamTransferProgress(
            path: target,
            bytesTransferred: Int64(data.count),
            totalBytes: Int64(data.count),
            elapsedSeconds: Date().timeIntervalSince(started)
        ))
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
        let target = resolvePath(path)
        let name = PathUtilities.fileName(of: target)
        if features.supportsMLST {
            let reply = try await transport.sendCommand("MLST \(target)")
            if reply.isPositiveCompletion {
                let entries = FtpListParser.parseMLSD(reply.message)
                if let first = entries.first {
                    return first.toFileItem(path: target, source: .ftp)
                }
            }
        }
        let sizeReply = try? await transport.sendCommand("SIZE \(target)")
        if let sizeReply, sizeReply.isPositiveCompletion, let size = Int64(sizeReply.message.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return FileItem(name: name, path: target, isDirectory: false, size: size, source: .ftp)
        }
        let cwdReply = try await transport.sendCommand("CWD \(target)")
        if cwdReply.isPositiveCompletion {
            _ = try? await transport.sendCommand("CWD /")
            return FileItem(name: name, path: target, isDirectory: true, size: 0, source: .ftp)
        }
        let parent = PathUtilities.parent(of: target)
        let siblings = try await listFiles(path: parent)
        if let match = siblings.first(where: { $0.name == name }) {
            return match
        }
        throw FileProviderError.notFound("Not found: \(target)")
    }

    public func getParentPath(path: String) -> String? {
        let norm = PathUtilities.normalize(path)
        if norm == "/" { return nil }
        return PathUtilities.parent(of: norm)
    }

    public func disconnect() async {
        _ = try? await transport.sendCommand("QUIT")
        transport.close()
        lock.lock()
        connected = false
        lock.unlock()
    }

    private func mapFtpError(_ reply: FtpReply, path: String) -> FileProviderError {
        switch reply.code {
        case 530:
            return .authenticationFailed("FTP authentication failed: \(reply.message)")
        case 550:
            return .notFound("FTP path not found or denied: \(path)")
        default:
            return .protocolError("FTP error \(reply.code): \(reply.message)")
        }
    }
}
