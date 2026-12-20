import Foundation

/// The user's statusLine value before Agent Notch replaced it. value == nil means there was none.
public struct StatusLineOriginal {
    public let value: Any?

    /// There was no statusLine. Not named "none": that would collide with Optional.none.
    public static var absent: StatusLineOriginal { StatusLineOriginal(value: nil) }

    /// JSON null counts as "none".
    public init(value: Any?) {
        self.value = value is NSNull ? nil : value
    }

    /// The command to keep running: only for type "command" with a non-blank command without NUL.
    public var foreignCommand: String? {
        guard let dict = value as? [String: Any],
              dict["type"] as? String == "command",
              let command = dict["command"] as? String,
              !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !command.contains("\0")
        else { return nil }
        return command
    }

    public func isEqual(to other: StatusLineOriginal) -> Bool {
        switch (value, other.value) {
        case (nil, nil):
            return true
        case let (lhs?, rhs?):
            return NSDictionary(dictionary: ["v": lhs]).isEqual(to: ["v": rhs])
        default:
            return false
        }
    }
}

/// File in the support directory (0600):
/// {"originals":{"<resolved settings.json path>": <statusLine value or null>},"version":1}
public enum StatusLineOriginalFile {
    public static let fileName = "statusline-original.json"
    public static let version = 1

    /// Empty data or a well-formed file with an "originals" map. Anything else must not be overwritten.
    public static func isValid(_ data: Data) -> Bool {
        if data.isEmpty { return true }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        return root["originals"] is [String: Any]
    }

    /// Missing, empty or corrupt data is an empty map; never throws.
    public static func decode(_ data: Data?) -> [String: StatusLineOriginal] {
        guard let data, !data.isEmpty,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let originals = root["originals"] as? [String: Any]
        else { return [:] }
        return originals.mapValues { StatusLineOriginal(value: $0) }
    }

    public static func encode(_ originals: [String: StatusLineOriginal]) throws -> Data {
        let map: [String: Any] = originals.mapValues { $0.value ?? NSNull() }
        let root: [String: Any] = ["version": version, "originals": map]
        guard JSONSerialization.isValidJSONObject(root) else { throw ClaudeSettingsError.invalidJSON }
        var data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        return data
    }
}

/// Pure merge/unmerge of the Agent Notch statusLine entry in a Claude Code settings dictionary.
public enum ClaudeSettingsStatusLine {
    public static let key = "statusLine"

    /// Our entry: type "command" and a command that is exactly one single-quoted path to our script.
    static func isOwn(_ value: Any?) -> Bool {
        guard let dict = value as? [String: Any],
              dict["type"] as? String == "command",
              let command = dict["command"] as? String,
              let path = ClaudeSettingsHooks.unquotedScriptPath(command)
        else { return false }
        return URL(fileURLWithPath: path).lastPathComponent == StatusLineScript.fileName
    }

    /// Our entry plus every key of a foreign original except type and command (padding, refreshInterval, ...).
    public static func entry(command: String, original: StatusLineOriginal) -> [String: Any] {
        var result: [String: Any] = [:]
        if let dict = original.value as? [String: Any] {
            for (name, value) in dict where name != "type" && name != "command" {
                result[name] = value
            }
        }
        result["type"] = "command"
        result["command"] = command
        return result
    }

    /// Absent: none. Already ours: the stored original (or none). Anything else: the current value.
    public static func originalForInstall(root: [String: Any], stored: StatusLineOriginal?) -> StatusLineOriginal {
        guard let current = root[key] else { return .absent }
        if isOwn(current) { return stored ?? .absent }
        return StatusLineOriginal(value: current)
    }

    public static func installing(into root: [String: Any], command: String, original: StatusLineOriginal) -> [String: Any] {
        var result = root
        result[key] = entry(command: command, original: original)
        return result
    }

    /// Only touches our own entry: restores the original exactly, or removes the key when there was none.
    public static func uninstalling(from root: [String: Any], original: StatusLineOriginal?) -> [String: Any] {
        guard isOwn(root[key]) else { return root }
        var result = root
        if let value = original?.value {
            result[key] = value
        } else {
            result.removeValue(forKey: key)
        }
        return result
    }

    public static func status(of root: [String: Any], command: String, original: StatusLineOriginal?) -> HookInstallStatus {
        guard let current = root[key], isOwn(current) else { return .notInstalled }
        let expected = entry(command: command, original: original ?? .absent)
        guard let dict = current as? [String: Any], ClaudeSettingsHooks.isEqual(dict, expected) else { return .outdated }
        return .installed
    }

    /// unreadable wins; equal states stay; anything mixed is outdated.
    public static func combined(hooks: HookInstallStatus, statusLine: HookInstallStatus) -> HookInstallStatus {
        if case .unreadable = hooks { return hooks }
        if case .unreadable = statusLine { return statusLine }
        if hooks == statusLine { return hooks }
        return .outdated
    }
}
