import XCTest
@testable import AgentStatusCore

struct ScriptResult {
    let status: Int32
    let stdout: Data
    let stderr: Data
    let elapsed: TimeInterval
}

func runScript(_ url: URL, stdin: Data) throws -> ScriptResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [url.path]
    let input = Pipe(), output = Pipe(), errors = Pipe()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = errors
    let start = Date()
    try process.run()
    input.fileHandleForWriting.write(stdin)
    try input.fileHandleForWriting.close()
    process.waitUntilExit()
    let out = output.fileHandleForReading.readDataToEndOfFile()
    let err = errors.fileHandleForReading.readDataToEndOfFile()
    return ScriptResult(status: process.terminationStatus, stdout: out, stderr: err, elapsed: Date().timeIntervalSince(start))
}

final class PermissionHookScriptTests: XCTestCase {
    func makeDir() throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ansh-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// Writes the hook script for `socketPath` into `dir` and makes it executable.
    func writeScript(in dir: URL, socketPath: String) throws -> URL {
        let url = dir.appendingPathComponent("hook.sh")
        try PermissionHookScript.contents(socketPath: socketPath).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    func permissionStdin(_ session: String = "p1") -> Data {
        Data("{\"session_id\":\"\(session)\",\"hook_event_name\":\"PermissionRequest\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ls\"}}\n".utf8)
    }

    func testContents() {
        let text = PermissionHookScript.contents(socketPath: "/x/Application Support/agent.sock")
        XCTAssertTrue(text.hasPrefix("#!/bin/sh\n"))
        XCTAssertTrue(text.contains("SOCK='/x/Application Support/agent.sock'"))
        XCTAssertTrue(text.contains("AGENTNOTCH/2"))
        XCTAssertTrue(text.contains("/usr/bin/nc -U \"$SOCK\""))
        XCTAssertFalse(text.contains(" -w "))
    }

    func testTimeoutHelpers() {
        XCTAssertEqual(PermissionHookScript.clampedTimeout(5), 15)
        XCTAssertEqual(PermissionHookScript.clampedTimeout(9999), 600)
        XCTAssertEqual(PermissionHookScript.replyTimeout(forHookTimeout: 60), 57)
        XCTAssertEqual(PermissionHookScript.replyTimeout(forHookTimeout: 15), 12)
    }

    func testScriptPassesShellSyntaxCheck() throws {
        let dir = try makeDir()
        let url = try writeScript(in: dir, socketPath: dir.appendingPathComponent("agent.sock").path)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-n", url.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    func testSilentWithoutSocket() throws {
        let dir = try makeDir()
        let url = try writeScript(in: dir, socketPath: dir.appendingPathComponent("missing.sock").path)
        let result = try runScript(url, stdin: permissionStdin())
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout.count, 0)
        XCTAssertEqual(result.stderr.count, 0)
        XCTAssertLessThan(result.elapsed, 0.5)
    }

    func testPrintsReply() throws {
        let dir = try makeDir()
        let seen = XCTestExpectation(description: "v2 message with reply header")
        let server = AgentSocketServer(socketURL: dir.appendingPathComponent("agent.sock")) { data, channel in
            if HookWireProtocol.expectsReply(data) { seen.fulfill() }
            channel?.reply(PermissionResponseBuilder.json(for: .allow))
        }
        try server.start()
        addTeardownBlock { server.stop() }
        let url = try writeScript(in: dir, socketPath: dir.appendingPathComponent("agent.sock").path)

        let result = try runScript(url, stdin: permissionStdin())
        wait(for: [seen], timeout: 2)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout, PermissionResponseBuilder.json(for: .allow))
    }

    func testPrintsQuestionReplyUnchanged() throws {
        let reply = PermissionResponseBuilder.json(for: .allowWithInput(Data(#"{"questions":[{"question":"Welche Früchte?","options":[{"label":"Äpfel"},{"label":"Kirschen 🍒"}]}],"answers":{"Welche Früchte?":"Äpfel, Kirschen 🍒"}}"#.utf8)))
        XCTAssertFalse(reply.isEmpty)
        let dir = try makeDir()
        let server = AgentSocketServer(socketURL: dir.appendingPathComponent("agent.sock")) { _, channel in
            channel?.reply(reply)
        }
        try server.start()
        addTeardownBlock { server.stop() }
        let url = try writeScript(in: dir, socketPath: dir.appendingPathComponent("agent.sock").path)

        let result = try runScript(url, stdin: permissionStdin())
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout, reply)
    }

    func testCancelledPrintsNothing() throws {
        let dir = try makeDir()
        let server = AgentSocketServer(socketURL: dir.appendingPathComponent("agent.sock")) { _, channel in
            channel?.cancel()
        }
        try server.start()
        addTeardownBlock { server.stop() }
        let url = try writeScript(in: dir, socketPath: dir.appendingPathComponent("agent.sock").path)

        let result = try runScript(url, stdin: permissionStdin())
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout.count, 0)
        XCTAssertLessThan(result.elapsed, 2)
    }

    func testGarbageReplyPrintsNothing() throws {
        let dir = try makeDir()
        let server = AgentSocketServer(socketURL: dir.appendingPathComponent("agent.sock")) { _, channel in
            channel?.reply(Data("hello\n".utf8))
        }
        try server.start()
        addTeardownBlock { server.stop() }
        let url = try writeScript(in: dir, socketPath: dir.appendingPathComponent("agent.sock").path)

        let result = try runScript(url, stdin: permissionStdin())
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout.count, 0)
    }
}
