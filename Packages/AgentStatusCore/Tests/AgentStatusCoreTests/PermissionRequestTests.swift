import XCTest
@testable import AgentStatusCore

final class PermissionRequestTests: XCTestCase {
    private func parse(_ json: String) throws -> PermissionRequest {
        try PermissionRequestParser.parse(Data("AGENTNOTCH/2 -\n\(json)\n".utf8), id: UUID(), receivedAt: Date())
    }

    /// Compares two JSON documents by content, not by their text.
    private func jsonEqual(_ data: Data?, _ expected: String) -> Bool {
        guard let data,
              let actual = try? JSONSerialization.jsonObject(with: data),
              let wanted = try? JSONSerialization.jsonObject(with: Data(expected.utf8))
        else { return false }
        return (actual as AnyObject).isEqual(wanted)
    }

    func testDocumentedExampleWithAlwaysAllow() throws {
        let request = try parse(#"{"session_id":"s1","hook_event_name":"PermissionRequest","cwd":"/Users/x/proj","tool_name":"Bash","tool_input":{"command":"rm -rf node_modules","description":"Remove node_modules directory"},"permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"rm -rf node_modules"}],"behavior":"allow","destination":"localSettings"}]}"#)
        XCTAssertEqual(request.detail.kind, .command)
        XCTAssertEqual(request.detail.primary, "rm -rf node_modules")
        XCTAssertEqual(request.detail.secondary, "Remove node_modules directory")
        XCTAssertEqual(request.suggestion?.destination, "localSettings")
        XCTAssertEqual(request.suggestion?.ruleLabel, "Bash(rm -rf node_modules)")
        XCTAssertTrue(jsonEqual(request.suggestion?.json,
                                #"{"type":"addRules","behavior":"allow","destination":"localSettings","rules":[{"toolName":"Bash","ruleContent":"rm -rf node_modules"}]}"#))
        XCTAssertEqual(request.sessionID, "s1")
        XCTAssertEqual(request.projectName, "proj")
        XCTAssertEqual(request.toolName, "Bash")
    }

    func testEditShowsFilePathAndContentStart() throws {
        let request = try parse(#"{"session_id":"s1","hook_event_name":"PermissionRequest","cwd":"/Users/x/proj","tool_name":"Edit","tool_input":{"file_path":"/Users/x/proj/a.swift","old_string":"a","new_string":"let x = 1"}}"#)
        XCTAssertEqual(request.detail.kind, .filePath)
        XCTAssertEqual(request.detail.primary, "/Users/x/proj/a.swift")
        XCTAssertEqual(request.detail.secondary, "let x = 1")
        XCTAssertNil(request.suggestion)
    }

    func testWebFetchShowsURLAndPrompt() throws {
        let request = try parse(#"{"session_id":"s1","hook_event_name":"PermissionRequest","tool_name":"WebFetch","tool_input":{"url":"https://example.com/docs","prompt":"Summarize the page"}}"#)
        XCTAssertEqual(request.detail.kind, .url)
        XCTAssertEqual(request.detail.primary, "https://example.com/docs")
        XCTAssertEqual(request.detail.secondary, "Summarize the page")
    }

    func testGrepShowsPatternAndPath() throws {
        let request = try parse(#"{"session_id":"s1","hook_event_name":"PermissionRequest","tool_name":"Grep","tool_input":{"pattern":"TODO","path":"Sources"}}"#)
        XCTAssertEqual(request.detail.kind, .pattern)
        XCTAssertEqual(request.detail.primary, "TODO")
        XCTAssertEqual(request.detail.secondary, "Sources")
    }

    func testUnknownToolUsesSortedCompactJSON() throws {
        let request = try parse(#"{"session_id":"s1","hook_event_name":"PermissionRequest","tool_name":"mcp__x__y","tool_input":{"b":"x","a":1}}"#)
        XCTAssertEqual(request.detail.kind, .other)
        XCTAssertEqual(request.detail.primary, #"{"a":1,"b":"x"}"#)
        XCTAssertNil(request.detail.secondary)
    }

    func testEmptyInputShowsNoParameters() throws {
        let request = try parse(#"{"session_id":"s1","hook_event_name":"PermissionRequest","tool_name":"Tool2","tool_input":{}}"#)
        XCTAssertEqual(request.detail.primary, "(no parameters)")
    }

    func testLongCommandIsClipped() throws {
        let long = String(repeating: "a", count: 5000)
        let request = try parse(#"{"session_id":"s1","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"\#(long)"}}"#)
        XCTAssertEqual(request.detail.primary.count, 4001)
        XCTAssertTrue(request.detail.primary.hasSuffix("…"))
    }

    func testSuggestionWithOnlySetModeIsNil() throws {
        let request = try parse(#"{"session_id":"s1","hook_event_name":"PermissionRequest","tool_name":"Edit","tool_input":{"file_path":"/a"},"permission_suggestions":[{"type":"setMode","mode":"acceptEdits","destination":"session"}]}"#)
        XCTAssertNil(request.suggestion)
    }

    func testDenyBehaviorSuggestionIsNil() throws {
        let request = try parse(#"{"session_id":"s1","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"ls"},"permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Bash"}],"behavior":"deny","destination":"session"}]}"#)
        XCTAssertNil(request.suggestion)
    }

    func testUnknownDestinationSuggestionIsNil() throws {
        let request = try parse(#"{"session_id":"s1","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"ls"},"permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Bash"}],"behavior":"allow","destination":"cliArg"}]}"#)
        XCTAssertNil(request.suggestion)
    }

    func testInvalidFirstSuggestionIsSkipped() throws {
        let request = try parse(#"{"session_id":"s1","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"ls"},"permission_suggestions":[{"type":"addRules","rules":[{"toolName":5}],"behavior":"allow","destination":"session"},{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"ls"}],"behavior":"allow","destination":"session"}]}"#)
        XCTAssertEqual(request.suggestion?.ruleLabel, "Bash(ls)")
    }

    func testUnknownKeysAreNotForwarded() throws {
        let request = try parse(#"{"session_id":"s1","hook_event_name":"PermissionRequest","tool_name":"Read","tool_input":{"file_path":"/a"},"permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Read","extra":"x"}],"behavior":"allow","destination":"session"}]}"#)
        let json = String(decoding: request.suggestion?.json ?? Data(), as: UTF8.self)
        XCTAssertFalse(json.contains("extra"))
        XCTAssertEqual(request.suggestion?.ruleLabel, "Read")
    }

    func testStopEventIsRejected() {
        XCTAssertThrowsError(try parse(#"{"session_id":"s1","hook_event_name":"Stop"}"#)) { error in
            XCTAssertEqual(error as? HookWireError, .unsupportedEvent("Stop"))
        }
    }

    func testMissingToolNameBecomesTool() throws {
        let request = try parse(#"{"session_id":"s1","hook_event_name":"PermissionRequest","tool_input":{}}"#)
        XCTAssertEqual(request.toolName, "Tool")
    }

    func testAskUserQuestionAndExitPlanModeAreUndecidable() {
        XCTAssertFalse(PermissionRequest.isDecidable(toolName: "AskUserQuestion"))
        XCTAssertFalse(PermissionRequest.isDecidable(toolName: "ExitPlanMode"))
        XCTAssertTrue(PermissionRequest.isDecidable(toolName: "Bash"))
    }
}
