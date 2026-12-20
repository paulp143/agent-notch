import Darwin
import XCTest
@testable import AgentStatusCore

final class Inbox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Data] = []
    let expectedSessionID: String
    let validArrived: XCTestExpectation

    init(expectedSessionID: String) {
        self.expectedSessionID = expectedSessionID
        self.validArrived = XCTestExpectation(description: "valid message \(expectedSessionID)")
    }

    func add(_ data: Data) {
        lock.lock()
        storage.append(data)
        lock.unlock()
        if let event = try? HookWireProtocol.parse(data), event.sessionID == expectedSessionID {
            validArrived.fulfill()
        }
    }

    var items: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

/// Connects, sends all bytes, closes the write side, then closes. Returns false if connect fails.
@discardableResult
func sendRaw(_ data: Data, to path: String, closeEarly: Bool = false) -> Bool {
    guard var address = try? AgentSocketServer.makeAddress(path) else { return false }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    var one: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    let connected = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connected == 0 else { return false }
    let bytes = closeEarly ? data.prefix(data.count / 2) : data
    bytes.withUnsafeBytes { raw in
        var offset = 0
        while offset < raw.count {
            let sent = send(fd, raw.baseAddress?.advanced(by: offset), raw.count - offset, 0)
            if sent <= 0 { break }
            offset += sent
        }
    }
    shutdown(fd, SHUT_WR)
    return true
}

final class ChannelBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedChannels: [AgentReplyChannel] = []
    private var storedReasons: [AgentReplyChannel.CloseReason] = []
    private var storedNilCount = 0
    let gotChannel = XCTestExpectation(description: "channel")
    let gotOneWay = XCTestExpectation(description: "one-way")
    let gotClose = XCTestExpectation(description: "close")

    init() {
        for expectation in [gotChannel, gotOneWay, gotClose] { expectation.assertForOverFulfill = false }
    }

    func received(_ data: Data, _ channel: AgentReplyChannel?) {
        lock.lock()
        if let channel { storedChannels.append(channel) } else { storedNilCount += 1 }
        lock.unlock()
        if channel != nil { gotChannel.fulfill() } else { gotOneWay.fulfill() }
    }

    func closed(_ id: UUID, _ reason: AgentReplyChannel.CloseReason) {
        lock.lock()
        storedReasons.append(reason)
        lock.unlock()
        gotClose.fulfill()
    }

    var channels: [AgentReplyChannel] { lock.lock(); defer { lock.unlock() }; return storedChannels }
    var reasons: [AgentReplyChannel.CloseReason] { lock.lock(); defer { lock.unlock() }; return storedReasons }
    var nilCount: Int { lock.lock(); defer { lock.unlock() }; return storedNilCount }
}

func v2Message(_ session: String) -> Data {
    Data("AGENTNOTCH/2 -\n{\"session_id\":\"\(session)\",\"hook_event_name\":\"PermissionRequest\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ls\"}}\n".utf8)
}

/// connect, send, shutdown(SHUT_WR), recv until EOF. Data() = closed without reply; nil = timeout or connect error.
func sendAndReadReply(_ data: Data, to path: String, timeout: TimeInterval = 5) -> Data? {
    guard var address = try? AgentSocketServer.makeAddress(path) else { return nil }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var one: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
    _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    let connected = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connected == 0 else { return nil }
    data.withUnsafeBytes { raw in
        var offset = 0
        while offset < raw.count {
            let sent = send(fd, raw.baseAddress?.advanced(by: offset), raw.count - offset, 0)
            if sent <= 0 { break }
            offset += sent
        }
    }
    shutdown(fd, SHUT_WR)
    var result = Data()
    var chunk = [UInt8](repeating: 0, count: 4096)
    while true {
        let count = chunk.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
        if count > 0 { result.append(contentsOf: chunk[0..<count]); continue }
        if count == 0 { return result }
        if errno == EINTR { continue }
        return nil
    }
}

func makeReplyServer(_ dir: URL, box: ChannelBox, replyTimeout: TimeInterval = 30,
                     maxWaiting: Int = 32, maxConcurrent: Int = 8) throws -> AgentSocketServer {
    let server = AgentSocketServer(
        socketURL: dir.appendingPathComponent("agent.sock"),
        maxConcurrentConnections: maxConcurrent,
        replyTimeout: replyTimeout,
        maxWaitingReplies: maxWaiting,
        onMessage: { data, channel in box.received(data, channel) },
        onReplyClosed: { id, reason in box.closed(id, reason) }
    )
    try server.start()
    return server
}

/// Result of a client that runs `sendAndReadReply` on a background queue.
final class ReplyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedData: Data?
    let done = XCTestExpectation(description: "client finished")

    func finish(_ data: Data?) {
        lock.lock()
        storedData = data
        lock.unlock()
        done.fulfill()
    }

    var data: Data? { lock.lock(); defer { lock.unlock() }; return storedData }
}

func startClient(_ message: Data, path: String) -> ReplyBox {
    let box = ReplyBox()
    DispatchQueue.global().async { box.finish(sendAndReadReply(message, to: path)) }
    return box
}

/// Connects, sends the message and closes only the write side. Returns the open descriptor (-1 on failure).
func openHalfClosedClient(_ message: Data, path: String) -> Int32 {
    guard var address = try? AgentSocketServer.makeAddress(path) else { return -1 }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return -1 }
    var one: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    let connected = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connected == 0 else { close(fd); return -1 }
    message.withUnsafeBytes { raw in
        var offset = 0
        while offset < raw.count {
            let sent = send(fd, raw.baseAddress?.advanced(by: offset), raw.count - offset, 0)
            if sent <= 0 { break }
            offset += sent
        }
    }
    shutdown(fd, SHUT_WR)
    return fd
}

/// Connects and sends a partial message without a newline, keeping the connection open. Returns the descriptor (-1 on failure).
func openPartialClient(_ path: String) -> Int32 {
    guard var address = try? AgentSocketServer.makeAddress(path) else { return -1 }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return -1 }
    let connected = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connected == 0 else { close(fd); return -1 }
    let partial = Array("AGENTNOTCH/1 -".utf8)
    _ = partial.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
    return fd
}

final class AgentSocketServerTests: XCTestCase {
    func makeDir() throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ansc-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func permissions(_ path: String) throws -> Int? {
        (try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue
    }

    func makeServer(_ dir: URL, inbox: Inbox? = nil) -> AgentSocketServer {
        let server = AgentSocketServer(socketURL: dir.appendingPathComponent("agent.sock")) { data, _ in
            inbox?.add(data)
        }
        addTeardownBlock {
            server.stop()
            try? FileManager.default.removeItem(at: dir)
        }
        return server
    }

    func testEndToEndWithHookScript() throws {
        let dir = try makeDir()
        let inbox = Inbox(expectedSessionID: "e2e-1")
        let server = makeServer(dir, inbox: inbox)
        try server.start()

        let scriptURL = dir.appendingPathComponent("hook.sh")
        try HookScript.contents(socketPath: dir.appendingPathComponent("agent.sock").path)
            .write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [scriptURL.path]
        let stdin = Pipe()
        process.standardInput = stdin
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        let start = Date()
        try process.run()
        stdin.fileHandleForWriting.write(Data(#"{"session_id":"e2e-1","hook_event_name":"UserPromptSubmit","cwd":"/tmp/demo"}"#.utf8))
        try stdin.fileHandleForWriting.close()
        process.waitUntilExit()

        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
        wait(for: [inbox.validArrived], timeout: 3)
    }

    func testSocketPermissions() throws {
        let dir = try makeDir()
        let server = makeServer(dir)
        try server.start()
        XCTAssertEqual(try permissions(dir.appendingPathComponent("agent.sock").path), 0o600)
        XCTAssertEqual(try permissions(dir.path), 0o700)
        XCTAssertTrue(server.isRunning)
    }

    func testStaleSocketReplaced() throws {
        let dir = try makeDir()
        let path = dir.appendingPathComponent("agent.sock").path
        var address = try AgentSocketServer.makeAddress(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        _ = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                Darwin.bind(fd, raw, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        close(fd)

        let server = makeServer(dir)
        try server.start()
        XCTAssertTrue(server.isRunning)
    }

    func testSecondInstanceRejected() throws {
        let dir = try makeDir()
        let first = makeServer(dir)
        try first.start()
        let second = makeServer(dir)
        XCTAssertThrowsError(try second.start()) { error in
            XCTAssertEqual(error as? AgentSocketServer.ServerError, .anotherInstanceRunning)
        }
    }

    func testRegularFileNotDeleted() throws {
        let dir = try makeDir()
        let file = dir.appendingPathComponent("agent.sock")
        try Data("keep".utf8).write(to: file)
        let server = makeServer(dir)
        XCTAssertThrowsError(try server.start()) { error in
            XCTAssertEqual(error as? AgentSocketServer.ServerError, .notASocket)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testPathTooLong() throws {
        let dir = try makeDir()
        let longDir = dir.appendingPathComponent(String(repeating: "a", count: 120))
        let server = AgentSocketServer(socketURL: longDir.appendingPathComponent("agent.sock")) { _, _ in }
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        XCTAssertThrowsError(try server.start()) { error in
            XCTAssertEqual(error as? AgentSocketServer.ServerError, .pathTooLong)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: longDir.path))
    }

    func testGarbageDoesNotCrash() throws {
        let dir = try makeDir()
        let inbox = Inbox(expectedSessionID: "ok")
        let server = makeServer(dir, inbox: inbox)
        try server.start()
        let path = dir.appendingPathComponent("agent.sock").path

        sendRaw(Data("garbage".utf8), to: path)
        sendRaw(Data(count: 5 * 1024 * 1024), to: path)
        let valid = Data(#"AGENTNOTCH/1 -\#n{"session_id":"half","hook_event_name":"Stop"}"#.utf8)
        sendRaw(valid, to: path, closeEarly: true)
        sendRaw(Data(), to: path)
        sendRaw(Data("AGENTNOTCH/1 -\n{\"session_id\":\"ok\",\"hook_event_name\":\"Stop\"}\n".utf8), to: path)

        wait(for: [inbox.validArrived], timeout: 3)
        let parsed = inbox.items.filter { (try? HookWireProtocol.parse($0)) != nil }
        XCTAssertEqual(parsed.count, 1)
        XCTAssertTrue(inbox.items.allSatisfy { $0.count <= HookWireProtocol.maxMessageBytes })
    }

    /// Starts a reply server in a temp directory; returns the socket path and the server.
    func replyFixture(box: ChannelBox, replyTimeout: TimeInterval = 30, maxWaiting: Int = 32,
                      maxConcurrent: Int = 8) throws -> (path: String, server: AgentSocketServer) {
        let dir = try makeDir()
        let server = try makeReplyServer(dir, box: box, replyTimeout: replyTimeout,
                                         maxWaiting: maxWaiting, maxConcurrent: maxConcurrent)
        addTeardownBlock {
            server.stop()
            try? FileManager.default.removeItem(at: dir)
        }
        return (dir.appendingPathComponent("agent.sock").path, server)
    }

    func testReplyReachesWaitingClient() throws {
        let box = ChannelBox()
        let (path, _) = try replyFixture(box: box)
        let client = startClient(v2Message("r1"), path: path)
        wait(for: [box.gotChannel], timeout: 5)
        Thread.sleep(forTimeInterval: 1.5)
        guard let channel = box.channels.first else {
            XCTFail("no reply channel")
            return
        }
        XCTAssertTrue(channel.isOpen)
        XCTAssertTrue(box.reasons.isEmpty)
        XCTAssertTrue(channel.reply(Data("{\"ok\":1}\n".utf8)))
        wait(for: [client.done], timeout: 5)
        XCTAssertEqual(client.data, Data("{\"ok\":1}\n".utf8))
        wait(for: [box.gotClose], timeout: 5)
        XCTAssertEqual(box.reasons, [.replied])
    }

    func testOneWayMessageGetsNoChannel() throws {
        let box = ChannelBox()
        let (path, _) = try replyFixture(box: box)
        let client = startClient(Data("AGENTNOTCH/1 -\n{\"session_id\":\"x\",\"hook_event_name\":\"Stop\"}\n".utf8), path: path)
        wait(for: [box.gotOneWay, client.done], timeout: 5)
        XCTAssertEqual(box.nilCount, 1)
        XCTAssertEqual(client.data, Data())
    }

    func testCancelClosesWithoutReply() throws {
        let box = ChannelBox()
        let (path, _) = try replyFixture(box: box)
        let client = startClient(v2Message("c1"), path: path)
        wait(for: [box.gotChannel], timeout: 5)
        guard let channel = box.channels.first else {
            XCTFail("no reply channel")
            return
        }
        XCTAssertTrue(channel.cancel())
        wait(for: [client.done], timeout: 5)
        XCTAssertEqual(client.data, Data())
        wait(for: [box.gotClose], timeout: 5)
        XCTAssertEqual(box.reasons, [.cancelled])
    }

    func testReplyTimeout() throws {
        let box = ChannelBox()
        let (path, _) = try replyFixture(box: box, replyTimeout: 1)
        let client = startClient(v2Message("t1"), path: path)
        wait(for: [client.done, box.gotClose], timeout: 3)
        XCTAssertEqual(client.data, Data())
        XCTAssertEqual(box.reasons, [.timedOut])
    }

    func testHalfClosedThenClosedClientIsDetected() throws {
        let box = ChannelBox()
        let (path, _) = try replyFixture(box: box)
        let fd = openHalfClosedClient(v2Message("h1"), path: path)
        XCTAssertGreaterThanOrEqual(fd, 0)
        wait(for: [box.gotChannel], timeout: 5)
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertTrue(box.reasons.isEmpty)
        close(fd)
        wait(for: [box.gotClose], timeout: 3)
        XCTAssertEqual(box.reasons, [.peerClosed])
    }

    func testKilledHookIsDetected() throws {
        let box = ChannelBox()
        let (path, _) = try replyFixture(box: box)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        process.arguments = ["-U", path]
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        input.fileHandleForWriting.write(v2Message("k1"))
        try input.fileHandleForWriting.close()
        wait(for: [box.gotChannel], timeout: 5)
        Thread.sleep(forTimeInterval: 1.2)
        XCTAssertTrue(process.isRunning)
        process.terminate()
        process.waitUntilExit()
        wait(for: [box.gotClose], timeout: 3)
        XCTAssertEqual(box.reasons, [.peerClosed])
    }

    func testStopClosesWaitingChannels() throws {
        let box = ChannelBox()
        let (path, server) = try replyFixture(box: box)
        let client = startClient(v2Message("s1"), path: path)
        wait(for: [box.gotChannel], timeout: 5)
        server.stop()
        wait(for: [client.done, box.gotClose], timeout: 5)
        XCTAssertEqual(client.data, Data())
        XCTAssertEqual(box.reasons, [.serverStopped])
        XCTAssertEqual(server.waitingReplyCount, 0)
    }

    func testWaitingDoesNotBlockReadSlots() throws {
        let box = ChannelBox()
        let (path, _) = try replyFixture(box: box, maxConcurrent: 1)
        let client = startClient(v2Message("w1"), path: path)
        wait(for: [box.gotChannel], timeout: 5)
        sendRaw(Data("AGENTNOTCH/1 -\n{\"session_id\":\"w2\",\"hook_event_name\":\"Stop\"}\n".utf8), to: path)
        wait(for: [box.gotOneWay], timeout: 3)
        box.channels.first?.cancel()
        wait(for: [client.done], timeout: 5)
    }

    func testMaxWaitingReplies() throws {
        let box = ChannelBox()
        let (path, _) = try replyFixture(box: box, maxWaiting: 1)
        let first = startClient(v2Message("m1"), path: path)
        wait(for: [box.gotChannel], timeout: 5)
        let second = startClient(v2Message("m2"), path: path)
        wait(for: [box.gotOneWay, second.done], timeout: 3)
        XCTAssertEqual(box.nilCount, 1)
        XCTAssertEqual(second.data, Data())
        box.channels.first?.cancel()
        wait(for: [first.done], timeout: 5)
    }

    func testReplyOnlyOnce() throws {
        let box = ChannelBox()
        let (path, _) = try replyFixture(box: box)
        let client = startClient(v2Message("o1"), path: path)
        wait(for: [box.gotChannel], timeout: 5)
        guard let channel = box.channels.first else {
            XCTFail("no reply channel")
            return
        }
        XCTAssertTrue(channel.reply(Data("first\n".utf8)))
        XCTAssertFalse(channel.reply(Data("second\n".utf8)))
        XCTAssertFalse(channel.cancel())
        wait(for: [client.done], timeout: 5)
        XCTAssertEqual(client.data, Data("first\n".utf8))
        wait(for: [box.gotClose], timeout: 5)
        XCTAssertEqual(box.reasons, [.replied])
    }

    func testStopRemovesSocket() throws {
        let dir = try makeDir()
        let server = makeServer(dir)
        try server.start()
        let path = dir.appendingPathComponent("agent.sock").path
        server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertFalse(server.isRunning)
        server.stop()
    }

    func makeLimitServer(_ dir: URL, inbox: Inbox, maxConcurrent: Int, readTimeout: TimeInterval) throws -> AgentSocketServer {
        let server = AgentSocketServer(socketURL: dir.appendingPathComponent("agent.sock"),
                                       maxConcurrentConnections: maxConcurrent,
                                       readTimeout: readTimeout) { data, _ in inbox.add(data) }
        addTeardownBlock {
            server.stop()
            try? FileManager.default.removeItem(at: dir)
        }
        try server.start()
        return server
    }

    func testDefaultConnectionLimitIs32() {
        XCTAssertEqual(AgentSocketServer.defaultMaxConcurrentConnections, 32)
    }

    func testFullConnectionLimitDropsAndCounts() throws {
        let dir = try makeDir()
        let inbox = Inbox(expectedSessionID: "lim-c")
        let server = try makeLimitServer(dir, inbox: inbox, maxConcurrent: 1, readTimeout: 2)
        let path = dir.appendingPathComponent("agent.sock").path

        let partial = openPartialClient(path)
        XCTAssertGreaterThanOrEqual(partial, 0)
        // No fixed sleep: the kernel backlog is FIFO and the server accepts serially, so connection A
        // always holds the only slot before connection B is handled. B's reply (EOF) arrives only after
        // the drop was recorded; the bounded poll below just guards against scheduling jitter.
        let reply = sendAndReadReply(Data("AGENTNOTCH/1 -\n{\"session_id\":\"lim-b\",\"hook_event_name\":\"Stop\"}\n".utf8), to: path)
        XCTAssertEqual(reply, Data())
        let pollDeadline = Date().addingTimeInterval(3)
        while server.dropCount(.connectionLimit) < 1 && Date() < pollDeadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertEqual(server.dropCount(.connectionLimit), 1)
        XCTAssertFalse(inbox.items.contains { (try? HookWireProtocol.parse($0))?.sessionID == "lim-b" })
        close(partial)
    }

    func testReadTimeoutClosesAndReleasesSlot() throws {
        let dir = try makeDir()
        let inbox = Inbox(expectedSessionID: "slot-ok")
        let server = try makeLimitServer(dir, inbox: inbox, maxConcurrent: 1, readTimeout: 0.3)
        let path = dir.appendingPathComponent("agent.sock").path

        let partial = openPartialClient(path)
        XCTAssertGreaterThanOrEqual(partial, 0)
        defer { close(partial) }
        var tv = timeval(tv_sec: 2, tv_usec: 0)
        _ = setsockopt(partial, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var byte: UInt8 = 0
        XCTAssertEqual(recv(partial, &byte, 1, 0), 0) // server closes after the read timeout

        XCTAssertEqual(server.dropCount(.readFailed), 1)
        sendRaw(Data("AGENTNOTCH/1 -\n{\"session_id\":\"slot-ok\",\"hook_event_name\":\"Stop\"}\n".utf8), to: path)
        wait(for: [inbox.validArrived], timeout: 3)
    }

    func testSlotReleasedAfterEachOneWayMessage() throws {
        let dir = try makeDir()
        let inbox = Inbox(expectedSessionID: "seq-1")
        let server = try makeLimitServer(dir, inbox: inbox, maxConcurrent: 1, readTimeout: 2)
        let path = dir.appendingPathComponent("agent.sock").path

        for index in 1...3 {
            let message = Data("AGENTNOTCH/1 -\n{\"session_id\":\"seq-\(index)\",\"hook_event_name\":\"Stop\"}\n".utf8)
            XCTAssertEqual(sendAndReadReply(message, to: path), Data())
        }
        XCTAssertEqual(inbox.items.count, 3)
        XCTAssertEqual(server.dropCount(.connectionLimit), 0)
    }

    func testEmptyConnectionIsNotADrop() throws {
        let dir = try makeDir()
        let inbox = Inbox(expectedSessionID: "empty-ok")
        let server = try makeLimitServer(dir, inbox: inbox, maxConcurrent: 8, readTimeout: 2)
        let path = dir.appendingPathComponent("agent.sock").path

        sendRaw(Data(), to: path)
        sendRaw(Data("AGENTNOTCH/1 -\n{\"session_id\":\"empty-ok\",\"hook_event_name\":\"Stop\"}\n".utf8), to: path)
        wait(for: [inbox.validArrived], timeout: 3)
        XCTAssertEqual(server.dropCount(.readFailed), 0)
    }

    func testAcceptErrorClassification() {
        XCTAssertEqual(AgentSocketServer.classifyAcceptError(EAGAIN), .drained)
        XCTAssertEqual(AgentSocketServer.classifyAcceptError(EWOULDBLOCK), .drained)
        XCTAssertEqual(AgentSocketServer.classifyAcceptError(EINTR), .retry)
        XCTAssertEqual(AgentSocketServer.classifyAcceptError(ECONNABORTED), .retry)
        for code in [EMFILE, ENFILE, ENOBUFS, ENOMEM, EBADF] {
            XCTAssertEqual(AgentSocketServer.classifyAcceptError(code), .exhausted)
        }
    }

    func testConfigureClientSetsCloexecAndBlocking() throws {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer { close(fds[0]); close(fds[1]) }
        _ = fcntl(fds[0], F_SETFL, fcntl(fds[0], F_GETFL) | O_NONBLOCK)

        AgentSocketServer.configureClient(fds[0], readTimeout: 1.5)

        XCTAssertNotEqual(fcntl(fds[0], F_GETFD) & FD_CLOEXEC, 0)
        XCTAssertEqual(fcntl(fds[0], F_GETFL) & O_NONBLOCK, 0)
        var timeout = timeval()
        var length = socklen_t(MemoryLayout<timeval>.size)
        XCTAssertEqual(getsockopt(fds[0], SOL_SOCKET, SO_RCVTIMEO, &timeout, &length), 0)
        XCTAssertEqual(timeout.tv_sec, 1)
        XCTAssertEqual(timeout.tv_usec, 500_000)
        var noSigPipe: Int32 = 0
        length = socklen_t(MemoryLayout<Int32>.size)
        XCTAssertEqual(getsockopt(fds[0], SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, &length), 0)
        XCTAssertEqual(noSigPipe, 1)
    }

    func testStopWhileAcceptPausedDoesNotCrash() throws {
        let dir = try makeDir()
        let server = makeServer(dir)
        try server.start()
        server.simulateAcceptExhaustionForTesting()
        server.stop()
        XCTAssertFalse(server.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("agent.sock").path))
    }

    func testAcceptResumesAfterPause() throws {
        let dir = try makeDir()
        let inbox = Inbox(expectedSessionID: "resume-ok")
        let server = makeServer(dir, inbox: inbox)
        try server.start()
        server.simulateAcceptExhaustionForTesting()
        sendRaw(Data("AGENTNOTCH/1 -\n{\"session_id\":\"resume-ok\",\"hook_event_name\":\"Stop\"}\n".utf8),
                to: dir.appendingPathComponent("agent.sock").path)
        wait(for: [inbox.validArrived], timeout: 3)
    }
}
