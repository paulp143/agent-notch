import Darwin
import Foundation
import os

/// Listens on a Unix domain socket and hands every complete message to `onMessage`
/// (background queue). Version-1 messages are one-way. For version-2 messages (AGENTNOTCH/2, #12) `onMessage` also gets an
/// AgentReplyChannel; the connection then waits without holding a read slot until it is answered, cancelled, times out, the hook goes away or the server stops. `onReplyClosed` runs once per channel on an arbitrary queue and must not call back into the server synchronously. Dropped connections are counted and logged by reason only, never with content.
public final class AgentSocketServer: @unchecked Sendable {
    public enum ServerError: Error, Equatable {
        case pathTooLong
        case anotherInstanceRunning
        case notASocket
        case posix(call: String, code: Int32)
    }

    public static let defaultMaxConcurrentConnections = 32
    public enum DropReason: String, Sendable, CaseIterable {
        case connectionLimit   // all read slots busy: event lost
        case readFailed        // timeout, oversize or read error before a complete message
        case foreignPeer       // other uid
    }
    enum AcceptOutcome: Equatable { case drained, retry, exhausted }
    static let acceptPauseInterval: DispatchTimeInterval = .milliseconds(500)
    private static let log = Logger(subsystem: "com.agentnotch.app", category: "agent-socket")

    private let socketURL: URL
    private let readTimeout: TimeInterval
    private let onMessage: @Sendable (Data, AgentReplyChannel?) -> Void
    private let onReplyClosed: @Sendable (UUID, AgentReplyChannel.CloseReason) -> Void
    private let maxWaitingReplies: Int
    private let queue = DispatchQueue(label: "com.agentnotch.agent-socket")
    private let connectionSlots: DispatchSemaphore
    // State below is only touched on `queue`.
    private var listenFD: Int32 = -1
    private var source: DispatchSourceRead?
    private var boundPath: String?
    private var replyTimeout: TimeInterval
    private var waiting: [UUID: AgentReplyChannel] = [:]
    private var sweepTimer: DispatchSourceTimer?
    private var acceptPaused = false
    private var drops: [DropReason: Int] = [:]

    public init(
        socketURL: URL,
        maxConcurrentConnections: Int = AgentSocketServer.defaultMaxConcurrentConnections,
        readTimeout: TimeInterval = 2,
        replyTimeout: TimeInterval = 57,
        maxWaitingReplies: Int = 32,
        onMessage: @escaping @Sendable (Data, AgentReplyChannel?) -> Void,
        onReplyClosed: @escaping @Sendable (UUID, AgentReplyChannel.CloseReason) -> Void = { _, _ in }
    ) {
        self.socketURL = socketURL
        self.readTimeout = readTimeout
        self.replyTimeout = replyTimeout
        self.maxWaitingReplies = max(1, maxWaitingReplies)
        self.onMessage = onMessage
        self.onReplyClosed = onReplyClosed
        self.connectionSlots = DispatchSemaphore(value: max(1, maxConcurrentConnections))
    }

    deinit {
        sweepTimer?.cancel()
        for channel in waiting.values { channel.close(reason: .serverStopped) }
        source?.cancel()
        if acceptPaused { source?.resume() }
        if let path = boundPath { unlink(path) }
    }

    public var isRunning: Bool { queue.sync { listenFD >= 0 } }

    public func dropCount(_ reason: DropReason) -> Int { queue.sync { drops[reason, default: 0] } }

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
        if acceptPaused { source?.resume(); acceptPaused = false } // a suspended source never runs its cancel handler and must not be released
        source = nil
        listenFD = -1
        if let path = boundPath {
            unlink(path)
            boundPath = nil
        }
        sweepTimer?.cancel()
        sweepTimer = nil
        let open = Array(waiting.values)
        waiting.removeAll()
        for channel in open { channel.close(reason: .serverStopped) }
    }

    private func removeStaleSocket(at path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else { return } // nothing there
        guard (info.st_mode & S_IFMT) == S_IFSOCK else { throw ServerError.notASocket }
        if Self.canConnect(path) { throw ServerError.anotherInstanceRunning }
        guard unlink(path) == 0 else { throw ServerError.posix(call: "unlink", code: errno) }
    }

    private func acceptPending() {
        while listenFD >= 0 && !acceptPaused {
            let client = accept(listenFD, nil, nil)
            if client >= 0 { dispatch(client); continue }
            switch Self.classifyAcceptError(errno) {
            case .retry: continue
            case .drained: return
            case .exhausted: pauseAcceptingLocked(); return // no busy loop on EMFILE/ENFILE
            }
        }
    }

    static func classifyAcceptError(_ code: Int32) -> AcceptOutcome {
        switch code {
        case EAGAIN, EWOULDBLOCK: return .drained
        case EINTR, ECONNABORTED: return .retry
        default: return .exhausted
        }
    }

    static func configureClient(_ fd: Int32, readTimeout: TimeInterval) {
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK) }
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let seconds = Int(readTimeout)
        let micros = Int32((readTimeout - Double(seconds)) * 1_000_000)
        var timeout = timeval(tv_sec: seconds, tv_usec: micros)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var sendTimeout = timeval(tv_sec: 2, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout, socklen_t(MemoryLayout<timeval>.size))
    }

    private func recordDropLocked(_ reason: DropReason) {
        let count = drops[reason, default: 0] + 1
        drops[reason] = count
        // Throttled: log the first drop and then every 100th, so a flood cannot flood the log (counts only, no content).
        if count == 1 || count % 100 == 0 {
            Self.log.error("Dropped hook connection: \(reason.rawValue, privacy: .public) (total \(count, privacy: .public))")
        }
    }

    /// Called from worker threads only.
    private func recordDrop(_ reason: DropReason) {
        queue.sync { recordDropLocked(reason) }
    }

    private func pauseAcceptingLocked() {
        guard let source, !acceptPaused else { return }
        acceptPaused = true
        source.suspend()
        Self.log.error("Accept paused: descriptor limit")
        queue.asyncAfter(deadline: .now() + Self.acceptPauseInterval) { [weak self] in self?.resumeAcceptingLocked() }
    }

    private func resumeAcceptingLocked() {
        guard acceptPaused else { return }
        acceptPaused = false
        source?.resume()
    }

    func simulateAcceptExhaustionForTesting() {
        queue.sync { pauseAcceptingLocked() }
    }

    private func dispatch(_ client: Int32) {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else {
            recordDropLocked(.foreignPeer)
            close(client)
            return
        }
        Self.configureClient(client, readTimeout: readTimeout)

        guard connectionSlots.wait(timeout: .now()) == .success else {
            recordDropLocked(.connectionLimit)
            close(client)
            return
        }
        let deadline = Date().addingTimeInterval(readTimeout)
        let slots = connectionSlots
        let handler = onMessage
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let read = Self.readMessage(from: client, deadline: deadline)
            guard let data = read, !data.isEmpty else {
                // `read == nil` means timeout, oversize or read error. An empty message (EOF probe such as canConnect) is not a drop.
                if read == nil { self?.recordDrop(.readFailed) }
                slots.signal()
                close(client)
                return
            }
            if HookWireProtocol.expectsReply(data), let channel = self?.makeReplyChannel(for: client) {
                slots.signal()
                handler(data, channel) // the channel owns `client` now
                return
            }
            handler(data, nil)
            slots.signal() // before close: the next hook can take the slot as soon as this one sees EOF
            close(client) // Hand over before closing: the hook (nc) only exits after close, so events keep their order.
        }
    }

    /// Registers a reply channel unless the server stopped or too many hooks already wait.
    private func makeReplyChannel(for client: Int32) -> AgentReplyChannel? {
        queue.sync {
            guard listenFD >= 0 else { return nil }
            waiting = waiting.filter { $0.value.isOpen }
            guard waiting.count < maxWaitingReplies else { return nil }
            let channel = AgentReplyChannel(fd: client, deadline: Date().addingTimeInterval(replyTimeout),
                                            onClose: onReplyClosed)
            waiting[channel.id] = channel
            ensureSweepTimerLocked()
            return channel
        }
    }

    private func ensureSweepTimerLocked() {
        guard sweepTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500), leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.sweepWaiting() }
        sweepTimer = timer
        timer.resume()
    }

    private func sweepWaiting() {
        let now = Date()
        for (id, channel) in waiting {
            if !channel.isOpen {
                waiting[id] = nil
            } else if now >= channel.deadline {
                channel.close(reason: .timedOut)
                waiting[id] = nil
            } else if channel.isPeerGone() {
                channel.close(reason: .peerClosed)
                waiting[id] = nil
            }
        }
        if waiting.isEmpty {
            sweepTimer?.cancel()
            sweepTimer = nil
        }
    }

    public var waitingReplyCount: Int { queue.sync { waiting.values.filter { $0.isOpen }.count } }

    public func setReplyTimeout(_ seconds: TimeInterval) {
        queue.async { self.replyTimeout = max(1, seconds) }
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
