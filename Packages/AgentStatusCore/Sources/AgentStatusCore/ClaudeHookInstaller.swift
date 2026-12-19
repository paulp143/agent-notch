import Foundation

public enum HookInstallerError: Error, Equatable {
    case configDirectoryMissing(String)
    case settings(ClaudeSettingsError)
    case io(String)
}

public struct ClaudeHookInstaller {
    public let paths: AgentPaths
    public let configDirectory: URL
    public let permissionTimeout: Int

    public init(paths: AgentPaths, configDirectory: URL,
                permissionTimeout: Int = PermissionHookScript.defaultTimeoutSeconds) {
        self.paths = paths
        self.configDirectory = configDirectory
        self.permissionTimeout = PermissionHookScript.clampedTimeout(permissionTimeout)
    }

    public var settingsURL: URL { ClaudeConfigLocator.settingsURL(in: configDirectory) }
    public var hookCommand: String { ClaudeSettingsHooks.command(forScriptPath: paths.hookScriptURL.path) }
    public var permissionHookCommand: String { ClaudeSettingsHooks.command(forScriptPath: paths.permissionHookScriptURL.path) }
    public var hookCommands: ClaudeSettingsHooks.Commands {
        ClaudeSettingsHooks.Commands(event: hookCommand, permission: permissionHookCommand, permissionTimeout: permissionTimeout)
    }

    public func status() -> HookInstallStatus {
        do {
            let target = settingsURL.resolvingSymlinksInPath()
            var data: Data?
            if FileManager.default.fileExists(atPath: target.path) { data = try Data(contentsOf: target) }
            let root = try ClaudeSettingsHooks.parse(data)
            return ClaudeSettingsHooks.status(of: root, commands: hookCommands)
        } catch {
            return .unreadable(String(describing: error))
        }
    }

    /// Creates the support directory (0700) and writes the hook script (0700) when its content changed.
    public func ensureHookScript() throws {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: paths.supportDirectory, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: paths.supportDirectory.path)
            let socketPath = paths.socketURL.path
            try writeScript(HookScript.contents(socketPath: socketPath), to: paths.hookScriptURL)
            try writeScript(PermissionHookScript.contents(socketPath: socketPath), to: paths.permissionHookScriptURL)
        } catch {
            throw HookInstallerError.io(error.localizedDescription)
        }
    }

    private func writeScript(_ text: String, to url: URL) throws {
        let contents = Data(text.utf8)
        if (try? Data(contentsOf: url)) != contents {
            try contents.write(to: url, options: .atomic)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    /// Returns the backup URL, or nil when nothing changed or settings.json did not exist.
    @discardableResult
    public func install(now: Date = Date()) throws -> URL? {
        try ensureHookScript()
        let commands = hookCommands
        return try rewriteSettings(now: now) { root in
            try ClaudeSettingsHooks.installing(into: root, commands: commands)
        }
    }

    /// Removes only Agent Notch entries, then deletes the hook scripts.
    @discardableResult
    public func uninstall(now: Date = Date()) throws -> URL? {
        let backup = try rewriteSettings(now: now) { root in
            try ClaudeSettingsHooks.uninstalling(from: root)
        }
        try? FileManager.default.removeItem(at: paths.hookScriptURL)
        try? FileManager.default.removeItem(at: paths.permissionHookScriptURL)
        return backup
    }

    private func rewriteSettings(now: Date, transform: ([String: Any]) throws -> [String: Any]) throws -> URL? {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: configDirectory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw HookInstallerError.configDirectoryMissing(configDirectory.path)
        }
        let target = settingsURL.resolvingSymlinksInPath()
        let exists = fm.fileExists(atPath: target.path)

        var original: Data?
        do {
            if exists { original = try Data(contentsOf: target) }
        } catch {
            throw HookInstallerError.io(error.localizedDescription)
        }

        let root: [String: Any]
        let updated: [String: Any]
        let data: Data
        do {
            root = try ClaudeSettingsHooks.parse(original)
            updated = try transform(root)
            if ClaudeSettingsHooks.isEqual(root, updated) { return nil }
            data = try ClaudeSettingsHooks.serialize(updated)
        } catch let error as ClaudeSettingsError {
            throw HookInstallerError.settings(error)
        } catch {
            throw HookInstallerError.io(error.localizedDescription)
        }

        var backupURL: URL?
        var permissions = 0o600
        do {
            if exists {
                if let value = try fm.attributesOfItem(atPath: target.path)[.posixPermissions] as? NSNumber {
                    permissions = value.intValue
                }
                let backup = uniqueBackupURL(for: target, now: now)
                try fm.copyItem(at: target, to: backup)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
                backupURL = backup
            }
            try data.write(to: target, options: .atomic)
            try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: target.path)
        } catch {
            throw HookInstallerError.io(error.localizedDescription)
        }
        return backupURL
    }

    private func uniqueBackupURL(for target: URL, now: Date) -> URL {
        let directory = target.deletingLastPathComponent()
        let base = ClaudeConfigLocator.backupFileName(for: target.lastPathComponent, date: now)
        var candidate = directory.appendingPathComponent(base, isDirectory: false)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(base)-\(counter)", isDirectory: false)
            counter += 1
        }
        return candidate
    }
}
