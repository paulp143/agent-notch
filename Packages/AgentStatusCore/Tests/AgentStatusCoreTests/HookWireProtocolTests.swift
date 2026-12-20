import XCTest
@testable import AgentStatusCore

final class HookWireProtocolTests: XCTestCase {
    private func message(_ json: String, bundle: String = "com.apple.Terminal") -> Data {
        Data("AGENTNOTCH/1 \(bundle)\n\(json)\n".utf8)
    }

    func testParsesPreToolUseWithFilePath() throws {
        let event = try HookWireProtocol.parse(message(
            #"{"session_id":"abc-1","hook_event_name":"PreToolUse","cwd":"/Users/x/proj","tool_name":"Edit","tool_input":{"file_path":"/Users/x/proj/src/main.swift"}}"#))
        XCTAssertEqual(event.kind, .preToolUse)
        XCTAssertEqual(event.sessionID, "abc-1")
        XCTAssertEqual(event.toolName, "Edit")
        XCTAssertEqual(event.toolSummary, "main.swift")
        XCTAssertEqual(event.terminalBundleID, "com.apple.Terminal")
        XCTAssertEqual(event.cwd, "/Users/x/proj")
    }

    func testDashBundleIsNil() throws {
        let event = try HookWireProtocol.parse(message(#"{"session_id":"s","hook_event_name":"Stop"}"#, bundle: "-"))
        XCTAssertNil(event.terminalBundleID)
    }

    func testInvalidBundleIsNil() throws {
        let event = try HookWireProtocol.parse(message(#"{"session_id":"s","hook_event_name":"Stop"}"#, bundle: "evil/../x"))
        XCTAssertNil(event.terminalBundleID)
    }

    func testMissingHeader() {
        XCTAssertThrowsError(try HookWireProtocol.parse(Data("{\"session_id\":\"a\"}".utf8))) { error in
            XCTAssertEqual(error as? HookWireError, .missingHeader)
        }
    }

    func testBadMagic() {
        XCTAssertThrowsError(try HookWireProtocol.parse(Data("HELLO/1 -\n{}\n".utf8))) { error in
            XCTAssertEqual(error as? HookWireError, .badMagic)
        }
    }

    func testInvalidJSON() {
        XCTAssertThrowsError(try HookWireProtocol.parse(message("{not json"))) { error in
            XCTAssertEqual(error as? HookWireError, .invalidJSON)
        }
        XCTAssertThrowsError(try HookWireProtocol.parse(message("[1]"))) { error in
            XCTAssertEqual(error as? HookWireError, .invalidJSON)
        }
    }

    func testMissingSessionID() {
        XCTAssertThrowsError(try HookWireProtocol.parse(message(#"{"hook_event_name":"Stop"}"#))) { error in
            XCTAssertEqual(error as? HookWireError, .missingField("session_id"))
        }
    }

    func testInvalidSessionID() {
        XCTAssertThrowsError(try HookWireProtocol.parse(message(#"{"session_id":"a/b","hook_event_name":"Stop"}"#))) { error in
            XCTAssertEqual(error as? HookWireError, .invalidSessionID)
        }
        let long = String(repeating: "a", count: 129)
        XCTAssertThrowsError(try HookWireProtocol.parse(message(#"{"session_id":"\#(long)","hook_event_name":"Stop"}"#))) { error in
            XCTAssertEqual(error as? HookWireError, .invalidSessionID)
        }
    }

    func testUnsupportedEvent() {
        XCTAssertThrowsError(try HookWireProtocol.parse(message(#"{"session_id":"s","hook_event_name":"FooBar"}"#))) { error in
            XCTAssertEqual(error as? HookWireError, .unsupportedEvent("FooBar"))
        }
    }

    func testTooLarge() {
        XCTAssertThrowsError(try HookWireProtocol.parse(Data(count: HookWireProtocol.maxMessageBytes + 1))) { error in
            XCTAssertEqual(error as? HookWireError, .tooLarge)
        }
    }

    func testWrongFieldTypesTolerated() throws {
        let event = try HookWireProtocol.parse(message(
            #"{"session_id":"s","hook_event_name":"PreToolUse","tool_input":{"file_path":42},"cwd":7}"#))
        XCTAssertNil(event.toolSummary)
        XCTAssertNil(event.cwd)
    }

    func testCommandSummaryUsesFirstLine() throws {
        let event = try HookWireProtocol.parse(message(
            #"{"session_id":"s","hook_event_name":"PreToolUse","tool_input":{"command":"ls -la\necho hi"}}"#))
        XCTAssertEqual(event.toolSummary, "ls -la")
    }

    func testMessageTruncatedTo200() throws {
        let long = String(repeating: "x", count: 300)
        let event = try HookWireProtocol.parse(message(#"{"session_id":"s","hook_event_name":"Notification","message":"\#(long)"}"#))
        XCTAssertEqual(event.message?.count, 201)
    }

    func testIsComplete() {
        XCTAssertTrue(HookWireProtocol.isComplete(message("{\"a\":1}")))
        XCTAssertFalse(HookWireProtocol.isComplete(Data("AGENTNOTCH/1 -\n{\"a\":1}".utf8)))
        XCTAssertFalse(HookWireProtocol.isComplete(Data("AGENTNOTCH/1 -\n".utf8)))
    }

    func testParsesVersion2() throws {
        let data = Data("AGENTNOTCH/2 com.apple.Terminal\n{\"session_id\":\"s1\",\"hook_event_name\":\"PermissionRequest\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ls\"}}\n".utf8)
        let event = try HookWireProtocol.parse(data)
        XCTAssertEqual(event.kind, .permissionRequest)
        XCTAssertEqual(event.sessionID, "s1")
        XCTAssertEqual(event.terminalBundleID, "com.apple.Terminal")
    }

    func testExpectsReply() {
        XCTAssertTrue(HookWireProtocol.expectsReply(Data("AGENTNOTCH/2 -\n{}\n".utf8)))
        XCTAssertFalse(HookWireProtocol.expectsReply(message("{}")))
        XCTAssertFalse(HookWireProtocol.expectsReply(Data("garbage".utf8)))
        XCTAssertFalse(HookWireProtocol.expectsReply(Data()))
    }

    func testUnknownVersionIsBadMagic() {
        XCTAssertThrowsError(try HookWireProtocol.parse(Data("AGENTNOTCH/3 -\n{}\n".utf8))) { error in
            XCTAssertEqual(error as? HookWireError, .badMagic)
        }
    }

    func testURLSummaryIsHostOnly() throws {
        let event = try HookWireProtocol.parse(message(
            #"{"session_id":"s","hook_event_name":"PreToolUse","tool_name":"WebFetch","tool_input":{"url":"https://user:pw@example.com/p?token=x"}}"#))
        XCTAssertEqual(event.toolSummary, "example.com")
    }

    func testSummaryTruncatedTo80() throws {
        let command = String(repeating: "a", count: 100)
        let event = try HookWireProtocol.parse(message(
            #"{"session_id":"s","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"\#(command)"}}"#))
        let summary = try XCTUnwrap(event.toolSummary)
        XCTAssertEqual(summary.count, 81)
        XCTAssertTrue(summary.hasSuffix("…"))
    }

    func testPromptFieldIsIgnored() throws {
        let event = try HookWireProtocol.parse(message(
            #"{"session_id":"s","hook_event_name":"UserPromptSubmit","prompt":"secret-token"}"#))
        for child in Mirror(reflecting: event).children {
            if let text = child.value as? String {
                XCTAssertFalse(text.contains("secret-token"), "\(child.label ?? "?") holds prompt text")
            }
        }
    }
}
