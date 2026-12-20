import XCTest
@testable import AgentStatusCore

final class AgentSessionStoreTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func ev(_ kind: HookEventKind, _ id: String = "s1", tool: String? = nil, summary: String? = nil,
            type: String? = nil, message: String? = nil, source: String? = nil, error: String? = nil,
            cwd: String? = "/Users/x/proj") -> HookEvent {
        HookEvent(kind: kind, sessionID: id, cwd: cwd, toolName: tool, toolSummary: summary,
                  notificationType: type, message: message, source: source, errorType: error)
    }

    func testSessionStartCreatesDone() {
        var store = AgentSessionStore()
        store.apply(ev(.sessionStart), at: t0)
        XCTAssertEqual(store.sessions["s1"]?.state, .done)
        XCTAssertEqual(store.sessions["s1"]?.lastAction, "Session started")
    }

    func testSessionStartKeepsExistingState() {
        var store = AgentSessionStore()
        store.apply(ev(.userPromptSubmit), at: t0)
        store.apply(ev(.sessionStart, source: "compact"), at: t0)
        XCTAssertEqual(store.sessions["s1"]?.state, .working)
        XCTAssertEqual(store.sessions["s1"]?.lastAction, "Context compacted")
    }

    func testUserPromptSubmitWorking() {
        var store = AgentSessionStore()
        store.apply(ev(.userPromptSubmit), at: t0)
        XCTAssertEqual(store.sessions["s1"]?.state, .working)
        XCTAssertEqual(store.sessions["s1"]?.lastAction, "Prompt submitted")
    }

    func testPreToolUseAction() {
        var store = AgentSessionStore()
        store.apply(ev(.preToolUse, tool: "Edit", summary: "main.swift"), at: t0)
        XCTAssertEqual(store.sessions["s1"]?.lastAction, "Edit: main.swift")
        store.apply(ev(.preToolUse, "s2", tool: "Bash"), at: t0)
        XCTAssertEqual(store.sessions["s2"]?.lastAction, "Bash")
        store.apply(ev(.preToolUse, "s3"), at: t0)
        XCTAssertEqual(store.sessions["s3"]?.lastAction, "Using a tool")
    }

    func testPostToolUseKeepsLastAction() {
        var store = AgentSessionStore()
        store.apply(ev(.userPromptSubmit), at: t0)
        store.apply(ev(.postToolUse, tool: "Bash"), at: t0)
        XCTAssertEqual(store.sessions["s1"]?.state, .working)
        XCTAssertEqual(store.sessions["s1"]?.lastAction, "Prompt submitted")
    }

    func testPostToolUseFailure() {
        var store = AgentSessionStore()
        store.apply(ev(.postToolUseFailure, tool: "Bash"), at: t0)
        XCTAssertEqual(store.sessions["s1"]?.state, .working)
        XCTAssertEqual(store.sessions["s1"]?.lastAction, "Bash failed")
    }

    func testPermissionRequestWaiting() {
        var store = AgentSessionStore()
        store.apply(ev(.permissionRequest, tool: "Bash"), at: t0)
        XCTAssertEqual(store.sessions["s1"]?.state, .waitingForInput)
        XCTAssertEqual(store.sessions["s1"]?.lastAction, "Needs permission: Bash")
    }

    func testQuestionRequestWaiting() {
        var store = AgentSessionStore()
        store.apply(ev(.permissionRequest, tool: "AskUserQuestion"), at: t0)
        XCTAssertEqual(store.sessions["s1"]?.state, .waitingForInput)
        XCTAssertEqual(store.sessions["s1"]?.lastAction, "Asks a question")
    }

    func testAnsweredQuestionResumesWorking() {
        var store = AgentSessionStore()
        store.apply(ev(.permissionRequest, tool: "AskUserQuestion"), at: t0)
        store.apply(ev(.postToolUse, tool: "AskUserQuestion"), at: t0.addingTimeInterval(1))
        XCTAssertEqual(store.sessions["s1"]?.state, .working)
        XCTAssertNotEqual(store.sessions["s1"]?.lastAction, "Asks a question")
        XCTAssertNil(store.sessions["s1"]?.pendingPermissionTool)
    }

    func testNotificationPermissionPromptWaiting() {
        var store = AgentSessionStore()
        store.apply(ev(.notification, type: "permission_prompt", message: "Allow?"), at: t0)
        XCTAssertEqual(store.sessions["s1"]?.state, .waitingForInput)
        XCTAssertEqual(store.sessions["s1"]?.lastAction, "Allow?")
    }

    func testNotificationIdleIgnored() {
        var store = AgentSessionStore()
        store.apply(ev(.notification, type: "idle_prompt"), at: t0)
        XCTAssertTrue(store.sessions.isEmpty)

        store.apply(ev(.userPromptSubmit), at: t0)
        let t5 = t0.addingTimeInterval(5)
        store.apply(ev(.notification, type: "idle_prompt"), at: t5)
        XCTAssertEqual(store.sessions["s1"]?.state, .working)
        XCTAssertEqual(store.sessions["s1"]?.lastEventAt, t5)
    }

    func testStopDone() {
        var store = AgentSessionStore()
        store.apply(ev(.userPromptSubmit), at: t0)
        store.apply(ev(.stop), at: t0)
        XCTAssertEqual(store.sessions["s1"]?.state, .done)
        XCTAssertEqual(store.sessions["s1"]?.lastAction, "Finished")
    }

    func testStopFailure() {
        var store = AgentSessionStore()
        store.apply(ev(.stopFailure, error: "rate_limit"), at: t0)
        XCTAssertEqual(store.sessions["s1"]?.state, .done)
        XCTAssertEqual(store.sessions["s1"]?.lastAction, "Error: rate_limit")
    }

    func testSubagentStopIgnored() {
        var store = AgentSessionStore()
        store.apply(ev(.subagentStop), at: t0)
        XCTAssertTrue(store.sessions.isEmpty)

        store.apply(ev(.userPromptSubmit), at: t0)
        let t5 = t0.addingTimeInterval(5)
        store.apply(ev(.subagentStop), at: t5)
        XCTAssertEqual(store.sessions["s1"]?.state, .working)
        XCTAssertEqual(store.sessions["s1"]?.lastEventAt, t5)
    }

    func testInterruptOnlyExisting() {
        var store = AgentSessionStore()
        store.apply(ev(.interrupt), at: t0)
        XCTAssertTrue(store.sessions.isEmpty)

        store.apply(ev(.userPromptSubmit), at: t0)
        store.apply(ev(.interrupt), at: t0)
        XCTAssertEqual(store.sessions["s1"]?.state, .done)
        XCTAssertEqual(store.sessions["s1"]?.lastAction, "Interrupted")
    }

    func testSessionEndRemoves() {
        var store = AgentSessionStore()
        store.apply(ev(.userPromptSubmit), at: t0)
        store.apply(ev(.sessionEnd), at: t0)
        XCTAssertNil(store.sessions["s1"])
    }

    func testTwoSessionsIndependent() {
        var store = AgentSessionStore()
        store.apply(ev(.permissionRequest, "s1", tool: "Bash"), at: t0)
        store.apply(ev(.userPromptSubmit, "s2"), at: t0)
        XCTAssertEqual(store.sessions["s1"]?.state, .waitingForInput)
        XCTAssertEqual(store.sessions["s2"]?.state, .working)
        store.apply(ev(.stop, "s2"), at: t0)
        XCTAssertEqual(store.sessions["s1"]?.state, .waitingForInput)
    }

    func testChangeReturnValues() {
        var store = AgentSessionStore()
        XCTAssertEqual(store.apply(ev(.userPromptSubmit), at: t0),
                       AgentStateChange(sessionID: "s1", from: nil, to: .working))
        XCTAssertNil(store.apply(ev(.userPromptSubmit), at: t0))
        XCTAssertEqual(store.apply(ev(.stop), at: t0),
                       AgentStateChange(sessionID: "s1", from: .working, to: .done))
        XCTAssertEqual(store.apply(ev(.sessionEnd), at: t0),
                       AgentStateChange(sessionID: "s1", from: .done, to: nil))
    }

    func testProjectName() {
        XCTAssertEqual(AgentSession.projectName(for: "/Users/x/proj"), "proj")
        XCTAssertEqual(AgentSession.projectName(for: nil), "Claude Code")
        XCTAssertEqual(AgentSession.projectName(for: "/"), "Claude Code")
    }

    func testExpireWorkingBoundary() {
        var store = AgentSessionStore()
        store.apply(ev(.userPromptSubmit), at: t0)
        XCTAssertTrue(store.expire(at: t0.addingTimeInterval(900)).isEmpty)
        let changes = store.expire(at: t0.addingTimeInterval(901))
        XCTAssertEqual(changes, [AgentStateChange(sessionID: "s1", from: .working, to: .done)])
        XCTAssertEqual(store.sessions["s1"]?.state, .done)
        XCTAssertEqual(store.sessions["s1"]?.lastAction, "No recent activity")
    }

    func testExpireDoneBoundary() {
        var store = AgentSessionStore()
        store.apply(ev(.stop), at: t0)
        store.expire(at: t0.addingTimeInterval(1800))
        XCTAssertNotNil(store.sessions["s1"])
        store.expire(at: t0.addingTimeInterval(1801))
        XCTAssertNil(store.sessions["s1"])
    }

    func testExpireWaitingBoundary() {
        var store = AgentSessionStore()
        store.apply(ev(.permissionRequest), at: t0)
        store.expire(at: t0.addingTimeInterval(14_400))
        XCTAssertNotNil(store.sessions["s1"])
        store.expire(at: t0.addingTimeInterval(14_401))
        XCTAssertNil(store.sessions["s1"])
    }

    func testMaxSessionsEvictsOldest() {
        let policy = AgentExpiryPolicy(workingStaleAfter: 900, doneRemoveAfter: 1800,
                                       waitingRemoveAfter: 14_400, maxSessions: 2)
        var store = AgentSessionStore(policy: policy)
        store.apply(ev(.userPromptSubmit, "s1"), at: t0)
        store.apply(ev(.userPromptSubmit, "s2"), at: t0.addingTimeInterval(1))
        store.apply(ev(.userPromptSubmit, "s3"), at: t0.addingTimeInterval(2))
        XCTAssertEqual(Set(store.sessions.keys), ["s2", "s3"])
    }

    func testSortedSessionsOrder() {
        var store = AgentSessionStore()
        store.apply(ev(.stop, "done1"), at: t0.addingTimeInterval(30))
        store.apply(ev(.userPromptSubmit, "work-old"), at: t0.addingTimeInterval(10))
        store.apply(ev(.userPromptSubmit, "work-new"), at: t0.addingTimeInterval(20))
        store.apply(ev(.permissionRequest, "wait"), at: t0)
        XCTAssertEqual(store.sortedSessions.map(\.id), ["wait", "work-new", "work-old", "done1"])
    }

    func testClosedIndicatorPriority() {
        var store = AgentSessionStore()
        store.apply(ev(.permissionRequest, "w"), at: t0)
        store.apply(ev(.userPromptSubmit, "k"), at: t0)
        XCTAssertEqual(store.closedIndicator(showFinishedFlash: false), .waiting(count: 1))

        var working = AgentSessionStore()
        working.apply(ev(.userPromptSubmit, "a"), at: t0)
        working.apply(ev(.userPromptSubmit, "b"), at: t0)
        XCTAssertEqual(working.closedIndicator(showFinishedFlash: false), .working(count: 2))

        var done = AgentSessionStore()
        done.apply(ev(.stop), at: t0)
        XCTAssertEqual(done.closedIndicator(showFinishedFlash: true), .finished)
        XCTAssertEqual(done.closedIndicator(showFinishedFlash: false), .hidden)
    }

    func testRemoveAll() {
        var store = AgentSessionStore()
        store.apply(ev(.userPromptSubmit), at: t0)
        store.removeAll()
        XCTAssertTrue(store.sessions.isEmpty)
    }

    func testParallelToolDoesNotHidePermissionPrompt() {
        var store = AgentSessionStore()
        store.apply(ev(.preToolUse, tool: "Read"), at: t0)
        store.apply(ev(.permissionRequest, tool: "Bash"), at: t0)
        store.apply(ev(.postToolUse, tool: "Read"), at: t0 + 1)
        XCTAssertEqual(store.sessions["s1"]?.state, .waitingForInput)
        XCTAssertEqual(store.sessions["s1"]?.lastEventAt, t0 + 1)
        store.apply(ev(.postToolUseFailure, tool: "Grep"), at: t0 + 2)
        XCTAssertEqual(store.sessions["s1"]?.state, .waitingForInput)
        store.apply(ev(.postToolUse, tool: "Bash"), at: t0 + 3)
        XCTAssertEqual(store.sessions["s1"]?.state, .working)
        XCTAssertNil(store.sessions["s1"]?.pendingPermissionTool)
    }

    func testPermissionNotificationKeepsPendingTool() {
        var store = AgentSessionStore()
        store.apply(ev(.permissionRequest, tool: "Bash"), at: t0)
        store.apply(ev(.notification, type: "permission_prompt", message: "Claude needs your permission"), at: t0 + 6)
        XCTAssertEqual(store.sessions["s1"]?.pendingPermissionTool, "Bash")
        store.apply(ev(.postToolUse, tool: "Read"), at: t0 + 7)
        XCTAssertEqual(store.sessions["s1"]?.state, .waitingForInput)
    }

    func testPreToolUseAfterPermissionResumesWorking() {
        var store = AgentSessionStore()
        store.apply(ev(.permissionRequest, tool: "Bash"), at: t0)
        store.apply(ev(.preToolUse, tool: "Edit"), at: t0 + 1)
        XCTAssertEqual(store.sessions["s1"]?.state, .working)
    }

    func testNoZombieAfterSessionEnd() {
        var store = AgentSessionStore()
        store.apply(ev(.userPromptSubmit), at: t0)
        store.apply(ev(.sessionEnd), at: t0 + 1)
        XCTAssertNil(store.apply(ev(.stop), at: t0 + 2))
        XCTAssertNil(store.apply(ev(.postToolUse, tool: "Bash"), at: t0 + 2))
        XCTAssertNil(store.apply(ev(.notification, type: "permission_prompt"), at: t0 + 2))
        XCTAssertTrue(store.sessions.isEmpty)
    }

    func testSessionStartRevivesEndedSession() {
        var store = AgentSessionStore()
        store.apply(ev(.userPromptSubmit), at: t0)
        store.apply(ev(.sessionEnd), at: t0 + 1)
        store.apply(ev(.sessionStart, source: "resume"), at: t0 + 2)
        XCTAssertEqual(store.sessions["s1"]?.lastAction, "Session resumed")
        store.apply(ev(.userPromptSubmit), at: t0 + 3)
        XCTAssertEqual(store.sessions["s1"]?.state, .working)
    }

    func testEndedSessionsPrunedOnExpire() {
        var store = AgentSessionStore()
        store.apply(ev(.sessionEnd), at: t0)
        XCTAssertNotNil(store.endedSessions["s1"])
        store.expire(at: t0 + 1801)
        XCTAssertTrue(store.endedSessions.isEmpty)
        store.apply(ev(.stop), at: t0 + 1802)
        XCTAssertEqual(store.sessions["s1"]?.state, .done)
    }

    func testEveryEventKindHasDefinedOutcome() {
        for kind in HookEventKind.allCases {
            var store = AgentSessionStore()
            store.apply(ev(kind, tool: "Bash"), at: t0)
            let expected: AgentState?
            // Exhaustive on purpose: a new HookEventKind must get an outcome here, or this does not compile.
            switch kind {
            case .sessionStart, .stop, .stopFailure: expected = .done
            case .userPromptSubmit, .preToolUse, .postToolUse, .postToolUseFailure: expected = .working
            case .permissionRequest: expected = .waitingForInput
            case .notification, .subagentStop, .interrupt, .sessionEnd: expected = nil
            }
            XCTAssertEqual(store.sessions["s1"]?.state, expected, "\(kind.rawValue)")
        }
    }

    func testNotificationWithoutMessage() {
        var store = AgentSessionStore()
        store.apply(ev(.notification, type: "permission_prompt"), at: t0)
        XCTAssertEqual(store.sessions["s1"]?.state, .waitingForInput)
        XCTAssertEqual(store.sessions["s1"]?.lastAction, "Needs input")
    }

    func testRedactedActionShowsOnlyToolName() throws {
        var store = AgentSessionStore()
        store.apply(ev(.preToolUse, tool: "Bash", summary: "curl -H 'Authorization: x'"), at: t0)
        let session = try XCTUnwrap(store.sessions["s1"])
        XCTAssertEqual(session.lastActionRedacted, "Bash")
        XCTAssertEqual(session.displayedAction(hidingDetails: false), "Bash: curl -H 'Authorization: x'")
        XCTAssertEqual(session.displayedAction(hidingDetails: true), "Bash")
    }

    func testRedactedActionWithoutToolName() {
        var store = AgentSessionStore()
        store.apply(ev(.preToolUse), at: t0)
        XCTAssertEqual(store.sessions["s1"]?.lastActionRedacted, "Using a tool")
    }

    func testRedactedNotificationMessage() {
        var store = AgentSessionStore()
        store.apply(ev(.notification, type: "permission_prompt", message: "Send the secret?"), at: t0)
        XCTAssertEqual(store.sessions["s1"]?.lastAction, "Send the secret?")
        XCTAssertEqual(store.sessions["s1"]?.lastActionRedacted, "Needs input")
    }

    func testRedactedFollowsPlainActions() {
        var store = AgentSessionStore()
        store.apply(ev(.userPromptSubmit), at: t0)
        XCTAssertEqual(store.sessions["s1"]?.lastActionRedacted, store.sessions["s1"]?.lastAction)
        store.apply(ev(.stop), at: t0)
        XCTAssertEqual(store.sessions["s1"]?.lastActionRedacted, store.sessions["s1"]?.lastAction)
        store.apply(ev(.permissionRequest, tool: "Bash"), at: t0)
        XCTAssertEqual(store.sessions["s1"]?.lastActionRedacted, store.sessions["s1"]?.lastAction)
    }

    func testRedactedAfterPermissionRefresh() {
        var store = AgentSessionStore()
        store.apply(ev(.permissionRequest, tool: "Bash"), at: t0)
        store.apply(ev(.postToolUse, tool: "Bash", summary: "rm -rf x"), at: t0)
        XCTAssertEqual(store.sessions["s1"]?.lastAction, "Bash: rm -rf x")
        XCTAssertEqual(store.sessions["s1"]?.lastActionRedacted, "Bash")
    }

    func testExpireResetsRedacted() {
        var store = AgentSessionStore()
        store.apply(ev(.preToolUse, tool: "Bash", summary: "ls"), at: t0)
        store.expire(at: t0 + 1000)
        XCTAssertEqual(store.sessions["s1"]?.lastAction, "No recent activity")
        XCTAssertEqual(store.sessions["s1"]?.lastActionRedacted, "No recent activity")
    }

    func testRedactedPostToolUseFailureHasNoDetails() throws {
        var store = AgentSessionStore()
        store.apply(ev(.postToolUseFailure, tool: "Bash", summary: "curl -H 'Authorization: x' secret.txt"), at: t0)
        let session = try XCTUnwrap(store.sessions["s1"])
        let shown = session.displayedAction(hidingDetails: true)
        XCTAssertFalse(shown.contains("curl"))
        XCTAssertFalse(shown.contains("secret.txt"))
    }

    func testRedactedPermissionRequestHasNoDetails() throws {
        var store = AgentSessionStore()
        store.apply(ev(.permissionRequest, tool: "Bash", summary: "rm -rf secret.txt"), at: t0)
        let session = try XCTUnwrap(store.sessions["s1"])
        let shown = session.displayedAction(hidingDetails: true)
        XCTAssertFalse(shown.contains("rm -rf"))
        XCTAssertFalse(shown.contains("secret.txt"))
    }

    func testSessionInitWithoutRedactedTextDoesNotLeakLastAction() {
        let session = AgentSession(id: "x", cwd: nil, state: .working, lastAction: "Bash: cat secret.txt",
                                   startedAt: t0, lastEventAt: t0, terminalBundleID: nil)
        XCTAssertEqual(session.displayedAction(hidingDetails: true), AgentSession.defaultRedactedAction)
        XCTAssertFalse(session.displayedAction(hidingDetails: true).contains("secret.txt"))
    }
}
