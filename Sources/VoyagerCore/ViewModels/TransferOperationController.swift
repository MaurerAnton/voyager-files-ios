// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public final class TransferOperationController: @unchecked Sendable {
    private let lock = NSLock()
    private var stateValue: OperationState = .idle
    private var lastResultValue: OperationResult?
    public var conflicts = TransferConflictDecisions()
    private var archiveReport: ArchiveExtractionReport?
    private var nextId: Int64 = 0
    private var activeCancellation: TransferCancellation?
    private var activeTask: Task<Void, Never>?

    public init() {}

    public var state: OperationState {
        lock.lock()
        defer { lock.unlock() }
        return stateValue
    }

    public var lastResult: OperationResult? {
        lock.lock()
        defer { lock.unlock() }
        return lastResultValue
    }

    public var cancellation: TransferCancellation? {
        lock.lock()
        defer { lock.unlock() }
        return activeCancellation
    }

    @discardableResult
    public func launch(
        label: UiText,
        cancellable: Bool = true,
        onFailure: ((Error) -> Void)? = nil,
        block: @escaping (TransferCancellation) async throws -> Void,
        onFinished: (() -> Void)? = nil
    ) -> Bool {
        lock.lock()
        if stateValue.isRunning {
            lock.unlock()
            return false
        }
        lastResultValue = nil
        conflicts = TransferConflictDecisions()
        archiveReport = nil
        let token = TransferCancellation()
        activeCancellation = token
        nextId += 1
        let runId = nextId
        stateValue = .running(progress: TransferProgress(label: label), id: runId, cancellable: cancellable, cancelling: false)
        lock.unlock()

        let task = Task { [weak self] in
            guard let self else { return }
            var reportedFailure: Error?
            var outcome: OperationOutcome = .completed
            do {
                try await block(token)
                try token.throwIfCancelled()
            } catch {
                reportedFailure = error
                if token.isCancelled || error is CancellationError || (error as? FileProviderError) == .cancelled {
                    outcome = .cancelled
                } else {
                    outcome = .failed
                }
            }

            self.lock.lock()
            let progress = self.stateValue.progress ?? TransferProgress(label: label)
            let report = self.archiveReport
            self.lastResultValue = OperationResult(
                progress: TransferProgress(
                    label: progress.label,
                    currentItemName: nil,
                    completedItems: progress.completedItems,
                    totalItems: progress.totalItems,
                    transferredBytes: progress.transferredBytes,
                    totalBytes: progress.totalBytes,
                    bytesPerSecond: progress.bytesPerSecond,
                    isScanning: progress.isScanning
                ),
                outcome: outcome,
                archiveReport: report
            )
            self.activeCancellation = nil
            self.activeTask = nil
            self.conflicts = TransferConflictDecisions()
            self.stateValue = .idle
            self.lock.unlock()

            if outcome == .failed, let reportedFailure, let onFailure {
                onFailure(reportedFailure)
            }
            onFinished?()
        }
        lock.lock()
        activeTask = task
        lock.unlock()
        return true
    }

    public func beginCommit() throws {
        lock.lock()
        defer { lock.unlock() }
        if let token = activeCancellation { try token.throwIfCancelled() }
        guard case .running(let progress, let id, _, let cancelling) = stateValue else {
            throw FileProviderError.ioError("No active operation")
        }
        stateValue = .running(progress: progress, id: id, cancellable: false, cancelling: cancelling)
    }

    public func disallowCancel() {
        lock.lock()
        defer { lock.unlock() }
        guard case .running(let progress, let id, true, let cancelling) = stateValue else { return }
        stateValue = .running(progress: progress, id: id, cancellable: false, cancelling: cancelling)
    }

    public func update(progress: TransferProgress) {
        lock.lock()
        defer { lock.unlock() }
        guard case .running(_, let id, let cancellable, let cancelling) = stateValue else { return }
        stateValue = .running(progress: progress, id: id, cancellable: cancellable, cancelling: cancelling)
    }

    public func attachArchiveReport(_ report: ArchiveExtractionReport) {
        lock.lock()
        archiveReport = report
        lock.unlock()
    }

    public func dismissResult() {
        lock.lock()
        lastResultValue = nil
        lock.unlock()
    }

    public func cancel(expectedId: Int64? = nil) {
        lock.lock()
        guard case .running(let progress, let id, let cancellable, _) = stateValue, cancellable else {
            lock.unlock()
            return
        }
        if let expectedId, expectedId != id {
            lock.unlock()
            return
        }
        let token = activeCancellation
        stateValue = .running(progress: progress, id: id, cancellable: cancellable, cancelling: true)
        lock.unlock()
        token?.cancel()
    }

    public func awaitCompletion() async {
        while let task = activeTask {
            _ = await task.value
            if activeTask == nil { break }
        }
    }
}

public final class FileDownloader: @unchecked Sendable {
    public let cacheDirectory: URL

    public init(cacheDirectory: URL? = nil) {
        if let cacheDirectory {
            self.cacheDirectory = cacheDirectory
        } else {
            self.cacheDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("VoyagerRemoteDownloads", isDirectory: true)
        }
    }

    public func download(
        file: FileItem,
        provider: FileProvider,
        cancellation: TransferCancellation? = nil,
        onProgress: ((StreamTransferProgress) -> Void)? = nil
    ) async throws -> URL {
        do {
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        } catch {
            throw FileProviderError.ioError("Could not create download cache directory")
        }
        let safeName = file.name.replacingOccurrences(of: "/", with: "_")
        let destinationURL = cacheDirectory.appendingPathComponent(safeName)
        let data = try await provider.readData(path: file.path)
        if let cancellation { try cancellation.throwIfCancelled() }
        do {
            try data.write(to: destinationURL, options: .atomic)
        } catch {
            throw FileProviderError.ioError("Could not save downloaded file: \(error.localizedDescription)")
        }
        onProgress?(StreamTransferProgress(
            path: file.path,
            bytesTransferred: Int64(data.count),
            totalBytes: Int64(data.count),
            elapsedSeconds: 0
        ))
        return destinationURL
    }
}

public final class FileProviderFactory: @unchecked Sendable {
    private let webDavTransport: WebDavHTTPTransport
    private let sftpTransportFactory: ((RemoteConnection) -> SftpTransport)?
    private let ftpTransportFactory: ((RemoteConnection) -> FtpControlTransport)?
    private let smbTransportFactory: ((RemoteConnection) -> SmbTransport)?
    private let knownHosts: KnownHostsRepository?

    public init(
        webDavTransport: WebDavHTTPTransport = URLSessionWebDavTransport(),
        knownHosts: KnownHostsRepository? = nil,
        sftpTransportFactory: ((RemoteConnection) -> SftpTransport)? = nil,
        ftpTransportFactory: ((RemoteConnection) -> FtpControlTransport)? = nil,
        smbTransportFactory: ((RemoteConnection) -> SmbTransport)? = nil
    ) {
        self.webDavTransport = webDavTransport
        self.knownHosts = knownHosts
        self.sftpTransportFactory = sftpTransportFactory
        self.ftpTransportFactory = ftpTransportFactory
        self.smbTransportFactory = smbTransportFactory
    }

    public func makeProvider(for connection: RemoteConnection) -> FileProvider {
        switch connection.connectionProtocol {
        case .webdav:
            return WebDavFileProvider(connection: connection, transport: webDavTransport)
        case .sftp:
            if let custom = sftpTransportFactory?(connection) {
                return SftpFileProvider(connection: connection, transport: custom)
            }
            let transport = NetworkSftpTransport(
                host: connection.host,
                port: connection.port,
                username: connection.username,
                password: connection.password,
                knownHosts: knownHosts
            )
            return SftpFileProvider(connection: connection, transport: transport)
        case .ftp:
            if let custom = ftpTransportFactory?(connection) {
                return FtpFileProvider(connection: connection, transport: custom)
            }
            return FtpFileProvider(connection: connection, transport: NetworkFtpControlTransport())
        case .smb:
            if let custom = smbTransportFactory?(connection) {
                return SmbFileProvider(connection: connection, transport: custom)
            }
            return SmbFileProvider(connection: connection, transport: nil)
        }
    }

    public func makeLocalProvider(securityScopedURLs: [URL] = []) -> LocalFileProvider {
        LocalFileProvider(securityScopedURLs: securityScopedURLs)
    }
}
