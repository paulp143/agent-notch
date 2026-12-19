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
        let server = AgentSocketServer(socketURL: dir.appendingPathComponent("agent.sock")) { data in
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
        let server = AgentSocketServer(socketURL: longDir.appendingPathComponent("agent.sock")) { _ in }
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
}
