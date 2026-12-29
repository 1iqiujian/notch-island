import Darwin
import Dispatch
import Foundation
import NotchIslandDomain
import OSLog

@MainActor
final class TaskSocketServer: TaskEventServing {
    var onTaskEvent: (@MainActor (TaskEventPayload) -> Void)?
    let socketPath: String
    var isRunning: Bool { listener != nil }

    private var listener: TaskSocketListener?
    private var delivery: Task<Void, Never>?
    private let logger = Logger(subsystem: "NotchIsland", category: "TaskSocket")

    init(socketPath: String = TaskSocketAddress.defaultSocketPath()) {
        self.socketPath = socketPath
    }

    func start() {
        guard listener == nil else { return }
        let (events, continuation) = AsyncStream<TaskEventPayload>.makeStream()
        do {
            listener = try TaskSocketListener(path: socketPath, events: continuation)
        } catch {
            continuation.finish()
            logger.error("Could not start task socket: \(String(describing: error), privacy: .public)")
            return
        }
        delivery = Task { @MainActor [weak self] in
            for await payload in events {
                guard !Task.isCancelled else { break }
                self?.onTaskEvent?(payload)
            }
        }
    }

    func stop() {
        delivery?.cancel()
        delivery = nil
        listener?.stop()
        listener = nil
    }

    isolated deinit {
        stop()
    }
}

/// Descriptor sources, decoder, and client buffers are confined to the serial socket queue.
nonisolated private final class TaskSocketListener: @unchecked Sendable {
    private final class Client: @unchecked Sendable {
        let source: any DispatchSourceRead
        var buffer = Data()
        var lineCount = 0

        init(source: any DispatchSourceRead) {
            self.source = source
        }
    }

    private struct SocketIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
    }

    private static let connectionLimit = 16
    private static let lineLimit = 8
    private static let lineByteLimit = 64 * 1024
    private static let clientLifetime: DispatchTimeInterval = .milliseconds(200)

    private let path: String
    private let identity: SocketIdentity
    private let queue = DispatchQueue(label: "NotchIsland.TaskSocket", qos: .utility)
    private let source: any DispatchSourceRead
    private let events: AsyncStream<TaskEventPayload>.Continuation
    private let decoder = JSONDecoder()
    private var clients: [Int32: Client] = [:]
    private var stopped = false

    init(path: String, events: AsyncStream<TaskEventPayload>.Continuation) throws {
        let (fd, identity) = try Self.openListener(at: path)
        self.path = path
        self.identity = identity
        self.events = events
        decoder.dateDecodingStrategy = .iso8601
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptConnections(on: fd) }
        source.setCancelHandler { close(fd) }
        source.activate()
    }

    func stop() {
        queue.sync {
            stopped = true
            source.cancel()
            for client in clients.values { client.source.cancel() }
            clients.removeAll()
            Self.removeSocket(at: path, matching: identity)
            events.finish()
        }
    }

    private func acceptConnections(on fd: Int32) {
        guard !stopped else { return }
        for _ in 0..<Self.connectionLimit {
            let clientFD = Darwin.accept(fd, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                return
            }
            guard clients.count < Self.connectionLimit, Self.configureDescriptor(clientFD) else {
                close(clientFD)
                continue
            }

            let readSource = DispatchSource.makeReadSource(fileDescriptor: clientFD, queue: queue)
            let client = Client(source: readSource)
            clients[clientFD] = client
            readSource.setCancelHandler { close(clientFD) }
            readSource.setEventHandler { [weak self, weak client] in
                guard let self, let client, clients[clientFD] === client else { return }
                readEvents(from: clientFD, client: client)
            }
            readSource.activate()
            queue.asyncAfter(deadline: .now() + Self.clientLifetime) { [weak self, weak client] in
                guard let self, let client, clients[clientFD] === client else { return }
                closeClient(clientFD)
            }
        }
    }

    private func readEvents(from fd: Int32, client: Client) {
        var chunk = [UInt8](repeating: 0, count: 8 * 1024)
        while true {
            let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN { return }
            }
            guard count > 0 else { break }

            client.buffer.append(contentsOf: chunk.prefix(count))
            while let newline = client.buffer.firstIndex(of: 0x0A) {
                let line = client.buffer[..<newline]
                guard line.count <= Self.lineByteLimit else {
                    closeClient(fd)
                    return
                }
                if let payload = try? decoder.decode(TaskEventPayload.self, from: line) {
                    events.yield(payload)
                }
                client.buffer.removeFirst(line.count + 1)
                client.lineCount += 1
                if client.lineCount == Self.lineLimit {
                    closeClient(fd)
                    return
                }
            }
            if client.buffer.count > Self.lineByteLimit { break }
        }
        closeClient(fd)
    }

    private func closeClient(_ fd: Int32) {
        clients.removeValue(forKey: fd)?.source.cancel()
    }

    private static func configureDescriptor(_ fd: Int32) -> Bool {
        fcntl(fd, F_SETFL, O_NONBLOCK) == 0 && fcntl(fd, F_SETFD, FD_CLOEXEC) == 0
    }

    private static func openListener(at path: String) throws -> (Int32, SocketIdentity) {
        var address = sockaddr_un()
        let pathBytes = path.utf8
        let size = MemoryLayout<sockaddr_un>.size
        guard !pathBytes.isEmpty, !pathBytes.contains(0), pathBytes.count < MemoryLayout.size(ofValue: address.sun_path)
        else { throw POSIXError(.EINVAL) }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(size)
        withUnsafeMutableBytes(of: &address.sun_path) { bytes in
            bytes.copyBytes(from: pathBytes)
        }

        let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parent.path) {
            try FileManager.default.createDirectory(
                at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
        }

        return try withUnsafePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                let length = socklen_t(size)
                try clearStaleSocket(at: path, address: socketAddress, length: length)
                let fd = socket(AF_UNIX, SOCK_STREAM, 0)
                guard fd >= 0 else { throw posixError() }
                do {
                    guard configureDescriptor(fd), Darwin.bind(fd, socketAddress, length) == 0
                    else { throw posixError() }
                    let identity = try socketIdentity(at: path)
                    guard chmod(path, 0o600) == 0, Darwin.listen(fd, Int32(connectionLimit)) == 0 else {
                        let error = posixError()
                        removeSocket(at: path, matching: identity)
                        throw error
                    }
                    return (fd, identity)
                } catch {
                    close(fd)
                    throw error
                }
            }
        }
    }

    private static func clearStaleSocket(
        at path: String, address: UnsafePointer<sockaddr>, length: socklen_t
    ) throws {
        let identity: SocketIdentity
        do {
            identity = try socketIdentity(at: path)
        } catch let error as POSIXError where error.code == .ENOENT {
            return
        }

        let probe = socket(AF_UNIX, SOCK_STREAM, 0)
        guard probe >= 0 else { throw posixError() }
        defer { close(probe) }
        guard configureDescriptor(probe) else { throw posixError() }
        guard Darwin.connect(probe, address, length) != 0 else { throw POSIXError(.EADDRINUSE) }
        let connectError = errno
        if connectError == ENOENT { return }
        guard connectError == ECONNREFUSED, try socketIdentity(at: path) == identity else {
            throw POSIXError(.EADDRINUSE)
        }
        guard unlink(path) == 0 || errno == ENOENT else { throw posixError() }
    }

    private static func socketIdentity(at path: String) throws -> SocketIdentity {
        var metadata = stat()
        guard lstat(path, &metadata) == 0 else { throw posixError() }
        guard metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK), metadata.st_uid == geteuid()
        else { throw POSIXError(.EADDRINUSE) }
        return SocketIdentity(device: metadata.st_dev, inode: metadata.st_ino)
    }

    private static func removeSocket(at path: String, matching identity: SocketIdentity) {
        if (try? socketIdentity(at: path)) == identity { unlink(path) }
    }

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
