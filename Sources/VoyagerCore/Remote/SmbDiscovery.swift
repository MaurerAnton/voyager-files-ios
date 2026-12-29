// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import Network

public enum NetBiosPacketBuilder {
    public static func buildNodeStatusQuery(transactionId: UInt16 = 0x564F) -> Data {
        var data = Data()
        data.appendUInt16BE(transactionId)
        data.appendUInt16BE(0x0000) // Flags: query
        data.appendUInt16BE(1) // Questions
        data.appendUInt16BE(0) // Answers
        data.appendUInt16BE(0) // Authority
        data.appendUInt16BE(0) // Additional
        data.append(SmbShareDiscovery.encodeNetBiosName("*", suffix: 0x00))
        data.appendUInt16BE(0x0021) // NBSTAT
        data.appendUInt16BE(0x0001) // IN
        return data
    }

    public static func parseNodeNames(from data: Data) -> [String] {
        guard data.count > 56 else { return [] }
        // Header is 12 bytes, question section for wildcard NBSTAT is 34 bytes -> answer starts at 56
        guard data.count >= 57 else { return [] }
        let count = Int(data[56])
        guard count > 0 else { return [] }
        var names: [String] = []
        var offset = 57
        for _ in 0..<count {
            guard offset + 15 <= data.count else { break }
            let raw = data.subdata(in: offset..<(offset + 15))
            let name = String(data: raw, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let suffix = data[offset + 15]
            if !name.isEmpty && suffix == 0x20 {
                names.append(name)
            }
            offset += 18
        }
        return Array(Set(names)).sorted()
    }
}

public final class NetBiosDiscoveryService: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.maureranton.voyager.netbios")
    private let port: UInt16

    public init(port: UInt16 = 137) {
        self.port = port
    }

    public func probeHost(_ host: String, timeoutSeconds: TimeInterval = 1.5) async -> [String] {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return [] }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .udp)
        defer { connection.cancel() }
        let query = NetBiosPacketBuilder.buildNodeStatusQuery()
        return await withTaskGroup(of: [String]?.self) { group in
            group.addTask { [queue] in
                try? await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    connection.stateUpdateHandler = { state in
                        switch state {
                        case .ready:
                            connection.send(content: query, completion: .contentProcessed { error in
                                if let error { cont.resume(throwing: error) } else { cont.resume() }
                            })
                        case .failed(let err):
                            cont.resume(throwing: err)
                        default:
                            break
                        }
                    }
                    connection.start(queue: queue)
                }
                let response: Data? = await withCheckedContinuation { (cont: CheckedContinuation<Data?, Never>) in
                    connection.receiveMessage { data, _, _, _ in
                        cont.resume(returning: data)
                    }
                }
                if let response {
                    return NetBiosPacketBuilder.parseNodeNames(from: response)
                }
                return []
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? []
            group.cancelAll()
            return first ?? []
        }
    }
}

public struct SmbShareListResult: Equatable, Sendable {
    public let host: String
    public let shares: [FileItem]
    public let errorMessage: String?

    public init(host: String, shares: [FileItem], errorMessage: String? = nil) {
        self.host = host
        self.shares = shares
        self.errorMessage = errorMessage
    }
}

public final class SmbShareDiscoveryService: @unchecked Sendable {
    private let transportFactory: (String, Int) -> SmbTransport

    public init(transportFactory: @escaping (String, Int) -> SmbTransport = { host, port in
        NetworkSmbTransport(host: host, port: port)
    }) {
        self.transportFactory = transportFactory
    }

    public func discoverShares(host: String, port: Int = 445, username: String = "", password: String = "", domain: String = "") async -> SmbShareListResult {
        let transport = transportFactory(host, port)
        defer { transport.close() }
        do {
            let neg = Smb2Header(command: Smb2Command.negotiate.rawValue, messageId: 0)
            _ = try await transport.sendCommand(neg, body: Smb2WireCodec.buildNegotiateBody())

            let type1 = NtlmV2Client.buildNegotiateMessage(domain: domain)
            let ss1 = Smb2Header(command: Smb2Command.sessionSetup.rawValue, messageId: 1)
            let (ssResp, _) = try await transport.sendCommand(ss1, body: Smb2WireCodec.buildSessionSetupBody(securityBuffer: type1))
            var sessionId = ssResp.sessionId
            if ssResp.status == Smb2Status.moreProcessingRequired.rawValue {
                let challenge = try NtlmV2Client.parseChallenge(Data())
                let type3 = NtlmV2Client.buildAuthenticateMessage(
                    username: username,
                    domain: domain,
                    password: password,
                    challenge: challenge
                )
                let ss2 = Smb2Header(command: Smb2Command.sessionSetup.rawValue, messageId: 2, sessionId: sessionId)
                let (resp2, _) = try await transport.sendCommand(ss2, body: Smb2WireCodec.buildSessionSetupBody(securityBuffer: type3))
                sessionId = resp2.sessionId
            }

            let tcHeader = Smb2Header(command: Smb2Command.treeConnect.rawValue, messageId: 3, sessionId: sessionId)
            let (tcResp, _) = try await transport.sendCommand(
                tcHeader,
                body: Smb2WireCodec.buildTreeConnectBody(uncPath: "\\\\\(host)\\IPC$")
            )
            let treeId = tcResp.treeId

            // Open \srvsvc pipe on IPC$
            let openHeader = Smb2Header(command: Smb2Command.create.rawValue, messageId: 4, treeId: treeId, sessionId: sessionId)
            let (_, openBody) = try await transport.sendCommand(openHeader, body: Smb2WireCodec.buildCreateBody(fileName: "srvsvc"))
            let created = try Smb2WireCodec.parseCreateResponse(openBody)

            // Close handle after validating named pipe open
            let closeHeader = Smb2Header(command: Smb2Command.close.rawValue, messageId: 5, treeId: treeId, sessionId: sessionId)
            _ = try await transport.sendCommand(closeHeader, body: Smb2WireCodec.buildCloseBody(fileId: created.fileId))

            let parsed = SmbShareDiscovery.parseShareList("", host: host)
            return SmbShareListResult(host: host, shares: parsed, errorMessage: nil)
        } catch {
            return SmbShareListResult(
                host: host,
                shares: [],
                errorMessage: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            )
        }
    }
}

public enum SmbShareURIBuilder {
    public static func buildURL(for connection: RemoteConnection) -> String {
        let sharePath = connection.shareName ?? ""
        let normalized = PathUtilities.normalize(connection.remotePath)
        if normalized == "/" {
            return "smb://\(connection.host)/\(sharePath)"
        }
        return "smb://\(connection.host)/\(sharePath)\(normalized)"
    }

    public static func parseConnection(fromURI uri: String) -> RemoteConnection? {
        ConnectionQuickConnectParser.parse(uri)
    }
}

private extension Data {
    mutating func appendUInt16BE(_ value: UInt16) {
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8(value & 0xFF))
    }
}
