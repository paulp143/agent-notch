import Foundation

/// What the notch shows for a permission request.
public struct PermissionDetail: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case command, filePath, url, pattern, other
    }
    public let kind: Kind
    /// Bash command, file path, URL, pattern or compact JSON of tool_input. At most 4000 characters (+ "…").
    public let primary: String
    /// Description, prompt or search path (at most 300 characters + "…"); for file edits the new content
    /// (at most 4000 characters + "…").
    public let secondary: String?
    /// For file edits: the text that is replaced (old_string), at most 4000 characters (+ "…").
    public let removed: String?
    /// True when part of what would be allowed is not shown (command, path or edited content was cut).
    /// Such requests are never decided in the notch; Claude Code asks in the terminal.
    public let isTruncated: Bool
    /// True when control, format or bidirectional characters were replaced by visible placeholders.
    public let hasHiddenCharacters: Bool

    public init(kind: Kind, primary: String, secondary: String?, removed: String? = nil,
                isTruncated: Bool = false, hasHiddenCharacters: Bool = false) {
        self.kind = kind
        self.primary = primary
        self.secondary = secondary
        self.removed = removed
        self.isTruncated = isTruncated
        self.hasHiddenCharacters = hasHiddenCharacters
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
    /// True when a rule allows a whole tool (no ruleContent) or uses a wildcard.
    public let isBroad: Bool

    public init(json: Data, ruleLabel: String, destination: String, isBroad: Bool = false) {
        self.json = json
        self.ruleLabel = ruleLabel
        self.destination = destination
        self.isBroad = isBroad
    }

    /// Broad rules and rules outside this session/project deserve a visible warning.
    public var needsWarning: Bool {
        isBroad || destination == "userSettings" || destination == "projectSettings"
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
    /// AskUserQuestion the notch can answer (Phase 4, #15). nil for other tools and for questions
    /// that must be answered in the terminal.
    public let questionSet: AgentQuestionSet?

    public init(id: UUID, sessionID: String, projectName: String, toolName: String,
                detail: PermissionDetail, suggestion: PermissionSuggestion?, receivedAt: Date,
                questionSet: AgentQuestionSet? = nil) {
        self.id = id
        self.sessionID = sessionID
        self.projectName = projectName
        self.toolName = toolName
        self.detail = detail
        self.suggestion = suggestion
        self.receivedAt = receivedAt
        self.questionSet = questionSet
    }

    /// Allowing these needs updatedInput (Phase 4, #15). The notch never decides them.
    /// AskUserQuestion is answered through `questionSet` instead (Phase 4); ExitPlanMode stays in the terminal.
    public static let undecidableTools: Set<String> = ["AskUserQuestion", "ExitPlanMode"]

    public static func isDecidable(toolName: String) -> Bool {
        !undecidableTools.contains(toolName)
    }

    /// The notch only decides requests whose full content it can show.
    public var mustAnswerInTerminal: Bool {
        if toolName == AgentQuestionParser.toolName { return questionSet == nil }
        return !Self.isDecidable(toolName: toolName) || detail.isTruncated
    }

    /// True when the notch may show this request. Questions also need their own setting.
    public func isShownInNotch(questionsEnabled: Bool) -> Bool {
        !mustAnswerInTerminal && (questionSet == nil || questionsEnabled)
    }
}

public enum PermissionRequestParser {
    static let maxPrimaryCharacters = 4000
    static let maxSecondaryCharacters = 300
    static let maxEditCharacters = 4000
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
        let questionSet = rawName == AgentQuestionParser.toolName ? AgentQuestionParser.parse(input) : nil
        return PermissionRequest(
            id: id,
            sessionID: event.sessionID,
            projectName: AgentSession.projectName(for: event.cwd),
            toolName: toolName,
            detail: detail(from: input),
            suggestion: alwaysAllowSuggestion(from: suggestions),
            receivedAt: receivedAt,
            questionSet: questionSet
        )
    }

    static func detail(from input: [String: Any]) -> PermissionDetail {
        func text(_ key: String) -> String? {
            guard let value = input[key] as? String, !value.isEmpty else { return nil }
            return value
        }
        if let command = text("command") {
            return build(.command, primary: command, secondary: text("description"))
        }
        if let path = text("file_path") ?? text("notebook_path") {
            return build(.filePath, primary: path,
                         secondary: text("new_string") ?? text("content") ?? text("new_source"),
                         secondaryLimit: maxEditCharacters, secondaryCounts: true,
                         removed: text("old_string"))
        }
        if let url = text("url") {
            return build(.url, primary: url, secondary: text("prompt"))
        }
        if let pattern = text("pattern") {
            return build(.pattern, primary: pattern, secondary: text("path"))
        }
        return build(.other, primary: compactJSON(input), secondary: nil)
    }

    /// Masks hidden characters, clips to the limits and records whether anything that would be allowed was cut.
    /// `secondaryCounts` = the secondary text is part of what gets allowed (file content), not just a description.
    static func build(_ kind: PermissionDetail.Kind, primary: String, secondary: String?,
                      secondaryLimit: Int = maxSecondaryCharacters, secondaryCounts: Bool = false,
                      removed: String? = nil) -> PermissionDetail {
        let maskedPrimary = maskHiddenCharacters(primary)
        let maskedSecondary = secondary.map(maskHiddenCharacters)
        let maskedRemoved = removed.map(maskHiddenCharacters)
        var truncated = maskedPrimary.text.count > maxPrimaryCharacters
        if secondaryCounts, let value = maskedSecondary, value.text.count > secondaryLimit { truncated = true }
        if let value = maskedRemoved, value.text.count > maxEditCharacters { truncated = true }
        let hidden = maskedPrimary.changed || (maskedSecondary?.changed ?? false) || (maskedRemoved?.changed ?? false)
        return PermissionDetail(
            kind: kind,
            primary: clip(maskedPrimary.text, maxPrimaryCharacters),
            secondary: maskedSecondary.map { clip($0.text, secondaryLimit) },
            removed: maskedRemoved.map { clip($0.text, maxEditCharacters) },
            isTruncated: truncated,
            hasHiddenCharacters: hidden
        )
    }

    /// Replaces control (Cc, except newline and tab) and format (Cf: bidi overrides, zero-width…) characters
    /// with a visible "⟨U+XXXX⟩" so the notch shows what really runs.
    static func maskHiddenCharacters(_ value: String) -> (text: String, changed: Bool) {
        var result = String.UnicodeScalarView()
        var changed = false
        for scalar in value.unicodeScalars {
            let category = scalar.properties.generalCategory
            let hidden = (category == .control && scalar != "\n" && scalar != "\t") || category == .format
            if hidden {
                changed = true
                result.append(contentsOf: String(format: "⟨U+%04X⟩", scalar.value).unicodeScalars)
            } else {
                result.append(scalar)
            }
        }
        return (String(result), changed)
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
            var broad = false
            for raw in rawRules {
                guard let rule = raw as? [String: Any],
                      let toolName = rule["toolName"] as? String,
                      !toolName.isEmpty, toolName.count <= 256
                else { valid = false; break }
                guard !maskHiddenCharacters(toolName).changed else { valid = false; break }
                var clean: [String: Any] = ["toolName": toolName]
                if let content = rule["ruleContent"] {
                    guard let text = content as? String, text.count <= 4096,
                          !maskHiddenCharacters(text).changed
                    else { valid = false; break }
                    clean["ruleContent"] = text
                    labels.append("\(toolName)(\(text))")
                    if text.contains("*") { broad = true }
                } else {
                    labels.append(toolName)
                    broad = true
                }
                rules.append(clean)
            }
            guard valid else { continue }
            let cleaned: [String: Any] = ["type": "addRules", "behavior": "allow", "destination": destination, "rules": rules]
            guard let json = try? JSONSerialization.data(withJSONObject: cleaned, options: [.sortedKeys, .withoutEscapingSlashes])
            else { continue }
            return PermissionSuggestion(json: json, ruleLabel: labels.joined(separator: ", "),
                                        destination: destination, isBroad: broad)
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
