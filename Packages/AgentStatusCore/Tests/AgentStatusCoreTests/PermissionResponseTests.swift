import XCTest
@testable import AgentStatusCore

final class PermissionResponseTests: XCTestCase {
    private func text(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self)
    }

    private func request(_ session: String = "s1") -> PermissionRequest {
        PermissionRequest(id: UUID(), sessionID: session, projectName: "proj", toolName: "Bash",
                          detail: PermissionDetail(kind: .command, primary: "ls", secondary: nil),
                          suggestion: nil, receivedAt: Date())
    }

    func testAllowBytes() {
        XCTAssertEqual(text(PermissionResponseBuilder.json(for: .allow)),
                       "{\"hookSpecificOutput\":{\"decision\":{\"behavior\":\"allow\"},\"hookEventName\":\"PermissionRequest\"}}\n")
    }

    func testDenyTrimsMessage() {
        XCTAssertEqual(text(PermissionResponseBuilder.json(for: .deny(message: "  Use yarn  "))),
                       "{\"hookSpecificOutput\":{\"decision\":{\"behavior\":\"deny\",\"message\":\"Use yarn\"},\"hookEventName\":\"PermissionRequest\"}}\n")
    }

    func testDenyWithoutMessageUsesDefault() {
        XCTAssertEqual(text(PermissionResponseBuilder.json(for: .deny(message: nil))),
                       "{\"hookSpecificOutput\":{\"decision\":{\"behavior\":\"deny\",\"message\":\"The user denied this request in Agent Notch.\"},\"hookEventName\":\"PermissionRequest\"}}\n")
    }

    func testAllowAlwaysBytes() {
        let suggestion = PermissionSuggestion(
            json: Data(#"{"type":"addRules","behavior":"allow","destination":"localSettings","rules":[{"toolName":"Bash","ruleContent":"rm -rf node_modules"}]}"#.utf8),
            ruleLabel: "Bash(rm -rf node_modules)", destination: "localSettings")
        XCTAssertEqual(text(PermissionResponseBuilder.json(for: .allowAlways(suggestion))),
                       "{\"hookSpecificOutput\":{\"decision\":{\"behavior\":\"allow\",\"updatedPermissions\":[{\"behavior\":\"allow\",\"destination\":\"localSettings\",\"rules\":[{\"ruleContent\":\"rm -rf node_modules\",\"toolName\":\"Bash\"}],\"type\":\"addRules\"}]},\"hookEventName\":\"PermissionRequest\"}}\n")
    }

    func testQuotesAndNewlinesStayOnOneLine() throws {
        let data = PermissionResponseBuilder.json(for: .deny(message: "Say \"no\"\nnow"))
        XCTAssertEqual(data.filter { $0 == 0x0A }.count, 1)
        XCTAssertEqual(data.last, 0x0A)
        let object = try JSONSerialization.jsonObject(with: data.dropLast()) as? [String: Any]
        let output = object?["hookSpecificOutput"] as? [String: Any]
        let decision = output?["decision"] as? [String: Any]
        XCTAssertEqual(decision?["message"] as? String, "Say \"no\"\nnow")
    }

    func testLongMessageIsCut() throws {
        let long = String(repeating: "x", count: 1500)
        let data = PermissionResponseBuilder.json(for: .deny(message: long))
        let object = try JSONSerialization.jsonObject(with: data.dropLast()) as? [String: Any]
        let decision = (object?["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any]
        XCTAssertEqual((decision?["message"] as? String)?.count, 1000)
    }

    func testOutputStartsWithHookSpecificOutput() {
        XCTAssertTrue(text(PermissionResponseBuilder.json(for: .allow)).hasPrefix("{\"hookSpecificOutput\":"))
    }

    func testQueueIsFIFO() {
        var queue = PermissionQueue()
        let first = request(), second = request()
        XCTAssertTrue(queue.enqueue(first))
        XCTAssertTrue(queue.enqueue(second))
        XCTAssertEqual(queue.current?.id, first.id)
        XCTAssertEqual(queue.items.map(\.id), [first.id, second.id])
    }

    func testQueueLimitAndDuplicates() {
        var queue = PermissionQueue()
        let shared = request()
        XCTAssertTrue(queue.enqueue(shared))
        XCTAssertFalse(queue.enqueue(shared))
        for _ in 1..<PermissionQueue.maxCount {
            XCTAssertTrue(queue.enqueue(request()))
        }
        XCTAssertEqual(queue.items.count, PermissionQueue.maxCount)
        XCTAssertFalse(queue.enqueue(request()))
    }

    func testRemoveByID() {
        var queue = PermissionQueue()
        let first = request(), second = request()
        _ = queue.enqueue(first)
        _ = queue.enqueue(second)
        XCTAssertEqual(queue.remove(first.id)?.id, first.id)
        XCTAssertNil(queue.remove(first.id))
        XCTAssertEqual(queue.items.map(\.id), [second.id])
    }

    func testRemoveAllForSessionKeepsOthers() {
        var queue = PermissionQueue()
        let a1 = request("a"), b1 = request("b"), a2 = request("a")
        _ = queue.enqueue(a1)
        _ = queue.enqueue(b1)
        _ = queue.enqueue(a2)
        XCTAssertEqual(Set(queue.removeAll(sessionID: "a")), Set([a1.id, a2.id]))
        XCTAssertEqual(queue.items.map(\.id), [b1.id])
    }

    func testEndsPendingRequests() {
        for kind in [HookEventKind.sessionEnd, .stop, .stopFailure, .interrupt, .userPromptSubmit] {
            XCTAssertTrue(PermissionQueue.endsPendingRequests(kind), "\(kind)")
        }
        for kind in [HookEventKind.postToolUse, .permissionRequest, .notification] {
            XCTAssertFalse(PermissionQueue.endsPendingRequests(kind), "\(kind)")
        }
    }
}
