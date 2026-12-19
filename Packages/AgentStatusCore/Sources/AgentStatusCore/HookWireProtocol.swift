import Foundation

public enum HookWireError: Error, Equatable {
    case tooLarge
    case missingHeader
    case badMagic
    case invalidJSON
    case missingField(String)
    case invalidSessionID
    case unsupportedEvent(String)
}

/// Wire format: "AGENTNOTCH/1|AGENTNOTCH/2 <bundleID|->\n<one-line JSON>\n" (2 = client waits for a reply)
public enum HookWireProtocol {
    public static let magic = "AGENTNOTCH/1"
    /// Version 2: the client keeps the connection open and waits for one reply (#12).
    public static let replyMagic = "AGENTNOTCH/2"
    public static let maxHeaderBytes = 256
    public static let maxMessageBytes = 4 * 1024 * 1024

    public static func parse(_ data: Data) throws -> HookEvent {
        let message = try split(data)
        let bundleID = message.bundleID
        let body = message.body
        let payload: ClaudeHookPayload
        do {
            payload = try JSONDecoder().decode(ClaudeHookPayload.self, from: body)
        } catch {
            throw HookWireError.invalidJSON
        }

        guard let sessionID = payload.sessionID else { throw HookWireError.missingField("session_id") }
        guard isValidSessionID(sessionID) else { throw HookWireError.invalidSessionID }
        guard let eventName = payload.hookEventName else { throw HookWireError.missingField("hook_event_name") }
        guard let kind = HookEventKind(rawValue: eventName) else {
            throw HookWireError.unsupportedEvent(String(eventName.prefix(64)))
        }

        var cwd = payload.cwd
        if let value = cwd, value.count > 4096 { cwd = nil }

        return HookEvent(
            kind: kind,
            sessionID: sessionID,
            cwd: cwd,
            toolName: truncate(payload.toolName, to: 128),
            toolSummary: truncate(toolSummary(payload.toolInput), to: 80),
            notificationType: truncate(payload.notificationType, to: 128),
            message: truncate(payload.message, to: 200),
            source: truncate(payload.source, to: 128),
            errorType: truncate(payload.error, to: 128),
            terminalBundleID: bundleID
        )
    }

    /// True when the header says the client waits for a reply (wire version 2).
    public static func expectsReply(_ data: Data) -> Bool {
        (try? split(data))?.magic == replyMagic
    }

    /// Splits "<magic> <bundle|->\n<body>" and validates size, header and magic (version 1 or 2).
    static func split(_ data: Data) throws -> (magic: String, bundleID: String?, body: Data) {
        guard data.count <= maxMessageBytes else { throw HookWireError.tooLarge }
        guard let newline = data.firstIndex(of: 0x0A),
              data.distance(from: data.startIndex, to: newline) <= maxHeaderBytes,
              let header = String(data: data[data.startIndex..<newline], encoding: .utf8)
        else { throw HookWireError.missingHeader }

        let parts = header.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let first = parts.first, String(first) == magic || String(first) == replyMagic else {
            throw HookWireError.badMagic
        }
        var bundleID: String?
        if parts.count == 2 {
            let candidate = String(parts[1]).trimmingCharacters(in: .whitespaces)
            if candidate != "-" && isValidBundleID(candidate) { bundleID = candidate }
        }
        return (String(first), bundleID, Data(data[data.index(after: newline)...]))
    }

    /// True when the header line exists, the body ends with "\n" and the body is a JSON object.
    public static func isComplete(_ buffer: Data) -> Bool {
        guard let newline = buffer.firstIndex(of: 0x0A) else { return false }
        let body = buffer[buffer.index(after: newline)...]
        guard body.last == 0x0A else { return false }
        guard let object = try? JSONSerialization.jsonObject(with: Data(body)) else { return false }
        return object is [String: Any]
    }

    static func isValidSessionID(_ value: String) -> Bool {
        guard (1...128).contains(value.count) else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII
                || scalar == "." || scalar == "_" || scalar == "-"
        }
    }

    static func isValidBundleID(_ value: String) -> Bool {
        guard (1...255).contains(value.count) else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII
                || scalar == "." || scalar == "-"
        }
    }

    static func truncate(_ value: String?, to limit: Int) -> String? {
        guard let value else { return nil }
        guard value.count > limit else { return value }
        return String(value.prefix(limit)) + "…"
    }

    static func toolSummary(_ input: ClaudeHookPayload.ToolInput?) -> String? {
        guard let input else { return nil }
        if let path = input.filePath, !path.isEmpty {
            return URL(fileURLWithPath: path).lastPathComponent
        }
        if let description = input.description, !description.isEmpty { return description }
        if let command = input.command,
           let firstLine = command.split(separator: "\n", omittingEmptySubsequences: true).first {
            return String(firstLine)
        }
        if let pattern = input.pattern, !pattern.isEmpty { return pattern }
        if let url = input.url, !url.isEmpty { return URL(string: url)?.host ?? "web request" }
        return nil
    }
}

/// Reads a value of the given key as String; wrong types become nil instead of throwing.
private func tolerantString<Key: CodingKey>(_ container: KeyedDecodingContainer<Key>, _ key: Key) -> String? {
    (try? container.decodeIfPresent(String.self, forKey: key)) ?? nil
}

struct ClaudeHookPayload: Decodable {
    let sessionID: String?
    let hookEventName: String?
    let cwd: String?
    let toolName: String?
    let toolInput: ToolInput?
    let notificationType: String?
    let message: String?
    let source: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case hookEventName = "hook_event_name"
        case cwd
        case toolName = "tool_name"
        case toolInput = "tool_input"
        case notificationType = "notification_type"
        case message
        case source
        case error
    }

    struct ToolInput: Decodable {
        let filePath: String?
        let command: String?
        let description: String?
        let pattern: String?
        let url: String?

        enum CodingKeys: String, CodingKey {
            case filePath = "file_path"
            case command
            case description
            case pattern
            case url
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            filePath = tolerantString(container, .filePath)
            command = tolerantString(container, .command)
            description = tolerantString(container, .description)
            pattern = tolerantString(container, .pattern)
            url = tolerantString(container, .url)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = tolerantString(container, .sessionID)
        hookEventName = tolerantString(container, .hookEventName)
        cwd = tolerantString(container, .cwd)
        toolName = tolerantString(container, .toolName)
        toolInput = (try? container.decodeIfPresent(ToolInput.self, forKey: .toolInput)) ?? nil
        notificationType = tolerantString(container, .notificationType)
        message = tolerantString(container, .message)
        source = tolerantString(container, .source)
        error = tolerantString(container, .error)
    }
}
