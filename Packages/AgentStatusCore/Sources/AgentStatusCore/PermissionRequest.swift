import Foundation

/// What the notch shows for a permission request.
public struct PermissionDetail: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case command, filePath, url, pattern, other
    }
    public let kind: Kind
    /// Bash command, file path, URL, pattern or compact JSON of tool_input. At most 4000 characters (+ "…").
    public let primary: String
    /// Description, prompt, search path or start of the new content. At most 300 characters (+ "…").
    public let secondary: String?

    public init(kind: Kind, primary: String, secondary: String?) {
        self.kind = kind
        self.primary = primary
        self.secondary = secondary
    }
}

/// One `addRules` + `allow` entry from `permission_suggestions`, reduced to known keys.
public struct PermissionSuggestion: Equatable, Sendable {
    /// JSON object sent back as `updatedPermissions[0]`.
    public let json: Data
    /// e.g. "Bash(npm test)" or "Read, WebFetch(domain:example.com)"
    public let ruleLabel: String
    /// session, localSettings, projectSettings or userSettings
    public let destination: String

    public init(json: Data, ruleLabel: String, destination: String) {
        self.json = json
        self.ruleLabel = ruleLabel
        self.destination = destination
    }

    public var destinationLabel: String {
        switch destination {
        case "session": return "this session"
        case "localSettings": return "this project (local settings)"
        case "projectSettings": return "this project (shared settings)"
        case "userSettings": return "all projects"
        default: return destination
        }
    }
}

/// A PermissionRequest hook waiting for an answer. Contents stay in memory only and are never logged.
public struct PermissionRequest: Identifiable, Equatable, Sendable {
    /// Same as the id of the AgentReplyChannel that carries the answer.
    public let id: UUID
    public let sessionID: String
    public let projectName: String
    public let toolName: String
    public let detail: PermissionDetail
    /// nil = "Always allow" is disabled.
    public let suggestion: PermissionSuggestion?
    public let receivedAt: Date

    public init(id: UUID, sessionID: String, projectName: String, toolName: String,
                detail: PermissionDetail, suggestion: PermissionSuggestion?, receivedAt: Date) {
        self.id = id
        self.sessionID = sessionID
        self.projectName = projectName
        self.toolName = toolName
        self.detail = detail
        self.suggestion = suggestion
        self.receivedAt = receivedAt
    }

    /// Allowing these needs updatedInput (Phase 4, #15). The notch never decides them.
    public static let undecidableTools: Set<String> = ["AskUserQuestion", "ExitPlanMode"]

    public static func isDecidable(toolName: String) -> Bool {
        !undecidableTools.contains(toolName)
    }
}

public enum PermissionRequestParser {
    static let maxPrimaryCharacters = 4000
    static let maxSecondaryCharacters = 300
    static let maxRules = 16
    static let allowedDestinations: Set<String> = ["session", "localSettings", "projectSettings", "userSettings"]

    /// Parses a wire message (version 1 or 2) whose event is PermissionRequest.
    public static func parse(_ data: Data, id: UUID, receivedAt: Date) throws -> PermissionRequest {
        let event = try HookWireProtocol.parse(data)
        guard event.kind == .permissionRequest else {
            throw HookWireError.unsupportedEvent(event.kind.rawValue)
        }
        let body = try HookWireProtocol.split(data).body
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            throw HookWireError.invalidJSON
        }
        let rawName = (object["tool_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let toolName = HookWireProtocol.truncate(rawName, to: 128) ?? "Tool"
        let input = object["tool_input"] as? [String: Any] ?? [:]
        let suggestions = object["permission_suggestions"] as? [Any] ?? []
        return PermissionRequest(
            id: id,
            sessionID: event.sessionID,
            projectName: AgentSession.projectName(for: event.cwd),
            toolName: toolName,
            detail: detail(from: input),
            suggestion: alwaysAllowSuggestion(from: suggestions),
            receivedAt: receivedAt
        )
    }

    static func detail(from input: [String: Any]) -> PermissionDetail {
        func text(_ key: String) -> String? {
            guard let value = input[key] as? String, !value.isEmpty else { return nil }
            return value
        }
        func secondary(_ value: String?) -> String? {
            value.map { clip($0, maxSecondaryCharacters) }
        }
        if let command = text("command") {
            return PermissionDetail(kind: .command, primary: clip(command, maxPrimaryCharacters),
                                    secondary: secondary(text("description")))
        }
        if let path = text("file_path") ?? text("notebook_path") {
            return PermissionDetail(kind: .filePath, primary: clip(path, maxPrimaryCharacters),
                                    secondary: secondary(text("new_string") ?? text("content") ?? text("new_source")))
        }
        if let url = text("url") {
            return PermissionDetail(kind: .url, primary: clip(url, maxPrimaryCharacters),
                                    secondary: secondary(text("prompt")))
        }
        if let pattern = text("pattern") {
            return PermissionDetail(kind: .pattern, primary: clip(pattern, maxPrimaryCharacters),
                                    secondary: secondary(text("path")))
        }
        return PermissionDetail(kind: .other, primary: clip(compactJSON(input), maxPrimaryCharacters), secondary: nil)
    }

    /// First entry with type addRules, behavior allow, a known destination and valid rules.
    static func alwaysAllowSuggestion(from suggestions: [Any]) -> PermissionSuggestion? {
        for case let entry as [String: Any] in suggestions {
            guard entry["type"] as? String == "addRules",
                  entry["behavior"] as? String == "allow",
                  let destination = entry["destination"] as? String,
                  allowedDestinations.contains(destination),
                  let rawRules = entry["rules"] as? [Any],
                  !rawRules.isEmpty, rawRules.count <= maxRules
            else { continue }
            var rules: [[String: Any]] = []
            var labels: [String] = []
            var valid = true
            for raw in rawRules {
                guard let rule = raw as? [String: Any],
                      let toolName = rule["toolName"] as? String,
                      !toolName.isEmpty, toolName.count <= 256
                else { valid = false; break }
                var clean: [String: Any] = ["toolName": toolName]
                if let content = rule["ruleContent"] {
                    guard let text = content as? String, text.count <= 4096 else { valid = false; break }
                    clean["ruleContent"] = text
                    labels.append("\(toolName)(\(text))")
                } else {
                    labels.append(toolName)
                }
                rules.append(clean)
            }
            guard valid else { continue }
            let cleaned: [String: Any] = ["type": "addRules", "behavior": "allow", "destination": destination, "rules": rules]
            guard let json = try? JSONSerialization.data(withJSONObject: cleaned, options: [.sortedKeys, .withoutEscapingSlashes])
            else { continue }
            return PermissionSuggestion(json: json, ruleLabel: labels.joined(separator: ", "), destination: destination)
        }
        return nil
    }

    static func clip(_ value: String, _ limit: Int) -> String {
        value.count > limit ? String(value.prefix(limit)) + "…" : value
    }

    static func compactJSON(_ object: [String: Any]) -> String {
        guard !object.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8)
        else { return "(no parameters)" }
        return text
    }
}
