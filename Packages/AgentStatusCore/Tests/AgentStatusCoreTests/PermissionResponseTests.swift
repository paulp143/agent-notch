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

    func testAllowWithInputBytes() {
        let input = Data(#"{"questions":[],"answers":{"Q?":"A"}}"#.utf8)
        XCTAssertEqual(text(PermissionResponseBuilder.json(for: .allowWithInput(input))),
                       "{\"hookSpecificOutput\":{\"decision\":{\"behavior\":\"allow\",\"updatedInput\":{\"answers\":{\"Q?\":\"A\"},\"questions\":[]}},\"hookEventName\":\"PermissionRequest\"}}\n")
    }

    func testAllowWithInvalidInputGivesNoAnswer() {
        XCTAssertTrue(PermissionResponseBuilder.json(for: .allowWithInput(Data("[]".utf8))).isEmpty)
        XCTAssertTrue(PermissionResponseBuilder.json(for: .allowWithInput(Data("nope".utf8))).isEmpty)
    }

    func testQuestionAnswerRoundTrip() throws {
        let raw = #"{"questions":[{"question":"Which color?","header":"Color","multiSelect":false,"options":[{"label":"Red","description":"Warm"},{"label":"Blue","description":"Cool"}]}]}"#
        let object = try XCTUnwrap((try JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any])
        let set = try XCTUnwrap(AgentQuestionParser.parse(object))
        let input = try XCTUnwrap(set.updatedInput(answers: [AgentQuestionAnswer(selected: [1])]))
        let data = PermissionResponseBuilder.json(for: .allowWithInput(input))
        XCTAssertTrue(text(data).hasPrefix("{\"hookSpecificOutput\":"))
        let root = try XCTUnwrap((try JSONSerialization.jsonObject(with: data)) as? [String: Any])
        let output = try XCTUnwrap(root["hookSpecificOutput"] as? [String: Any])
        let decision = try XCTUnwrap(output["decision"] as? [String: Any])
        XCTAssertEqual(decision["behavior"] as? String, "allow")
        let updated = try XCTUnwrap(decision["updatedInput"] as? [String: Any])
        XCTAssertEqual(updated["answers"] as? [String: String], ["Which color?": "Blue"])
        XCTAssertEqual((updated["questions"] as? [Any])?.count, 1)
    }

    private func questionRequest(_ session: String) throws -> PermissionRequest {
        let json = #"{"session_id":"SID","hook_event_name":"PermissionRequest","cwd":"/Users/x/proj","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Q?","options":[{"label":"A"},{"label":"B"}]}]}}"#
            .replacingOccurrences(of: "SID", with: session)
        return try PermissionRequestParser.parse(Data("AGENTNOTCH/2 -\n\(json)\n".utf8), id: UUID(), receivedAt: Date())
    }

    private func event(_ kind: HookEventKind, tool: String?) -> HookEvent {
        HookEvent(kind: kind, sessionID: "s1", cwd: "/Users/x/proj", toolName: tool, toolSummary: nil,
                  notificationType: nil, message: nil, source: nil, errorType: nil)
    }

    func testRemoveQuestionsKeepsPermissionsAndOtherSessions() throws {
        var queue = PermissionQueue()
        let permission = request("s1")
        let question = try questionRequest("s1")
        let otherSession = try questionRequest("s2")
        XCTAssertTrue(queue.enqueue(permission))
        XCTAssertTrue(queue.enqueue(question))
        XCTAssertTrue(queue.enqueue(otherSession))
        XCTAssertEqual(queue.removeQuestions(sessionID: "s1"), [question.id])
        XCTAssertEqual(queue.items.map(\.id), [permission.id, otherSession.id])
        XCTAssertEqual(queue.removeQuestions(sessionID: "s1"), [])
    }

    func testOnlyFinishedQuestionToolAnswersPendingQuestion() {
        XCTAssertTrue(PermissionQueue.answersPendingQuestion(event(.postToolUse, tool: "AskUserQuestion")))
        XCTAssertTrue(PermissionQueue.answersPendingQuestion(event(.postToolUseFailure, tool: "AskUserQuestion")))
        XCTAssertFalse(PermissionQueue.answersPendingQuestion(event(.preToolUse, tool: "AskUserQuestion")))
        XCTAssertFalse(PermissionQueue.answersPendingQuestion(event(.permissionRequest, tool: "AskUserQuestion")))
        XCTAssertFalse(PermissionQueue.answersPendingQuestion(event(.postToolUse, tool: "Bash")))
        XCTAssertFalse(PermissionQueue.answersPendingQuestion(event(.postToolUse, tool: nil)))
    }
}
