import Darwin
import Foundation

/// An accepted hook connection that waits for one reply (wire version 2, #12).
/// Exactly one of `reply`, `cancel` or a server-side close happens; all methods are thread-safe.
/// Closing without a reply makes the hook print nothing, so Claude Code asks in the terminal.
public final class AgentReplyChannel: @unchecked Sendable {
    public enum CloseReason: Equatable, Sendable {
        case replied
        case cancelled
        case peerClosed
        case timedOut
        case serverStopped
    }

    public let id = UUID()
    public let deadline: Date
    private let peerPID: pid_t
    private let onClose: @Sendable (UUID, CloseReason) -> Void
    private let lock = NSLock()
    private var fd: Int32 // guarded by lock; -1 once closed

    static let writeQueue = DispatchQueue(label: "com.agentnotch.agent-reply", qos: .userInitiated)
    /// <sys/un.h>: SOL_LOCAL = 0, LOCAL_PEERPID = 0x002
    static let solLocal: Int32 = 0
    static let localPeerPID: Int32 = 0x002

    init(fd: Int32, deadline: Date, onClose: @escaping @Sendable (UUID, CloseReason) -> Void) {
        self.fd = fd
        self.deadline = deadline
        self.onClose = onClose
        self.peerPID = Self.peerPID(of: fd)
    }

    deinit {
        if fd >= 0 { Darwin.close(fd) }
    }

    public var isOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return fd >= 0
    }

    /// Sends `data` and closes. Returns false when the channel was already closed.
    @discardableResult
    public func reply(_ data: Data) -> Bool {
        guard let client = take() else { return false }
        Self.writeQueue.async {
            Self.writeAll(data, to: client)
            Darwin.close(client)
        }
        onClose(id, .replied)
        return true
    }

    /// Closes without a reply: Claude Code shows its normal prompt in the terminal.
    @discardableResult
    public func cancel() -> Bool {
        close(reason: .cancelled)
    }

    @discardableResult
    func close(reason: CloseReason) -> Bool {
        guard let client = take() else { return false }
        Darwin.close(client)
        onClose(id, reason)
        return true
    }

    /// True when the hook went away. The half-close nc does after sending its request does not count.
    func isPeerGone() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard fd >= 0 else { return true }
        var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        if poll(&descriptor, 1, 0) > 0, (Int32(descriptor.revents) & (POLLHUP | POLLERR | POLLNVAL)) != 0 {
            return true
        }
        if peerPID > 0, kill(peerPID, 0) != 0, errno == ESRCH { return true }
        return false
    }

    private func take() -> Int32? {
        lock.lock()
        defer { lock.unlock() }
        guard fd >= 0 else { return nil }
        let client = fd
        fd = -1
        return client
    }

    static func writeAll(_ data: Data, to client: Int32) {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let sent = send(client, raw.baseAddress?.advanced(by: offset), raw.count - offset, 0)
                if sent > 0 { offset += sent; continue }
                if sent < 0 && errno == EINTR { continue }
                return
            }
        }
    }

    static func peerPID(of client: Int32) -> pid_t {
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(client, solLocal, localPeerPID, &pid, &size) == 0 else { return 0 }
        return pid
    }
}
