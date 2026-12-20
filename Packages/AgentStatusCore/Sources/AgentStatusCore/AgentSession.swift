import Foundation

public enum AgentState: String, Sendable, Equatable, CaseIterable {
    case working
    case waitingForInput
    case done
}

public struct AgentSession: Identifiable, Equatable, Sendable {
    public let id: String
    public var cwd: String?
    public var projectName: String
    public var state: AgentState
    public var lastAction: String
    /// lastAction without commands, file names, patterns, hosts or notification texts (#28).
    public var lastActionRedacted: String
    public var startedAt: Date
    public var lastEventAt: Date
    public var terminalBundleID: String?
    /// Tool of the open PermissionRequest; PostToolUse of other (parallel) tools keeps the session waiting.
    public var pendingPermissionTool: String?

    /// Shown when details are hidden and no redacted text was supplied.
    public static let defaultRedactedAction = "Activity"

    public init(
        id: String,
        cwd: String?,
        state: AgentState,
        lastAction: String,
        startedAt: Date,
        lastEventAt: Date,
        terminalBundleID: String?,
        lastActionRedacted: String? = nil
    ) {
        self.id = id
        self.cwd = cwd
        self.projectName = AgentSession.projectName(for: cwd)
        self.state = state
        self.lastAction = lastAction
        // Fail-safe: a caller that gives no redacted text must not leak details of lastAction.
        self.lastActionRedacted = lastActionRedacted ?? AgentSession.defaultRedactedAction
        self.startedAt = startedAt
        self.lastEventAt = lastEventAt
        self.terminalBundleID = terminalBundleID
    }

    public func displayedAction(hidingDetails: Bool) -> String { hidingDetails ? lastActionRedacted : lastAction }

    /// Last path component of cwd, or "Claude Code" when unknown.
    public static func projectName(for cwd: String?) -> String {
        guard let cwd, !cwd.isEmpty else { return "Claude Code" }
        let name = URL(fileURLWithPath: cwd).lastPathComponent
        return (name.isEmpty || name == "/") ? "Claude Code" : name
    }
}

public enum ClosedNotchIndicator: Equatable, Sendable {
    case hidden
    case working(count: Int)
    case waiting(count: Int)
    case finished

    public var isWaiting: Bool {
        if case .waiting = self { return true }
        return false
    }

    public var isVisible: Bool { self != .hidden }
}
