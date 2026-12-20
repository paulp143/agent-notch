import XCTest
@testable import AgentStatusCore

/// Thread-safe holder for the message the test server received.
final class StatusLineMessageBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Data?

    func set(_ data: Data) {
        lock.lock()
        value = data
        lock.unlock()
    }

    var data: Data? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

final class StatusLineScriptTests: XCTestCase {
    let input = Data(#"{"session_id":"s1","rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1797759000}}}"#.utf8)

    func makeDir() throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ansl-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func writeScript(in dir: URL, socketPath: String, foreign: String?) throws -> URL {
        let url = dir.appendingPathComponent("statusline.sh")
        try StatusLineScript.contents(socketPath: socketPath, foreignCommand: foreign)
            .write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    func syntaxCheck(_ url: URL) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-n", url.path]
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    func testContents() {
        let text = StatusLineScript.contents(socketPath: "/x/Application Support/agent.sock", foreignCommand: nil)
        XCTAssertTrue(text.hasPrefix("#!/bin/sh\n"))
        XCTAssertTrue(text.contains("SOCK='/x/Application Support/agent.sock'"))
        XCTAssertTrue(text.contains("AGENTNOTCH-STATUS/1"))
        XCTAssertTrue(text.contains("\n:\n"))
        XCTAssertFalse(text.contains("__FOREIGN__"))
        let withForeign = StatusLineScript.contents(socketPath: "/s", foreignCommand: "echo __SOCKET_PATH__")
        XCTAssertTrue(withForeign.contains("/bin/sh -c 'echo __SOCKET_PATH__'"))
        let plain = StatusLineScript.contents(socketPath: "/s", foreignCommand: nil)
        XCTAssertEqual(StatusLineScript.contents(socketPath: "/s", foreignCommand: "a\0b"), plain)
        XCTAssertEqual(StatusLineScript.contents(socketPath: "/s", foreignCommand: "   "), plain)
    }

    func testPassesShellSyntaxCheck() throws {
        let dir = try makeDir()
        for foreign in [nil, "printf 'it'\"'\"'s'"] as [String?] {
            let url = try writeScript(in: dir, socketPath: dir.appendingPathComponent("agent.sock").path, foreign: foreign)
            XCTAssertEqual(try syntaxCheck(url), 0)
        }
    }

    func testForwardsToSocketAndPrintsNothing() throws {
        let dir = try makeDir()
        let received = XCTestExpectation(description: "status line message")
        let box = StatusLineMessageBox()
        let server = AgentSocketServer(socketURL: dir.appendingPathComponent("agent.sock")) { data, _ in
            box.set(data)
            received.fulfill()
        }
        try server.start()
        addTeardownBlock { server.stop() }
        let url = try writeScript(in: dir, socketPath: dir.appendingPathComponent("agent.sock").path, foreign: nil)

        let result = try runScript(url, stdin: input)
        wait(for: [received], timeout: 2)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout.count, 0)
        let data = try XCTUnwrap(box.data)
        XCTAssertTrue(StatusLineWireProtocol.isStatusLineMessage(data))
        XCTAssertEqual(try StatusLineWireProtocol.parse(data)?.fiveHour?.usedPercentage, 23.5)
    }

    func testPassesThroughForeignOutput() throws {
        let dir = try makeDir()
        let received = XCTestExpectation(description: "status line message")
        let server = AgentSocketServer(socketURL: dir.appendingPathComponent("agent.sock")) { _, _ in
            received.fulfill()
        }
        try server.start()
        addTeardownBlock { server.stop() }
        let url = try writeScript(in: dir, socketPath: dir.appendingPathComponent("agent.sock").path, foreign: "cat")

        let result = try runScript(url, stdin: input)
        wait(for: [received], timeout: 2)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout, input + Data("\n".utf8))
    }

    func testForeignCommandWithSingleQuote() throws {
        let dir = try makeDir()
        let url = try writeScript(in: dir, socketPath: dir.appendingPathComponent("missing.sock").path,
                                  foreign: "printf 'it'\"'\"'s'")
        let result = try runScript(url, stdin: input)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(String(data: result.stdout, encoding: .utf8), "it's")
    }

    func testWithoutSocket() throws {
        let dir = try makeDir()
        let missing = dir.appendingPathComponent("missing.sock").path
        let silent = try runScript(try writeScript(in: dir, socketPath: missing, foreign: nil), stdin: input)
        XCTAssertEqual(silent.status, 0)
        XCTAssertEqual(silent.stdout.count, 0)
        XCTAssertEqual(silent.stderr.count, 0)
        XCTAssertLessThan(silent.elapsed, 0.5)

        let foreign = try runScript(try writeScript(in: dir, socketPath: missing, foreign: "printf hi"), stdin: input)
        XCTAssertEqual(foreign.status, 0)
        XCTAssertEqual(String(data: foreign.stdout, encoding: .utf8), "hi")
        XCTAssertLessThan(foreign.elapsed, 0.5)
    }
}
