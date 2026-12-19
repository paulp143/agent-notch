import Foundation

public enum ClaudeSettingsError: Error, Equatable {
    case invalidJSON
    case notAJSONObject
    case hooksNotAnObject
    case eventNotAnArray(String)
}

public enum HookInstallStatus: Equatable, Sendable {
    case notInstalled
    case installed
    case outdated
    case unreadable(String)
}

/// Pure merge/unmerge of Agent Notch hook entries in a Claude Code settings dictionary.
public enum ClaudeSettingsHooks {
    public static let marker = HookScript.fileName
    public static let timeoutSeconds = 5
    /// Script names that identify Agent Notch handlers.
    public static let ownScriptNames: Set<String> = [HookScript.fileName, PermissionHookScript.fileName]

    /// Commands written into settings.json. PermissionRequest gets its own blocking handler (#12).
    public struct Commands: Equatable, Sendable {
        public let event: String
        public let permission: String
        public let permissionTimeout: Int

        public init(event: String, permission: String, permissionTimeout: Int) {
            self.event = event
            self.permission = permission
            self.permissionTimeout = PermissionHookScript.clampedTimeout(permissionTimeout)
        }

        func command(for kind: HookEventKind) -> String { kind == .permissionRequest ? permission : event }

        func timeout(for kind: HookEventKind) -> Int {
            kind == .permissionRequest ? permissionTimeout : ClaudeSettingsHooks.timeoutSeconds
        }
    }

    public static func command(forScriptPath path: String) -> String {
        HookScript.shellSingleQuoted(path)
    }

    /// nil, empty or whitespace-only data is an empty settings object.
    public static func parse(_ data: Data?) throws -> [String: Any] {
        guard let data,
              let text = String(data: data, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            if let data, !data.isEmpty, String(data: data, encoding: .utf8) == nil {
                throw ClaudeSettingsError.invalidJSON
            }
            return [:]
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw ClaudeSettingsError.invalidJSON
        }
        guard let dictionary = object as? [String: Any] else { throw ClaudeSettingsError.notAJSONObject }
        return dictionary
    }

    public static func serialize(_ root: [String: Any]) throws -> Data {
        do {
            var data = try JSONSerialization.data(
                withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            data.append(0x0A)
            return data
        } catch {
            throw ClaudeSettingsError.invalidJSON
        }
    }

    static func isOwnHandler(_ handler: Any) -> Bool {
        guard let dict = handler as? [String: Any],
              dict["type"] as? String == "command",
              let command = dict["command"] as? String,
              let path = unquotedScriptPath(command)
        else { return false }
        return ownScriptNames.contains(URL(fileURLWithPath: path).lastPathComponent)
    }

    /// Our command is exactly one single-quoted path (see `command(forScriptPath:)`).
    /// Returns the unquoted path, or nil for anything else (e.g. foreign commands that only mention the marker).
    static func unquotedScriptPath(_ command: String) -> String? {
        guard command.count >= 2, command.hasPrefix("'"), command.hasSuffix("'") else { return nil }
        let inner = String(command.dropFirst().dropLast())
        let path = inner.replacingOccurrences(of: #"'\''"#, with: "'")
        guard shellSingleQuotedRoundTrips(path, command) else { return nil }
        return path
    }

    static func shellSingleQuotedRoundTrips(_ path: String, _ command: String) -> Bool {
        HookScript.shellSingleQuoted(path) == command
    }

    public static func uninstalling(from root: [String: Any]) throws -> [String: Any] {
        guard let hooksValue = root["hooks"] else { return root }
        guard var hooks = hooksValue as? [String: Any] else { throw ClaudeSettingsError.hooksNotAnObject }
        var anyChange = false
        for (event, value) in hooks {
            guard let groups = value as? [Any] else { throw ClaudeSettingsError.eventNotAnArray(event) }
            var newGroups: [Any] = []
            var changed = false
            for group in groups {
                guard var groupDict = group as? [String: Any],
                      let handlers = groupDict["hooks"] as? [Any]
                else {
                    newGroups.append(group)
                    continue
                }
                let kept = handlers.filter { !isOwnHandler($0) }
                if kept.count == handlers.count {
                    newGroups.append(group)
                    continue
                }
                changed = true
                if kept.isEmpty { continue }
                groupDict["hooks"] = kept
                newGroups.append(groupDict)
            }
            guard changed else { continue }
            anyChange = true
            if newGroups.isEmpty {
                hooks.removeValue(forKey: event)
            } else {
                hooks[event] = newGroups
            }
        }
        var result = root
        if anyChange && hooks.isEmpty {
            result.removeValue(forKey: "hooks")
        } else {
            result["hooks"] = hooks
        }
        return result
    }

    public static func installing(
        into root: [String: Any],
        commands: Commands,
        events: [HookEventKind] = HookEventKind.allCases
    ) throws -> [String: Any] {
        var result = try uninstalling(from: root)
        var hooks = (result["hooks"] as? [String: Any]) ?? [:]
        for event in events {
            var groups = (hooks[event.rawValue] as? [Any]) ?? []
            let handler: [String: Any] = [
                "type": "command", "command": commands.command(for: event), "timeout": commands.timeout(for: event),
            ]
            groups.append(["hooks": [handler]] as [String: Any])
            hooks[event.rawValue] = groups
        }
        result["hooks"] = hooks
        return result
    }

    /// installed = every event has exactly one own handler with the expected command and timeout.
    public static func status(
        of root: [String: Any],
        commands: Commands,
        events: [HookEventKind] = HookEventKind.allCases
    ) -> HookInstallStatus {
        guard let hooks = root["hooks"] as? [String: Any] else { return .notInstalled }
        var foundOwn = false
        for (_, value) in hooks {
            for handler in handlers(in: value) where isOwnHandler(handler) { foundOwn = true }
        }
        guard foundOwn else { return .notInstalled }
        for event in events {
            let own = handlers(in: hooks[event.rawValue] as Any)
                .filter { isOwnHandler($0) }
                .compactMap { $0 as? [String: Any] }
            guard own.count == 1, let handler = own.first,
                  handler["command"] as? String == commands.command(for: event),
                  handler["timeout"] as? Int == commands.timeout(for: event)
            else { return .outdated }
        }
        return .installed
    }

    static func handlers(in eventValue: Any) -> [Any] {
        guard let groups = eventValue as? [Any] else { return [] }
        return groups.flatMap { group -> [Any] in
            guard let dict = group as? [String: Any], let list = dict["hooks"] as? [Any] else { return [] }
            return list
        }
    }

    public static func isEqual(_ lhs: [String: Any], _ rhs: [String: Any]) -> Bool {
        NSDictionary(dictionary: lhs).isEqual(to: rhs)
    }
}
