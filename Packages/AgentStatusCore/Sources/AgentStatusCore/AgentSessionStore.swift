import Foundation

public struct AgentExpiryPolicy: Equatable, Sendable {
    public var workingStaleAfter: TimeInterval
    public var doneRemoveAfter: TimeInterval
    public var waitingRemoveAfter: TimeInterval
    public var maxSessions: Int

    public static let standard = AgentExpiryPolicy(
        workingStaleAfter: 900, doneRemoveAfter: 1800, waitingRemoveAfter: 14_400, maxSessions: 32
    )

    public init(workingStaleAfter: TimeInterval, doneRemoveAfter: TimeInterval,
                waitingRemoveAfter: TimeInterval, maxSessions: Int) {
        self.workingStaleAfter = workingStaleAfter
        self.doneRemoveAfter = doneRemoveAfter
        self.waitingRemoveAfter = waitingRemoveAfter
        self.maxSessions = maxSessions
    }
}

public struct AgentStateChange: Equatable, Sendable {
    public let sessionID: String
    /// nil = session was created
    public let from: AgentState?
    /// nil = session was removed
    public let to: AgentState?

    public init(sessionID: String, from: AgentState?, to: AgentState?) {
        self.sessionID = sessionID
        self.from = from
        self.to = to
    }
}

public struct AgentSessionStore: Equatable, Sendable {
    public private(set) var sessions: [String: AgentSession] = [:]
    public let policy: AgentExpiryPolicy

    static let waitingNotificationTypes: Set<String> = [
        "permission_prompt", "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input",
    ]

    public init(policy: AgentExpiryPolicy = .standard) {
        self.policy = policy
    }

    /// What an event does. `nil` from `effect(for:existing:)` means "ignore, only touch lastEventAt".
    struct Effect: Equatable {
        let createIfMissing: Bool
        let state: AgentState?
        let lastAction: String?
    }

    static func effect(for event: HookEvent, existing: AgentSession?) -> Effect? {
        switch event.kind {
        case .sessionStart:
            let action: String
            switch event.source {
            case "resume": action = "Session resumed"
            case "clear": action = "Context cleared"
            case "compact": action = "Context compacted"
            default: action = "Session started"
            }
            return Effect(createIfMissing: true, state: existing == nil ? .done : nil, lastAction: action)
        case .userPromptSubmit:
            return Effect(createIfMissing: true, state: .working, lastAction: "Prompt submitted")
        case .preToolUse:
            return Effect(createIfMissing: true, state: .working, lastAction: toolAction(event))
        case .postToolUse:
            return Effect(createIfMissing: true, state: .working,
                          lastAction: existing == nil ? toolAction(event) : nil)
        case .postToolUseFailure:
            return Effect(createIfMissing: true, state: .working,
                          lastAction: "\(event.toolName ?? "Tool") failed")
        case .permissionRequest:
            return Effect(createIfMissing: true, state: .waitingForInput,
                          lastAction: "Needs permission: \(event.toolName ?? "tool")")
        case .notification:
            guard let type = event.notificationType, waitingNotificationTypes.contains(type) else { return nil }
            return Effect(createIfMissing: true, state: .waitingForInput, lastAction: event.message ?? "Needs input")
        case .stop:
            return Effect(createIfMissing: true, state: .done, lastAction: "Finished")
        case .stopFailure:
            return Effect(createIfMissing: true, state: .done, lastAction: "Error: \(event.errorType ?? "unknown")")
        case .subagentStop:
            return nil
        case .interrupt:
            return Effect(createIfMissing: false, state: .done, lastAction: "Interrupted")
        case .sessionEnd:
            return nil // handled separately in apply
        }
    }

    static func toolAction(_ event: HookEvent) -> String {
        switch (event.toolName, event.toolSummary) {
        case let (tool?, summary?): return "\(tool): \(summary)"
        case let (tool?, nil): return tool
        default: return "Using a tool"
        }
    }

    /// Returns a change only when a session was created, removed or changed its state.
    @discardableResult
    public mutating func apply(_ event: HookEvent, at now: Date) -> AgentStateChange? {
        let id = event.sessionID
        let existing = sessions[id]

        if event.kind == .sessionEnd {
            guard let existing else { return nil }
            sessions[id] = nil
            return AgentStateChange(sessionID: id, from: existing.state, to: nil)
        }

        guard let effect = Self.effect(for: event, existing: existing) else {
            if var session = existing {
                session.lastEventAt = now
                Self.refreshMetadata(&session, from: event)
                sessions[id] = session
            }
            return nil
        }

        if existing == nil && !effect.createIfMissing { return nil }

        var session = existing ?? AgentSession(
            id: id,
            cwd: event.cwd,
            state: effect.state ?? .done,
            lastAction: effect.lastAction ?? "Session started",
            startedAt: now,
            lastEventAt: now,
            terminalBundleID: event.terminalBundleID
        )
        let oldState = existing?.state
        if let state = effect.state { session.state = state }
        if let action = effect.lastAction { session.lastAction = action }
        session.lastEventAt = now
        Self.refreshMetadata(&session, from: event)
        sessions[id] = session
        evictOverflow(keeping: id)

        if oldState == nil { return AgentStateChange(sessionID: id, from: nil, to: session.state) }
        if oldState != session.state { return AgentStateChange(sessionID: id, from: oldState, to: session.state) }
        return nil
    }

    /// Strictly greater than the limit: exactly at the limit nothing happens.
    @discardableResult
    public mutating func expire(at now: Date) -> [AgentStateChange] {
        var changes: [AgentStateChange] = []
        for id in sessions.keys.sorted() {
            guard var session = sessions[id] else { continue }
            let idle = now.timeIntervalSince(session.lastEventAt)
            switch session.state {
            case .working where idle > policy.workingStaleAfter:
                session.state = .done
                session.lastAction = "No recent activity"
                sessions[id] = session
                changes.append(AgentStateChange(sessionID: id, from: .working, to: .done))
            case .done where idle > policy.doneRemoveAfter:
                sessions[id] = nil
                changes.append(AgentStateChange(sessionID: id, from: .done, to: nil))
            case .waitingForInput where idle > policy.waitingRemoveAfter:
                sessions[id] = nil
                changes.append(AgentStateChange(sessionID: id, from: .waitingForInput, to: nil))
            default:
                break
            }
        }
        return changes
    }

    public mutating func removeAll() {
        sessions.removeAll()
    }

    /// Order: waitingForInput, working, done; within each lastEventAt descending, then id ascending.
    public var sortedSessions: [AgentSession] {
        sessions.values.sorted { lhs, rhs in
            let l = Self.rank(lhs.state), r = Self.rank(rhs.state)
            if l != r { return l < r }
            if lhs.lastEventAt != rhs.lastEventAt { return lhs.lastEventAt > rhs.lastEventAt }
            return lhs.id < rhs.id
        }
    }

    public func closedIndicator(showFinishedFlash: Bool) -> ClosedNotchIndicator {
        let waiting = sessions.values.filter { $0.state == .waitingForInput }.count
        if waiting > 0 { return .waiting(count: waiting) }
        let working = sessions.values.filter { $0.state == .working }.count
        if working > 0 { return .working(count: working) }
        return showFinishedFlash ? .finished : .hidden
    }

    static func rank(_ state: AgentState) -> Int {
        switch state {
        case .waitingForInput: return 0
        case .working: return 1
        case .done: return 2
        }
    }

    static func refreshMetadata(_ session: inout AgentSession, from event: HookEvent) {
        if let cwd = event.cwd {
            session.cwd = cwd
            session.projectName = AgentSession.projectName(for: cwd)
        }
        if let bundle = event.terminalBundleID { session.terminalBundleID = bundle }
    }

    mutating func evictOverflow(keeping keptID: String) {
        while sessions.count > policy.maxSessions {
            let candidates = sessions.values.filter { $0.id != keptID }
            guard let oldest = candidates.min(by: { $0.lastEventAt < $1.lastEventAt }) else { return }
            sessions[oldest.id] = nil
        }
    }
}
