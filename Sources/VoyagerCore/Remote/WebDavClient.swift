// SPDX-License-Identifier: GPL-3.0-only

import CryptoKit
import Foundation

public struct WebDavResource: Equatable, Sendable {
    public let href: String
    public let displayName: String
    public let isDirectory: Bool
    public let contentLength: Int64
    public let lastModified: Date?
    public let contentType: String?
    public let etag: String?

    public init(
        href: String,
        displayName: String,
        isDirectory: Bool,
        contentLength: Int64,
        lastModified: Date?,
        contentType: String? = nil,
        etag: String? = nil
    ) {
        self.href = href
        self.displayName = displayName
        self.isDirectory = isDirectory
        self.contentLength = contentLength
        self.lastModified = lastModified
        self.contentType = contentType
        self.etag = etag
    }
}

public final class WebDavMultistatusParser: NSObject, XMLParserDelegate {
    private var resources: [WebDavResource] = []
    private var currentElement = ""
    private var inResponse = false
    private var inPropstat = false
    private var inProp = false
    private var currentHref = ""
    private var currentDisplayName = ""
    private var currentContentLength: Int64 = 0
    private var currentLastModified: Date?
    private var currentContentType: String?
    private var currentETag: String?
    private var isCollection = false
    private var textBuffer = ""
    private var parseError: Error?

    public static func parse(_ data: Data) throws -> [WebDavResource] {
        let delegate = WebDavMultistatusParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        let ok = parser.parse()
        if !ok, let error = delegate.parseError ?? parser.parserError {
            throw FileProviderError.protocolError("Invalid WebDAV XML: \(error.localizedDescription)")
        }
        return delegate.resources
    }

    public func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let local = localName(qName ?? elementName)
        currentElement = local
        textBuffer = ""
        switch local {
        case "response":
            inResponse = true
            currentHref = ""
            currentDisplayName = ""
            currentContentLength = 0
            currentLastModified = nil
            currentContentType = nil
            currentETag = nil
            isCollection = false
        case "propstat":
            inPropstat = true
        case "prop":
            inProp = true
        case "collection":
            isCollection = true
        default:
            break
        }
    }

    public func parser(_ parser: XMLParser, foundCharacters string: String) {
        textBuffer.append(string)
    }

    public func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = localName(qName ?? elementName)
        let trimmed = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if inResponse && inPropstat && inProp {
            switch local {
            case "href":
                if currentHref.isEmpty { currentHref = trimmed }
            case "displayname":
                currentDisplayName = trimmed
            case "getcontentlength":
                currentContentLength = Int64(trimmed) ?? 0
            case "getlastmodified":
                currentLastModified = WebDavDateParser.parse(trimmed)
            case "getcontenttype":
                currentContentType = trimmed
            case "getetag":
                currentETag = trimmed
            default:
                break
            }
        }
        if local == "href" && inResponse && !inPropstat && currentHref.isEmpty {
            currentHref = trimmed
        }
        switch local {
        case "prop":
            inProp = false
        case "propstat":
            inPropstat = false
        case "response":
            if inResponse && !currentHref.isEmpty {
                let decodedHref = currentHref.removingPercentEncoding ?? currentHref
                let inferredName = decodedHref.hasSuffix("/")
                    ? String(decodedHref.dropLast().split(separator: "/").last ?? "")
                    : String(decodedHref.split(separator: "/").last ?? "")
                let finalName = currentDisplayName.isEmpty ? inferredName : currentDisplayName
                resources.append(WebDavResource(
                    href: decodedHref,
                    displayName: finalName,
                    isDirectory: isCollection || decodedHref.hasSuffix("/"),
                    contentLength: isCollection ? 0 : currentContentLength,
                    lastModified: currentLastModified,
                    contentType: currentContentType,
                    etag: currentETag
                ))
            }
            inResponse = false
        default:
            break
        }
        textBuffer = ""
    }

    public func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        self.parseError = parseError
    }

    private func localName(_ name: String) -> String {
        if let colon = name.lastIndex(of: ":") {
            return String(name[name.index(after: colon)...]).lowercased()
        }
        return name.lowercased()
    }
}

public enum WebDavDateParser {
    private static let formats: [String] = [
        "EEE, dd MMM yyyy HH:mm:ss zzz",
        "EEEE, dd-MMM-yy HH:mm:ss zzz",
        "EEE MMM d HH:mm:ss yyyy",
        "yyyy-MM-dd'T'HH:mm:ss'Z'",
        "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'",
    ]

    public static func parse(_ raw: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for pattern in formats {
            formatter.dateFormat = pattern
            if let date = formatter.date(from: raw) {
                return date
            }
        }
        return nil
    }
}

public enum WebDavAuthHelper {
    public static func basicHeader(username: String, password: String) -> String {
        let token = Data("\(username):\(password)".utf8).base64EncodedString()
        return "Basic \(token)"
    }

    public static func parseDigestChallenge(_ header: String) -> [String: String] {
        var params: [String: String] = [:]
        let cleaned = header.replacingOccurrences(of: "Digest ", with: "", options: .caseInsensitive)
        let parts = cleaned.split(separator: ",")
        for part in parts {
            let components = part.split(separator: "=", maxSplits: 1)
            guard components.count == 2 else { continue }
            let key = components[0].trimmingCharacters(in: .whitespaces).lowercased()
            var value = components[1].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            params[key] = value
        }
        return params
    }

    public static func digestAuthorization(
        username: String,
        password: String,
        method: String,
        uri: String,
        challenge: [String: String],
        nonceCount: Int = 1,
        clientNonce: String = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).description
    ) -> String? {
        guard let realm = challenge["realm"],
              let nonce = challenge["nonce"] else {
            return nil
        }
        let algorithm = challenge["algorithm"] ?? "MD5"
        let qop = challenge["qop"]?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.first ?? "auth"

        func hash(_ input: String) -> String {
            if algorithm.uppercased().hasPrefix("SHA-256") {
                return SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
            }
            return Insecure.MD5.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
        }

        let ha1 = hash("\(username):\(realm):\(password)")
        let ha2 = hash("\(method):\(uri)")
        let nc = String(format: "%08x", nonceCount)
        let response = hash("\(ha1):\(nonce):\(nc):\(clientNonce):\(qop):\(ha2)")
        var parts = [
            "username=\"\(username)\"",
            "realm=\"\(realm)\"",
            "nonce=\"\(nonce)\"",
            "uri=\"\(uri)\"",
            "response=\"\(response)\"",
            "qop=\(qop)",
            "nc=\(nc)",
            "cnonce=\"\(clientNonce)\"",
        ]
        if let opaque = challenge["opaque"] {
            parts.append("opaque=\"\(opaque)\"")
        }
        if challenge["algorithm"] != nil {
            parts.append("algorithm=\(algorithm)")
        }
        return "Digest " + parts.joined(separator: ", ")
    }
}

public enum WebDavUrlBuilder {
    public static func baseURLComponents(for connection: RemoteConnection) -> URLComponents {
        var components = URLComponents()
        components.scheme = connection.useTls ? "https" : "http"
        components.host = connection.host
        components.port = connection.port
        let basePath = PathUtilities.normalize(connection.remotePath)
        components.path = basePath == "/" ? "" : basePath
        return components
    }

    public static func url(for path: String, connection: RemoteConnection) -> URL {
        var components = baseURLComponents(for: connection)
        let baseParts = (components.path.split(separator: "/")).map(String.init)
        let cleanPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let pathParts = cleanPath.isEmpty ? [] : cleanPath.split(separator: "/").map(String.init)
        let combined = baseParts + pathParts
        components.path = "/" + combined.joined(separator: "/")
        if combined.isEmpty {
            components.path = "/"
        }
        return components.url ?? URL(string: "https://localhost/")!
    }
}

public struct WebDavHTTPRequest: Equatable, Sendable {
    public let method: String
    public let url: URL
    public let headers: [String: String]
    public let body: Data?

    public init(method: String, url: URL, headers: [String: String] = [:], body: Data? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }
}

public struct WebDavHTTPResponse: Equatable, Sendable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: Data

    public init(statusCode: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }
}

public protocol WebDavHTTPTransport: Sendable {
    func send(_ request: WebDavHTTPRequest) async throws -> WebDavHTTPResponse
}

public final class URLSessionWebDavTransport: WebDavHTTPTransport, @unchecked Sendable {
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 120
            self.session = URLSession(configuration: config)
        }
    }

    public func send(_ request: WebDavHTTPRequest) async throws -> WebDavHTTPResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }
        do {
            let (data, response) = try await session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else {
                throw FileProviderError.networkError("Non-HTTP response")
            }
            var headers: [String: String] = [:]
            for (k, v) in http.allHeaderFields {
                headers[String(describing: k)] = String(describing: v)
            }
            return WebDavHTTPResponse(statusCode: http.statusCode, headers: headers, body: data)
        } catch let error as FileProviderError {
            throw error
        } catch {
            throw FileProviderError.networkError(error.localizedDescription)
        }
    }
}

public final class WebDavFileProvider: FileProvider, @unchecked Sendable {
    public let source: FileSource = .webdav
    public let connection: RemoteConnection
    private let transport: WebDavHTTPTransport
    private let lock = NSLock()
    private var digestChallenge: [String: String]?
    private var digestCount = 0

    public init(connection: RemoteConnection, transport: WebDavHTTPTransport = URLSessionWebDavTransport()) {
        self.connection = connection
        self.transport = transport
    }

    public func isSameStorage(_ other: FileProvider) -> Bool {
        guard let other = other as? WebDavFileProvider else { return false }
        return connection.host.caseInsensitiveCompare(other.connection.host) == .orderedSame
            && connection.port == other.connection.port
            && connection.username == other.connection.username
            && connection.shareName == other.connection.shareName
    }

    public func toURL(path: String) -> URL {
        WebDavUrlBuilder.url(for: path, connection: connection)
    }

    private func sendRequest(
        method: String,
        path: String,
        headers: [String: String] = [:],
        body: Data? = nil
    ) async throws -> WebDavHTTPResponse {
        let url = toURL(path: path)
        var reqHeaders = headers
        if !connection.username.isEmpty {
            lock.lock()
            let challenge = digestChallenge
            if challenge != nil {
                digestCount += 1
            }
            let count = digestCount
            lock.unlock()
            if let challenge {
                if let digest = WebDavAuthHelper.digestAuthorization(
                    username: connection.username,
                    password: connection.password,
                    method: method,
                    uri: url.path.isEmpty ? "/" : url.path,
                    challenge: challenge,
                    nonceCount: count
                ) {
                    reqHeaders["Authorization"] = digest
                }
            } else {
                reqHeaders["Authorization"] = WebDavAuthHelper.basicHeader(
                    username: connection.username,
                    password: connection.password
                )
            }
        }
        var response = try await transport.send(WebDavHTTPRequest(method: method, url: url, headers: reqHeaders, body: body))

        if response.statusCode == 401 && !connection.username.isEmpty {
            if let wwwAuth = response.headers.first(where: { $0.key.caseInsensitiveCompare("WWW-Authenticate") == .orderedSame })?.value,
               wwwAuth.lowercased().hasPrefix("digest ") {
                let challenge = WebDavAuthHelper.parseDigestChallenge(wwwAuth)
                lock.lock()
                digestChallenge = challenge
                digestCount = 1
                lock.unlock()
                if let digest = WebDavAuthHelper.digestAuthorization(
                    username: connection.username,
                    password: connection.password,
                    method: method,
                    uri: url.path.isEmpty ? "/" : url.path,
                    challenge: challenge,
                    nonceCount: 1
                ) {
                    reqHeaders["Authorization"] = digest
                    response = try await transport.send(WebDavHTTPRequest(method: method, url: url, headers: reqHeaders, body: body))
                }
            }
        }
        return response
    }

    private func validateResponse(_ response: WebDavHTTPResponse, path: String) throws {
        switch response.statusCode {
        case 200...299, 207:
            return
        case 401, 403:
            throw FileProviderError.authenticationFailed("WebDAV authentication failed for \(connection.host)")
        case 404:
            throw FileProviderError.notFound("Not found: \(path)")
        case 405, 501:
            throw FileProviderError.unsupported("Server does not support this operation for \(path)")
        case 409, 412:
            throw FileProviderError.alreadyExists("Conflict at \(path)")
        case 423:
            throw FileProviderError.permissionDenied("Resource is locked: \(path)")
        default:
            throw FileProviderError.protocolError("WebDAV HTTP \(response.statusCode) for \(path)")
        }
    }

    private func propfind(path: String, depth: Int) async throws -> [WebDavResource] {
        let response = try await sendRequest(
            method: "PROPFIND",
            path: path,
            headers: [
                "Depth": "\(depth)",
                "Content-Type": "application/xml; charset=utf-8"
            ],
            body: Data("""
            <?xml version="1.0" encoding="utf-8" ?>
            <d:propfind xmlns:d="DAV:">
              <d:prop>
                <d:displayname/>
                <d:resourcetype/>
                <d:getcontentlength/>
                <d:getlastmodified/>
                <d:getcontenttype/>
                <d:getetag/>
              </d:prop>
            </d:propfind>
            """.utf8)
        )
        try validateResponse(response, path: path)
        let trimmed = response.body.drop(while: { $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 })
        if trimmed.isEmpty { return [] }
        return try WebDavMultistatusParser.parse(Data(trimmed))
    }

    public func listFiles(path: String) async throws -> [FileItem] {
        let resources = try await propfind(path: path, depth: 1)
        let normalizedRequested = PathUtilities.normalize(path)
        var items: [FileItem] = []
        for (index, res) in resources.enumerated() {
            let cleanHref = res.href.hasSuffix("/") ? String(res.href.dropLast()) : res.href
            if index == 0 && (PathUtilities.normalize(cleanHref) == normalizedRequested || res.isDirectory && res.displayName.isEmpty) {
                continue
            }
            let name = res.displayName.isEmpty ? PathUtilities.fileName(of: cleanHref) : res.displayName
            if name.isEmpty { continue }
            let itemPath = PathUtilities.join(normalizedRequested, name)
            items.append(FileItem(
                name: name,
                path: itemPath,
                isDirectory: res.isDirectory,
                size: res.isDirectory ? 0 : res.contentLength,
                lastModified: res.lastModified ?? Date(),
                isHidden: name.hasPrefix("."),
                source: .webdav
            ))
        }
        return items.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func createDirectory(path: String, name: String) async throws -> FileItem {
        guard case .valid(let validName) = FileNameValidator.validate(name) else {
            throw FileProviderError.invalidPath("Invalid directory name")
        }
        let targetPath = PathUtilities.join(path, validName)
        let response = try await sendRequest(method: "MKCOL", path: targetPath)
        try validateResponse(response, path: targetPath)
        return FileItem(
            name: validName,
            path: targetPath,
            isDirectory: true,
            size: 0,
            lastModified: Date(),
            source: .webdav
        )
    }

    public func createFile(path: String, name: String) async throws -> FileItem {
        guard case .valid(let validName) = FileNameValidator.validate(name) else {
            throw FileProviderError.invalidPath("Invalid file name")
        }
        let targetPath = PathUtilities.join(path, validName)
        let response = try await sendRequest(method: "PUT", path: targetPath, body: Data())
        try validateResponse(response, path: targetPath)
        return FileItem(
            name: validName,
            path: targetPath,
            isDirectory: false,
            size: 0,
            lastModified: Date(),
            source: .webdav
        )
    }

    public func delete(path: String) async throws {
        let response = try await sendRequest(method: "DELETE", path: path)
        try validateResponse(response, path: path)
    }

    public func rename(oldPath: String, newName: String) async throws -> FileItem {
        guard case .valid(let validName) = FileNameValidator.validate(newName) else {
            throw FileProviderError.invalidPath("Invalid name")
        }
        let parent = PathUtilities.parent(of: oldPath)
        let newPath = PathUtilities.join(parent, validName)
        let destination = toURL(path: newPath).absoluteString
        let response = try await sendRequest(
            method: "MOVE",
            path: oldPath,
            headers: [
                "Destination": destination,
                "Overwrite": "F"
            ]
        )
        try validateResponse(response, path: oldPath)
        return FileItem(
            name: validName,
            path: newPath,
            isDirectory: false,
            size: 0,
            lastModified: Date(),
            source: .webdav
        )
    }

    public func copy(sourcePath: String, destPath: String) async throws {
        let destination = toURL(path: destPath).absoluteString
        let response = try await sendRequest(
            method: "COPY",
            path: sourcePath,
            headers: [
                "Destination": destination,
                "Overwrite": "T"
            ]
        )
        try validateResponse(response, path: sourcePath)
    }

    public func move(sourcePath: String, destPath: String) async throws {
        let destination = toURL(path: destPath).absoluteString
        let response = try await sendRequest(
            method: "MOVE",
            path: sourcePath,
            headers: [
                "Destination": destination,
                "Overwrite": "T"
            ]
        )
        try validateResponse(response, path: sourcePath)
    }

    public func readData(path: String) async throws -> Data {
        let response = try await sendRequest(method: "GET", path: path)
        try validateResponse(response, path: path)
        return response.body
    }

    public func readRange(path: String, offset: Int64, length: Int64) async throws -> Data {
        let rangeHeader: String
        if length > 0 {
            rangeHeader = "bytes=\(offset)-\(offset + length - 1)"
        } else {
            rangeHeader = "bytes=\(offset)-"
        }
        let response = try await sendRequest(method: "GET", path: path, headers: ["Range": rangeHeader])
        try validateResponse(response, path: path)
        return response.body
    }

    public func writeData(path: String, data: Data, progress: ((StreamTransferProgress) -> Void)?) async throws {
        let started = Date()
        let response = try await sendRequest(
            method: "PUT",
            path: path,
            headers: ["Content-Type": "application/octet-stream"],
            body: data
        )
        try validateResponse(response, path: path)
        progress?(StreamTransferProgress(
            path: path,
            bytesTransferred: Int64(data.count),
            totalBytes: Int64(data.count),
            elapsedSeconds: Date().timeIntervalSince(started)
        ))
    }

    public func exists(path: String) async throws -> Bool {
        let response = try await sendRequest(method: "PROPFIND", path: path, headers: ["Depth": "0"])
        if response.statusCode == 404 { return false }
        if response.statusCode == 401 || response.statusCode == 403 {
            throw FileProviderError.authenticationFailed("WebDAV authentication failed")
        }
        return response.statusCode >= 200 && response.statusCode < 300
    }

    public func getFileInfo(path: String) async throws -> FileItem {
        let resources = try await propfind(path: path, depth: 0)
        let normalized = PathUtilities.normalize(path)
        let name = PathUtilities.fileName(of: normalized)
        if let res = resources.first {
            return FileItem(
                name: res.displayName.isEmpty ? name : res.displayName,
                path: normalized,
                isDirectory: res.isDirectory,
                size: res.isDirectory ? 0 : res.contentLength,
                lastModified: res.lastModified ?? Date(),
                isHidden: name.hasPrefix("."),
                source: .webdav
            )
        }
        return FileItem(
            name: name,
            path: normalized,
            isDirectory: normalized == "/",
            size: 0,
            lastModified: Date(),
            isHidden: name.hasPrefix("."),
            source: .webdav
        )
    }

    public func getParentPath(path: String) -> String? {
        let norm = PathUtilities.normalize(path)
        if norm == "/" { return nil }
        return PathUtilities.parent(of: norm)
    }
}

public struct WebDavRangeMetadata: Equatable, Sendable {
    public let contentLength: Int64
    public let supportsRange: Bool
    public let contentType: String?
    public let etag: String?
    public let lastModified: Date?
}

public final class WebDavRangeSource: @unchecked Sendable {
    public let url: URL
    public let authorizationHeader: String?
    private let transport: WebDavHTTPTransport

    public init(
        url: URL,
        username: String? = nil,
        password: String? = nil,
        transport: WebDavHTTPTransport = URLSessionWebDavTransport()
    ) {
        self.url = url
        if let username, !username.isEmpty {
            self.authorizationHeader = WebDavAuthHelper.basicHeader(username: username, password: password ?? "")
        } else {
            self.authorizationHeader = nil
        }
        self.transport = transport
    }

    public func probe() async throws -> WebDavRangeMetadata {
        var headers: [String: String] = ["Range": "bytes=0-0"]
        if let auth = authorizationHeader {
            headers["Authorization"] = auth
        }
        let response = try await transport.send(WebDavHTTPRequest(method: "GET", url: url, headers: headers))
        guard response.statusCode == 200 || response.statusCode == 206 else {
            throw FileProviderError.networkError("Range probe failed with HTTP \(response.statusCode)")
        }
        let contentLength: Int64
        if response.statusCode == 206,
           let contentRange = response.headers.first(where: { $0.key.caseInsensitiveCompare("Content-Range") == .orderedSame })?.value,
           let total = contentRange.split(separator: "/").last,
           let parsed = Int64(total.trimmingCharacters(in: .whitespaces)) {
            contentLength = parsed
        } else if let len = response.headers.first(where: { $0.key.caseInsensitiveCompare("Content-Length") == .orderedSame })?.value,
                  let parsed = Int64(len) {
            contentLength = parsed
        } else {
            contentLength = Int64(response.body.count)
        }
        let supportsRange = response.statusCode == 206 ||
            (response.headers.first(where: { $0.key.caseInsensitiveCompare("Accept-Ranges") == .orderedSame })?.value.lowercased() == "bytes")
        let contentType = response.headers.first(where: { $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame })?.value
        let etag = response.headers.first(where: { $0.key.caseInsensitiveCompare("ETag") == .orderedSame })?.value
        let lastMod = response.headers.first(where: { $0.key.caseInsensitiveCompare("Last-Modified") == .orderedSame })?.value
        return WebDavRangeMetadata(
            contentLength: contentLength,
            supportsRange: supportsRange,
            contentType: contentType,
            etag: etag,
            lastModified: lastMod.flatMap { WebDavDateParser.parse($0) }
        )
    }

    public func readRange(offset: Int64, length: Int64) async throws -> Data {
        var headers: [String: String] = ["Range": "bytes=\(offset)-\(offset + length - 1)"]
        if let auth = authorizationHeader {
            headers["Authorization"] = auth
        }
        let response = try await transport.send(WebDavHTTPRequest(method: "GET", url: url, headers: headers))
        guard response.statusCode == 200 || response.statusCode == 206 else {
            throw FileProviderError.networkError("Range read failed with HTTP \(response.statusCode)")
        }
        return response.body
    }
}
