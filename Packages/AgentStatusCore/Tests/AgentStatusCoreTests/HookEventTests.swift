import XCTest
@testable import AgentStatusCore

final class HookEventTests: XCTestCase {
    func testAllCasesCount() {
        XCTAssertEqual(HookEventKind.allCases.count, 12)
    }

    func testRawValuesMatchClaudeNames() {
        let expected = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure",
                        "PermissionRequest", "Notification", "Stop", "StopFailure", "SubagentStop",
                        "Interrupt", "SessionEnd"]
        XCTAssertEqual(expected, HookEventKind.allCases.map(\.rawValue))
    }

    func testInitDefaultsToNil() {
        let event = HookEvent(kind: .stop, sessionID: "a")
        XCTAssertNil(event.cwd)
        XCTAssertNil(event.terminalBundleID)
    }
}
