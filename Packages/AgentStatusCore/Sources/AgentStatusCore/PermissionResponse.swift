import Foundation

public enum PermissionDecision: Equatable, Sendable {
    case allow
    case allowAlways(PermissionSuggestion)
    case deny(message: String?)
    /// AskUserQuestion (Phase 4): allow with the full tool_input including "answers" (a JSON object).
    case allowWithInput(Data)
}

public enum PermissionResponseBuilder {
    public static let defaultDenyMessage = "The user denied this request in Agent Notch."
    public static let maxMessageCharacters = 1000

    /// One line of hook JSON plus "\n". Empty data (= no decision, terminal prompt) if serialization fails.
    public static func json(for decision: PermissionDecision) -> Data {
        var body: [String: Any]
        switch decision {
        case .allow:
            body = ["behavior": "allow"]
        case .allowAlways(let suggestion):
            body = ["behavior": "allow"]
            if let entry = (try? JSONSerialization.jsonObject(with: suggestion.json)) as? [String: Any] {
                body["updatedPermissions"] = [entry]
            }
        case .deny(let message):
            let trimmed = (message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let text = trimmed.isEmpty ? defaultDenyMessage : String(trimmed.prefix(maxMessageCharacters))
            body = ["behavior": "deny", "message": text]
        case .allowWithInput(let input):
            guard let object = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any] else { return Data() }
            body = ["behavior": "allow", "updatedInput": object]
        }
        let output: [String: Any] = ["hookEventName": "PermissionRequest", "decision": body]
        let root: [String: Any] = ["hookSpecificOutput": output]
        guard var data = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return Data() }
        data.append(0x0A)
        return data
    }
}

/// Open permission requests, oldest first.
public struct PermissionQueue: Equatable, Sendable {
    public static let maxCount = 32
    public private(set) var items: [PermissionRequest] = []

    public init() {}

    public var current: PermissionRequest? { items.first }

    public func contains(_ id: UUID) -> Bool { items.contains { $0.id == id } }

    /// Appends at the end. False when the queue is full or the id is already queued.
    public mutating func enqueue(_ request: PermissionRequest) -> Bool {
        guard items.count < Self.maxCount, !contains(request.id) else { return false }
        items.append(request)
        return true
    }

    @discardableResult
    public mutating func remove(_ id: UUID) -> PermissionRequest? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        return items.remove(at: index)
    }

    /// Removes every request of a session and returns their ids.
    @discardableResult
    public mutating func removeAll(sessionID: String) -> [UUID] {
        let removed = items.filter { $0.sessionID == sessionID }.map(\.id)
        items.removeAll { $0.sessionID == sessionID }
        return removed
    }

    /// Removes the open questions (AskUserQuestion) of a session and returns their ids.
    @discardableResult
    public mutating func removeQuestions(sessionID: String) -> [UUID] {
        let removed = items.filter { $0.sessionID == sessionID && $0.questionSet != nil }.map(\.id)
        items.removeAll { $0.sessionID == sessionID && $0.questionSet != nil }
        return removed
    }

    @discardableResult
    public mutating func removeAll() -> [UUID] {
        let removed = items.map(\.id)
        items.removeAll()
        return removed
    }

    /// True when the event shows that Claude Code already got an answer to its question elsewhere
    /// (for example in the terminal or the VS Code dialog). Claude asks one question at a time, so the
    /// open notch question of the same session is stale. Permissions keep waiting: parallel calls of
    /// the same tool are possible there.
    public static func answersPendingQuestion(_ event: HookEvent) -> Bool {
        (event.kind == .postToolUse || event.kind == .postToolUseFailure)
            && event.toolName == AgentQuestionParser.toolName
    }

    /// Events after which an open request of the same session can no longer be answered.
    public static func endsPendingRequests(_ kind: HookEventKind) -> Bool {
        switch kind {
        case .sessionEnd, .stop, .stopFailure, .interrupt, .userPromptSubmit: return true
        default: return false
        }
    }
}
