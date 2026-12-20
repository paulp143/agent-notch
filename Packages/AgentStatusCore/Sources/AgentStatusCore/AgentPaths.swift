import Darwin
import Foundation

public struct AgentPaths: Equatable, Sendable {
    public let supportDirectory: URL
    public static let maxSocketPathBytes = 103

    public init(supportDirectory: URL) {
        self.supportDirectory = supportDirectory
    }

    public var socketURL: URL { supportDirectory.appendingPathComponent("agent.sock", isDirectory: false) }
    public var hookScriptURL: URL { supportDirectory.appendingPathComponent(HookScript.fileName, isDirectory: false) }
    public var permissionHookScriptURL: URL {
        supportDirectory.appendingPathComponent(PermissionHookScript.fileName, isDirectory: false)
    }
    public var statusLineScriptURL: URL {
        supportDirectory.appendingPathComponent(StatusLineScript.fileName, isDirectory: false)
    }
    public var statusLineOriginalURL: URL {
        supportDirectory.appendingPathComponent(StatusLineOriginalFile.fileName, isDirectory: false)
    }
    public var usageLimitsURL: URL {
        supportDirectory.appendingPathComponent(UsageLimitsFile.fileName, isDirectory: false)
    }
    public var socketPathFitsSunPath: Bool { socketURL.path.utf8.count <= Self.maxSocketPathBytes }

    /// <home>/Library/Application Support/AgentNotch
    public static func standard(homeDirectory: URL = AgentPaths.realHomeDirectory()) -> AgentPaths {
        AgentPaths(supportDirectory: homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("AgentNotch", isDirectory: true))
    }

    /// The user's real home directory (not a sandbox container).
    public static func realHomeDirectory() -> URL {
        if let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }
}

public enum ClaudeConfigSource: String, Equatable, Sendable {
    case override, environment, standard
    /// Shown in the settings as the origin of the config directory.
    public var label: String {
        switch self {
        case .override: return "Override (Agent Notch setting)"
        case .environment: return "CLAUDE_CONFIG_DIR (environment)"
        case .standard: return "Default (~/.claude)"
        }
    }
}

public struct ClaudeConfigDirectory: Equatable, Sendable {
    public let url: URL
    public let source: ClaudeConfigSource

    public init(url: URL, source: ClaudeConfigSource) {
        self.url = url
        self.source = source
    }
}

public enum ClaudeConfigLocator {
    /// override (trimmed, non-empty) > environment["CLAUDE_CONFIG_DIR"] (non-empty) > home/.claude.
    /// A leading "~" expands to homeDirectory.
    public static func resolve(override: String?, environment: [String: String], homeDirectory: URL) -> ClaudeConfigDirectory {
        let trimmedOverride = override?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedOverride.isEmpty {
            return ClaudeConfigDirectory(url: expand(trimmedOverride, home: homeDirectory), source: .override)
        }
        let env = environment["CLAUDE_CONFIG_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !env.isEmpty {
            return ClaudeConfigDirectory(url: expand(env, home: homeDirectory), source: .environment)
        }
        return ClaudeConfigDirectory(url: homeDirectory.appendingPathComponent(".claude", isDirectory: true), source: .standard)
    }

    public static func configDirectory(override: String?, environment: [String: String], homeDirectory: URL) -> URL {
        resolve(override: override, environment: environment, homeDirectory: homeDirectory).url
    }

    public static func settingsURL(in configDirectory: URL) -> URL {
        configDirectory.appendingPathComponent("settings.json", isDirectory: false)
    }

    /// "settings.json.agent-notch-backup-yyyyMMdd-HHmmss"
    public static func backupFileName(for fileName: String, date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "\(fileName).agent-notch-backup-\(formatter.string(from: date))"
    }

    static func expand(_ path: String, home: URL) -> URL {
        if path == "~" { return home }
        if path.hasPrefix("~/") {
            return home.appendingPathComponent(String(path.dropFirst(2)), isDirectory: true)
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}
