import XCTest
@testable import AgentStatusCore

final class HookScriptTests: XCTestCase {
    func testShellSingleQuoted() {
        XCTAssertEqual(HookScript.shellSingleQuoted("a'b c"), #"'a'\''b c'"#)
    }

    func testContentsContainsQuotedPath() {
        let contents = HookScript.contents(socketPath: "/x/Application Support/agent.sock")
        XCTAssertTrue(contents.contains("SOCK='/x/Application Support/agent.sock'"))
        XCTAssertTrue(contents.hasPrefix("#!/bin/sh\n"))
        XCTAssertTrue(contents.contains("/usr/bin/nc -U -w 1"))
    }

    func testSilentWithoutSocket() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hs-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let scriptURL = dir.appendingPathComponent("hook.sh")
        let contents = HookScript.contents(socketPath: dir.appendingPathComponent("missing.sock").path)
        try contents.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [scriptURL.path]
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        let start = Date()
        try process.run()
        stdin.fileHandleForWriting.write(Data(#"{"session_id":"t","hook_event_name":"Stop"}"#.utf8))
        try stdin.fileHandleForWriting.close()
        process.waitUntilExit()
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(stdout.fileHandleForReading.readDataToEndOfFile().count, 0)
        XCTAssertEqual(stderr.fileHandleForReading.readDataToEndOfFile().count, 0)
        XCTAssertLessThan(elapsed, 0.5)
    }
}
