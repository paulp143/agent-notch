import Darwin
import Foundation

/// Listens on a Unix domain socket and hands every complete message to `onMessage`
/// (called on a background queue). Never writes back to clients.
public final class AgentSocketServer: @unchecked Sendable {
    public enum ServerError: Error, Equatable {
        case pathTooLong
        case anotherInstanceRunning
        case notASocket
        case posix(call: String, code: Int32)
    }

    private let socketURL: URL
    private let readTimeout: TimeInterval
    private let onMessage: @Sendable (Data) -> Void
    private let queue = DispatchQueue(label: "com.agentnotch.agent-socket")
    private let connectionSlots: DispatchSemaphore
    // State below is only touched on `queue`.
    private var listenFD: Int32 = -1
    private var source: DispatchSourceRead?
    private var boundPath: String?

    public init(
        socketURL: URL,
        maxConcurrentConnections: Int = 8,
        readTimeout: TimeInterval = 2,
        onMessage: @escaping @Sendable (Data) -> Void
    ) {
        self.socketURL = socketURL
        self.readTimeout = readTimeout
        self.onMessage = onMessage
        self.connectionSlots = DispatchSemaphore(value: max(1, maxConcurrentConnections))
    }

    deinit {
        source?.cancel()
        if let path = boundPath { unlink(path) }
    }

    public var isRunning: Bool { queue.sync { listenFD >= 0 } }

    /// Synchronous. Must not be called from the server's own queue.
    public func start() throws {
        try queue.sync { try startLocked() }
    }

    /// Idempotent. Removes the socket file only if this instance bound it.
    public func stop() {
        queue.sync { stopLocked() }
    }

    private func startLocked() throws {
        guard listenFD < 0 else { return }
        let path = socketURL.path
        _ = try Self.makeAddress(path) // validates length
        let directory = socketURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        } catch {
            throw ServerError.posix(call: "mkdir", code: Int32(truncatingIfNeeded: (error as NSError).code))
        }
        try removeStaleSocket(at: path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ServerError.posix(call: "socket", code: errno) }
        var success = false
        defer { if !success { close(fd) } }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)

        var address = try Self.makeAddress(path)
        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                bind(fd, raw, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else { throw ServerError.posix(call: "bind", code: errno) }
        guard chmod(path, 0o600) == 0 else {
            let code = errno
            unlink(path)
            throw ServerError.posix(call: "chmod", code: code)
        }
        guard listen(fd, 16) == 0 else {
            let code = errno
            unlink(path)
            throw ServerError.posix(call: "listen", code: code)
        }
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        readSource.setEventHandler { [weak self] in self?.acceptPending() }
        readSource.setCancelHandler { close(fd) }
        listenFD = fd
        source = readSource
        boundPath = path
        success = true
        readSource.resume()
    }

    private func stopLocked() {
        guard listenFD >= 0 else { return }
        source?.cancel() // cancel handler closes the fd
        source = nil
        listenFD = -1
        if let path = boundPath {
            unlink(path)
            boundPath = nil
        }
    }

    private func removeStaleSocket(at path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else { return } // nothing there
        guard (info.st_mode & S_IFMT) == S_IFSOCK else { throw ServerError.notASocket }
        if Self.canConnect(path) { throw ServerError.anotherInstanceRunning }
        guard unlink(path) == 0 else { throw ServerError.posix(call: "unlink", code: errno) }
    }

    private func acceptPending() {
        while listenFD >= 0 {
            let client = accept(listenFD, nil, nil)
            if client < 0 { return } // EAGAIN or error: wait for the next event
            dispatch(client)
        }
    }

    private func dispatch(_ client: Int32) {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else {
            close(client)
            return
        }
        let flags = fcntl(client, F_GETFL)
        if flags >= 0 { _ = fcntl(client, F_SETFL, flags & ~O_NONBLOCK) }
        var one: Int32 = 1
        _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let seconds = Int(readTimeout)
        let micros = Int32((readTimeout - Double(seconds)) * 1_000_000)
        var timeout = timeval(tv_sec: seconds, tv_usec: micros)
        _ = setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        guard connectionSlots.wait(timeout: .now()) == .success else {
            close(client)
            return
        }
        let deadline = Date().addingTimeInterval(readTimeout)
        let slots = connectionSlots
        let handler = onMessage
        DispatchQueue.global(qos: .utility).async {
            defer { slots.signal() }
            let data = Self.readMessage(from: client, deadline: deadline)
            // Hand over before closing: the hook (nc) only exits after close, so events keep their order.
            if let data, !data.isEmpty { handler(data) }
            close(client)
        }
    }

    static func readMessage(from fd: Int32, deadline: Date) -> Data? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = chunk.withUnsafeMutableBytes { raw in recv(fd, raw.baseAddress, raw.count, 0) }
            if count > 0 {
                buffer.append(contentsOf: chunk[0..<count])
                if buffer.count > HookWireProtocol.maxMessageBytes { return nil }
                if buffer.last == 0x0A && HookWireProtocol.isComplete(buffer) { return buffer }
                if Date() > deadline { return nil }
                continue
            }
            if count == 0 { return buffer } // EOF
            if errno == EINTR && Date() <= deadline { continue }
            return HookWireProtocol.isComplete(buffer) ? buffer : nil // timeout or error
        }
    }

    static func makeAddress(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw ServerError.pathTooLong }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return address
    }

    static func canConnect(_ path: String) -> Bool {
        guard var address = try? makeAddress(path) else { return false }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                connect(fd, raw, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        return result == 0
    }
}
