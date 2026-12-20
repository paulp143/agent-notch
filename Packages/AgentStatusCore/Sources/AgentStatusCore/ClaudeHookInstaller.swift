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

    public var statusLineCommand: String { ClaudeSettingsHooks.command(forScriptPath: paths.statusLineScriptURL.path) }

    /// Key in the original file: the resolved settings.json path.
    var settingsKey: String { settingsURL.resolvingSymlinksInPath().path }

    func loadStoredOriginal() -> StatusLineOriginal? {
        StatusLineOriginalFile.decode(try? Data(contentsOf: paths.statusLineOriginalURL))[settingsKey]
    }

    /// nil removes the entry; an empty map deletes the file. Written atomically, 0600. The map doubles as the install registry:
    /// each key is a settings.json that uses the shared scripts (#29).
    func saveStoredOriginal(_ original: StatusLineOriginal?) throws {
        let fm = FileManager.default
        var originals = StatusLineOriginalFile.decode(try? Data(contentsOf: paths.statusLineOriginalURL))
        originals[settingsKey] = original
        if originals.isEmpty {
            if fm.fileExists(atPath: paths.statusLineOriginalURL.path) {
                try fm.removeItem(at: paths.statusLineOriginalURL)
            }
            return
        }
        try StatusLineOriginalFile.encode(originals).write(to: paths.statusLineOriginalURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: paths.statusLineOriginalURL.path)
    }

    public func status() -> HookInstallStatus {
        do {
            let target = settingsURL.resolvingSymlinksInPath()
            var data: Data?
            if FileManager.default.fileExists(atPath: target.path) { data = try Data(contentsOf: target) }
            let root = try ClaudeSettingsHooks.parse(data)
            let hooks = ClaudeSettingsHooks.status(of: root, commands: hookCommands)
            let statusLine = ClaudeSettingsStatusLine.status(of: root, command: statusLineCommand, original: loadStoredOriginal())
            return ClaudeSettingsStatusLine.combined(hooks: hooks, statusLine: statusLine)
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
            try writeScript(StatusLineScript.contents(socketPath: socketPath, foreignCommand: loadStoredOriginal()?.foreignCommand),
                            to: paths.statusLineScriptURL)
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
        try requireReadableOriginalFile()
        try ensureHookScript()
        let commands = hookCommands
        let statusLineCommand = self.statusLineCommand
        let socketPath = paths.socketURL.path
        let stored = loadStoredOriginal()
        return try rewriteSettings(now: now) { root in
            // Everything that can fail runs first (the hooks merge throws on an invalid settings.json).
            // The side effects come last, so a failed install leaves the saved original and the script untouched.
            let original = ClaudeSettingsStatusLine.originalForInstall(root: root, stored: stored)
            let hooked = try ClaudeSettingsHooks.installing(into: root, commands: commands)
            let updated = ClaudeSettingsStatusLine.installing(into: hooked, command: statusLineCommand, original: original)
            try saveStoredOriginal(original)
            try writeScript(StatusLineScript.contents(socketPath: socketPath, foreignCommand: original.foreignCommand),
                            to: paths.statusLineScriptURL)
            return updated
        }
    }

    /// A present but unreadable statusline-original.json is neither overwritten nor ignored: that could lose
    /// the user's original statusLine. Nothing is changed until the file is fixed or moved aside.
    func requireReadableOriginalFile() throws {
        let url = paths.statusLineOriginalURL
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard let data = try? Data(contentsOf: url), StatusLineOriginalFile.isValid(data) else {
            throw HookInstallerError.io("\(url.lastPathComponent) is unreadable. Nothing was changed; move the file aside to continue.")
        }
    }

    /// True when root has an own hook handler or our statusLine entry.
    static func referencesAgentNotch(_ root: [String: Any]) -> Bool {
        if ClaudeSettingsStatusLine.isOwn(root[ClaudeSettingsStatusLine.key]) { return true }
        guard let hooks = root["hooks"] as? [String: Any] else { return false }
        return hooks.values.contains { ClaudeSettingsHooks.handlers(in: $0).contains(where: ClaudeSettingsHooks.isOwnHandler) }
    }

    /// Resolved settings.json paths of other installations (keys of statusline-original.json) that still use the shared scripts.
    /// Missing file: no. Unreadable or invalid JSON: yes (fail safe, the scripts stay). Sorted.
    public func otherInstallations() -> [String] {
        let registry = StatusLineOriginalFile.decode(try? Data(contentsOf: paths.statusLineOriginalURL))
        return registry.keys
            .filter { $0 != settingsKey && Self.stillUsesSharedFiles(at: URL(fileURLWithPath: $0)) }
            .sorted()
    }

    private static func stillUsesSharedFiles(at settings: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: settings.path) else { return false }
        guard let data = try? Data(contentsOf: settings), let root = try? ClaudeSettingsHooks.parse(data) else { return true }
        return referencesAgentNotch(root)
    }

    /// Removes only Agent Notch entries (hooks and statusLine, restoring the original). The shared scripts, the saved
    /// originals and the usage snapshot are deleted only when no other config directory still uses them (#29).
    @discardableResult
    public func uninstall(now: Date = Date()) throws -> URL? {
        try requireReadableOriginalFile()
        let stored = loadStoredOriginal()
        let backup = try rewriteSettings(now: now) { root in
            let unhooked = try ClaudeSettingsHooks.uninstalling(from: root)
            return ClaudeSettingsStatusLine.uninstalling(from: unhooked, original: stored)
        }
        try? saveStoredOriginal(nil)
        let others = otherInstallations()
        let fm = FileManager.default
        if let remaining = others.first {
            let original = StatusLineOriginalFile.decode(try? Data(contentsOf: paths.statusLineOriginalURL))[remaining]
            try? writeScript(StatusLineScript.contents(socketPath: paths.socketURL.path, foreignCommand: original?.foreignCommand),
                             to: paths.statusLineScriptURL)
            return backup
        }
        try? fm.removeItem(at: paths.hookScriptURL)
        try? fm.removeItem(at: paths.permissionHookScriptURL)
        try? fm.removeItem(at: paths.statusLineScriptURL)
        try? fm.removeItem(at: paths.statusLineOriginalURL)
        try? fm.removeItem(at: paths.usageLimitsURL)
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
