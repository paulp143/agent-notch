import Foundation

/// Claude Code hook events that Agent Notch understands. Raw values match `hook_event_name`.
public enum HookEventKind: String, CaseIterable, Sendable {
    case sessionStart = "SessionStart"
    case userPromptSubmit = "UserPromptSubmit"
    case preToolUse = "PreToolUse"
    case postToolUse = "PostToolUse"
    case postToolUseFailure = "PostToolUseFailure"
    case permissionRequest = "PermissionRequest"
    case notification = "Notification"
    case stop = "Stop"
    case stopFailure = "StopFailure"
    case subagentStop = "SubagentStop"
    case interrupt = "Interrupt"
    case sessionEnd = "SessionEnd"
}

/// A validated hook event, produced by `HookWireProtocol.parse`.
public struct HookEvent: Equatable, Sendable {
    public let kind: HookEventKind
    public let sessionID: String
    public let cwd: String?
    public let toolName: String?
    /// basename(file_path) ?? description ?? first line of command ?? pattern ?? url
    public let toolSummary: String?
    public let notificationType: String?
    /// Notification message, at most 200 characters.
    public let message: String?
    /// SessionStart source (startup, resume, clear, compact, fork).
    public let source: String?
    /// StopFailure error type.
    public let errorType: String?
    /// Bundle identifier of the terminal app that runs the session.
    public let terminalBundleID: String?

    public init(
        kind: HookEventKind,
        sessionID: String,
        cwd: String? = nil,
        toolName: String? = nil,
        toolSummary: String? = nil,
        notificationType: String? = nil,
        message: String? = nil,
        source: String? = nil,
        errorType: String? = nil,
        terminalBundleID: String? = nil
    ) {
        self.kind = kind
        self.sessionID = sessionID
        self.cwd = cwd
        self.toolName = toolName
        self.toolSummary = toolSummary
        self.notificationType = notificationType
        self.message = message
        self.source = source
        self.errorType = errorType
        self.terminalBundleID = terminalBundleID
    }
}
