import XCTest
@testable import AgentStatusCore

final class ClaudeHookInstallerTests: XCTestCase {
    struct Fixture {
        let root: URL
        let config: URL
        let support: URL
        var installer: ClaudeHookInstaller {
            ClaudeHookInstaller(paths: AgentPaths(supportDirectory: support), configDirectory: config)
        }
        func installer(timeout: Int) -> ClaudeHookInstaller {
            ClaudeHookInstaller(paths: AgentPaths(supportDirectory: support), configDirectory: config, permissionTimeout: timeout)
        }
        var settings: URL { config.appendingPathComponent("settings.json") }
    }

    func makeFixture(createConfig: Bool = true) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hi-\(UUID().uuidString.prefix(8))")
        let config = root.appendingPathComponent("config")
        let support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if createConfig {
            try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return Fixture(root: root, config: config, support: support)
    }

    func permissions(_ url: URL) throws -> Int? {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
    }

    func backups(in dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains(".agent-notch-backup-") }
    }

    func testInstallCreatesBackupWithSameContent() throws {
        let fx = try makeFixture()
        let original = Data("{\"model\":\"opus\"}".utf8)
        try original.write(to: fx.settings)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fx.settings.path)

        let backup = try fx.installer.install()
        let backupURL = try XCTUnwrap(backup)
        XCTAssertEqual(try Data(contentsOf: backupURL), original)
        XCTAssertEqual(try permissions(backupURL), 0o600)
        XCTAssertEqual(try permissions(fx.settings), 0o644)
        XCTAssertEqual(fx.installer.status(), .installed)
        XCTAssertEqual(try permissions(fx.installer.paths.hookScriptURL), 0o700)
        XCTAssertEqual(try permissions(fx.installer.paths.permissionHookScriptURL), 0o700)
        XCTAssertTrue(try String(contentsOf: fx.installer.paths.permissionHookScriptURL, encoding: .utf8).contains("AGENTNOTCH/2"))
        XCTAssertEqual(try permissions(fx.support), 0o700)
    }

    func testInstallWithoutSettingsCreatesFile() throws {
        let fx = try makeFixture()
        XCTAssertNil(try fx.installer.install())
        XCTAssertEqual(try permissions(fx.settings), 0o600)
        XCTAssertEqual(fx.installer.status(), .installed)
    }

    func testSymlinkTargetIsWritten() throws {
        let fx = try makeFixture()
        let realDir = fx.root.appendingPathComponent("real")
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        let real = realDir.appendingPathComponent("settings.json")
        try Data("{\"model\":\"opus\"}".utf8).write(to: real)
        try FileManager.default.createSymbolicLink(at: fx.settings, withDestinationURL: real)

        let backup = try fx.installer.install()
        XCTAssertNotNil(backup)
        let type = try FileManager.default.attributesOfItem(atPath: fx.settings.path)[.type] as? FileAttributeType
        XCTAssertEqual(type, .typeSymbolicLink)
        XCTAssertTrue(try String(contentsOf: real, encoding: .utf8).contains("agent-notch-hook.sh"))
        XCTAssertEqual(try backups(in: realDir).count, 1)
    }

    func testInvalidJSONWritesNothing() throws {
        let fx = try makeFixture()
        try Data("{".utf8).write(to: fx.settings)
        XCTAssertThrowsError(try fx.installer.install()) { error in
            XCTAssertEqual(error as? HookInstallerError, .settings(.invalidJSON))
        }
        XCTAssertEqual(try String(contentsOf: fx.settings, encoding: .utf8), "{")
        XCTAssertEqual(try backups(in: fx.config).count, 0)
    }

    func testNoChangeNoBackup() throws {
        let fx = try makeFixture()
        try Data("{\"model\":\"opus\"}".utf8).write(to: fx.settings)
        XCTAssertNotNil(try fx.installer.install())
        XCTAssertNil(try fx.installer.install())
        XCTAssertEqual(try backups(in: fx.config).count, 1)
    }

    func testUninstallRestoresAndRemovesScript() throws {
        let fx = try makeFixture()
        try Data("{\"model\":\"opus\"}".utf8).write(to: fx.settings)
        try fx.installer.install()
        try fx.installer.uninstall()
        let root = try ClaudeSettingsHooks.parse(try Data(contentsOf: fx.settings))
        XCTAssertTrue(ClaudeSettingsHooks.isEqual(root, ["model": "opus"]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fx.installer.paths.hookScriptURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fx.installer.paths.permissionHookScriptURL.path))
        XCTAssertEqual(fx.installer.status(), .notInstalled)
    }

    func testMissingConfigDirectory() throws {
        let fx = try makeFixture(createConfig: false)
        XCTAssertThrowsError(try fx.installer.install()) { error in
            XCTAssertEqual(error as? HookInstallerError, .configDirectoryMissing(fx.config.path))
        }
    }

    func testBackupNameCollision() throws {
        let fx = try makeFixture()
        try Data("{\"model\":\"opus\"}".utf8).write(to: fx.settings)
        let fixed = Date(timeIntervalSince1970: 1_700_000_000)
        try fx.installer.install(now: fixed)
        try fx.installer.uninstall(now: fixed)
        let names = try backups(in: fx.config).sorted()
        XCTAssertEqual(names.count, 2)
        let base = ClaudeConfigLocator.backupFileName(for: "settings.json", date: fixed)
        XCTAssertTrue(names.contains(base))
        XCTAssertTrue(names.contains("\(base)-2"))
    }

    func testTimeoutChangeNeedsUpdate() throws {
        let fx = try makeFixture()
        try fx.installer(timeout: 60).install()
        XCTAssertEqual(fx.installer(timeout: 120).status(), .outdated)
        try fx.installer(timeout: 120).install()
        XCTAssertEqual(fx.installer(timeout: 120).status(), .installed)
    }

    func testMigratesPhase2SettingsFile() throws {
        let fx = try makeFixture()
        let hook = fx.installer(timeout: 60).hookCommand
        let legacy = try ClaudeSettingsHooks.installing(
            into: ["model": "opus"], commands: .init(event: hook, permission: hook, permissionTimeout: 15))
        try ClaudeSettingsHooks.serialize(legacy).write(to: fx.settings)
        XCTAssertEqual(fx.installer(timeout: 60).status(), .outdated)
        try fx.installer(timeout: 60).install()
        XCTAssertEqual(fx.installer(timeout: 60).status(), .installed)
        XCTAssertEqual(try backups(in: fx.config).count, 1)
    }

    func statusLine(_ fx: Fixture) throws -> [String: Any]? {
        try ClaudeSettingsHooks.parse(try Data(contentsOf: fx.settings))["statusLine"] as? [String: Any]
    }

    func testInstallAddsStatusLine() throws {
        let fx = try makeFixture()
        try Data("{\"model\":\"opus\"}".utf8).write(to: fx.settings)
        try fx.installer.install()
        let entry = try XCTUnwrap(try statusLine(fx))
        XCTAssertEqual(entry["type"] as? String, "command")
        XCTAssertEqual(entry["command"] as? String, fx.installer.statusLineCommand)
        XCTAssertEqual(entry.count, 2)
        XCTAssertEqual(try permissions(fx.installer.paths.statusLineScriptURL), 0o700)
        XCTAssertEqual(try permissions(fx.installer.paths.statusLineOriginalURL), 0o600)
        XCTAssertEqual(fx.installer.status(), .installed)
        let script = try String(contentsOf: fx.installer.paths.statusLineScriptURL, encoding: .utf8)
        XCTAssertTrue(script.contains("\n:\n"))
    }

    func testInstallKeepsForeignStatusLine() throws {
        let fx = try makeFixture()
        try Data(#"{"model":"opus","statusLine":{"type":"command","command":"~/sl.sh","padding":2,"refreshInterval":5}}"#.utf8).write(to: fx.settings)
        try fx.installer.install()
        let entry = try XCTUnwrap(try statusLine(fx))
        XCTAssertEqual(entry["command"] as? String, fx.installer.statusLineCommand)
        XCTAssertEqual(entry["padding"] as? Int, 2)
        XCTAssertEqual(entry["refreshInterval"] as? Int, 5)
        let script = try String(contentsOf: fx.installer.paths.statusLineScriptURL, encoding: .utf8)
        XCTAssertTrue(script.contains("/bin/sh -c '~/sl.sh'"))
        XCTAssertEqual(fx.installer.loadStoredOriginal()?.foreignCommand, "~/sl.sh")
        XCTAssertEqual(fx.installer.status(), .installed)

        // Reinstall changes nothing and keeps the foreign original; the script survives ensureHookScript.
        XCTAssertNil(try fx.installer.install())
        try fx.installer.ensureHookScript()
        XCTAssertEqual(fx.installer.loadStoredOriginal()?.foreignCommand, "~/sl.sh")
        XCTAssertTrue(try String(contentsOf: fx.installer.paths.statusLineScriptURL, encoding: .utf8).contains("/bin/sh -c '~/sl.sh'"))

        try fx.installer.uninstall()
        let root = try ClaudeSettingsHooks.parse(try Data(contentsOf: fx.settings))
        let expected: [String: Any] = [
            "model": "opus",
            "statusLine": ["type": "command", "command": "~/sl.sh", "padding": 2, "refreshInterval": 5],
        ]
        XCTAssertTrue(ClaudeSettingsHooks.isEqual(root, expected))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fx.installer.paths.statusLineScriptURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fx.installer.paths.statusLineOriginalURL.path))
        XCTAssertEqual(fx.installer.status(), .notInstalled)
    }

    func testUninstallLeavesReplacedStatusLineAlone() throws {
        let fx = try makeFixture()
        try Data("{\"model\":\"opus\"}".utf8).write(to: fx.settings)
        try fx.installer.install()
        var root = try ClaudeSettingsHooks.parse(try Data(contentsOf: fx.settings))
        root["statusLine"] = ["type": "command", "command": "mine.sh"]
        try ClaudeSettingsHooks.serialize(root).write(to: fx.settings)
        try fx.installer.uninstall()
        let after = try ClaudeSettingsHooks.parse(try Data(contentsOf: fx.settings))
        let expected: [String: Any] = ["model": "opus", "statusLine": ["type": "command", "command": "mine.sh"]]
        XCTAssertTrue(ClaudeSettingsHooks.isEqual(after, expected))
    }

    func testHooksWithoutStatusLineNeedUpdate() throws {
        let fx = try makeFixture()
        let hooksOnly = try ClaudeSettingsHooks.installing(into: ["model": "opus"], commands: fx.installer.hookCommands)
        try ClaudeSettingsHooks.serialize(hooksOnly).write(to: fx.settings)
        XCTAssertEqual(fx.installer.status(), .outdated)
        try fx.installer.install()
        XCTAssertEqual(fx.installer.status(), .installed)
    }

    func testUninstallRemovesUsageSnapshot() throws {
        let fx = try makeFixture()
        try Data("{\"model\":\"opus\"}".utf8).write(to: fx.settings)
        try fx.installer.install()
        let limits = UsageLimits(fiveHour: UsageLimitWindow(usedPercentage: 10, resetsAt: Date(timeIntervalSinceNow: 3600)))
        try UsageLimitsFile.save(limits, to: fx.installer.paths.usageLimitsURL)
        try fx.installer.uninstall()
        XCTAssertFalse(FileManager.default.fileExists(atPath: fx.installer.paths.usageLimitsURL.path))
    }

    func testInvalidJSONWritesNoOriginalFile() throws {
        let fx = try makeFixture()
        try Data("{".utf8).write(to: fx.settings)
        XCTAssertThrowsError(try fx.installer.install())
        XCTAssertFalse(FileManager.default.fileExists(atPath: fx.installer.paths.statusLineOriginalURL.path))
    }

    func testInvalidHooksWritesNothing() throws {
        let fx = try makeFixture()
        let original = Data(#"{"hooks":"not-an-object","statusLine":{"type":"command","command":"~/sl.sh"}}"#.utf8)
        try original.write(to: fx.settings)
        XCTAssertThrowsError(try fx.installer.install()) { error in
            XCTAssertEqual(error as? HookInstallerError, .settings(.hooksNotAnObject))
        }
        XCTAssertEqual(try Data(contentsOf: fx.settings), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fx.installer.paths.statusLineOriginalURL.path))
    }

    func testCorruptOriginalFileBlocksInstallAndUninstall() throws {
        let fx = try makeFixture()
        let settings = Data(#"{"model":"opus","statusLine":{"type":"command","command":"~/sl.sh"}}"#.utf8)
        try settings.write(to: fx.settings)
        try fx.installer.ensureHookScript()
        try Data("{".utf8).write(to: fx.installer.paths.statusLineOriginalURL)
        XCTAssertThrowsError(try fx.installer.install())
        XCTAssertThrowsError(try fx.installer.uninstall())
        XCTAssertEqual(try Data(contentsOf: fx.settings), settings)
        XCTAssertEqual(try String(contentsOf: fx.installer.paths.statusLineOriginalURL, encoding: .utf8), "{")
    }

    func testMissingOriginalFileRemovesOwnEntryOnly() throws {
        // Pinned behavior: without the saved original, uninstall removes our entry but cannot restore a foreign one.
        // The settings.json backup still holds the user's statusLine.
        let fx = try makeFixture()
        try Data(#"{"model":"opus","statusLine":{"type":"command","command":"~/sl.sh"}}"#.utf8).write(to: fx.settings)
        try fx.installer.install()
        try FileManager.default.removeItem(at: fx.installer.paths.statusLineOriginalURL)
        try fx.installer.uninstall()
        let root = try ClaudeSettingsHooks.parse(try Data(contentsOf: fx.settings))
        let expected: [String: Any] = ["model": "opus"]
        XCTAssertTrue(ClaudeSettingsHooks.isEqual(root, expected))
    }

    func testInstallAfterUserReplacedEntryAdoptsNewOriginal() throws {
        let fx = try makeFixture()
        try Data(#"{"model":"opus"}"#.utf8).write(to: fx.settings)
        try fx.installer.install()
        var root = try ClaudeSettingsHooks.parse(try Data(contentsOf: fx.settings))
        root["statusLine"] = ["type": "command", "command": "mine.sh"]
        try ClaudeSettingsHooks.serialize(root).write(to: fx.settings)
        try fx.installer.install()
        XCTAssertEqual(try statusLine(fx)?["command"] as? String, fx.installer.statusLineCommand)
        try fx.installer.uninstall()
        let after = try ClaudeSettingsHooks.parse(try Data(contentsOf: fx.settings))
        let expected: [String: Any] = ["model": "opus", "statusLine": ["type": "command", "command": "mine.sh"]]
        XCTAssertTrue(ClaudeSettingsHooks.isEqual(after, expected))
    }

    func testUninstallInvalidJSONWritesNothing() throws {
        let fx = try makeFixture()
        try fx.installer.install()
        try Data("{".utf8).write(to: fx.settings)
        XCTAssertThrowsError(try fx.installer.uninstall()) { error in
            XCTAssertEqual(error as? HookInstallerError, .settings(.invalidJSON))
        }
        XCTAssertEqual(try String(contentsOf: fx.settings, encoding: .utf8), "{")
        XCTAssertEqual(try backups(in: fx.config).count, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fx.installer.paths.hookScriptURL.path))
    }

    func testUninstallWithoutOwnEntriesChangesNothing() throws {
        let fx = try makeFixture()
        let original = Data("{\"model\":\"opus\"}".utf8)
        try original.write(to: fx.settings)
        XCTAssertNil(try fx.installer.uninstall())
        XCTAssertEqual(try Data(contentsOf: fx.settings), original)
        XCTAssertEqual(try backups(in: fx.config).count, 0)
    }

    func testUninstallKeepsForeignHooksAndFileMode() throws {
        let fx = try makeFixture()
        let foreign = Data("{\"hooks\":{\"PreToolUse\":[{\"hooks\":[{\"type\":\"command\",\"command\":\"echo hi\"}]}]}}".utf8)
        try foreign.write(to: fx.settings)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: fx.settings.path)
        try fx.installer.install()
        try fx.installer.uninstall()
        let root = try ClaudeSettingsHooks.parse(try Data(contentsOf: fx.settings))
        let handlers = (root["hooks"] as? [String: Any]).map { $0.values.flatMap { ClaudeSettingsHooks.handlers(in: $0) } } ?? []
        XCTAssertTrue(handlers.contains { ($0 as? [String: Any])?["command"] as? String == "echo hi" })
        XCTAssertFalse(handlers.contains(where: ClaudeSettingsHooks.isOwnHandler))
        XCTAssertEqual(try permissions(fx.settings), 0o640)
    }

    func testUninstallMissingConfigDirectory() throws {
        let fx = try makeFixture(createConfig: false)
        XCTAssertThrowsError(try fx.installer.uninstall()) { error in
            XCTAssertEqual(error as? HookInstallerError, .configDirectoryMissing(fx.config.path))
        }
    }

    func makeSecondConfig(_ fx: Fixture) throws -> URL {
        let config = fx.root.appendingPathComponent("config2")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        return config
    }

    func installer(for config: URL, _ fx: Fixture) -> ClaudeHookInstaller {
        ClaudeHookInstaller(paths: fx.installer.paths, configDirectory: config)
    }

    func sharedFileURLs(_ fx: Fixture) -> [URL] {
        let paths = fx.installer.paths
        return [paths.hookScriptURL, paths.permissionHookScriptURL, paths.statusLineScriptURL]
    }

    func testUninstallKeepsScriptsWhileOtherConfigUsesThem() throws {
        let fx = try makeFixture()
        let other = installer(for: try makeSecondConfig(fx), fx)
        try fx.installer.install()
        try other.install()
        try fx.installer.uninstall()
        for url in sharedFileURLs(fx) {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), url.lastPathComponent)
        }
        XCTAssertEqual(fx.installer.status(), .notInstalled)
        XCTAssertEqual(other.status(), .installed)
        XCTAssertEqual(fx.installer.otherInstallations(), [other.settingsKey])
    }

    func testOtherInstallationsListsTwoRemainingSorted() throws {
        let fx = try makeFixture()
        let config2 = try makeSecondConfig(fx)
        let config3 = fx.root.appendingPathComponent("config3")
        try FileManager.default.createDirectory(at: config3, withIntermediateDirectories: true)
        let second = installer(for: config2, fx)
        let third = installer(for: config3, fx)
        try fx.installer.install()
        try second.install()
        try third.install()
        let others = fx.installer.otherInstallations()
        XCTAssertEqual(others, [second.settingsKey, third.settingsKey].sorted())
        XCTAssertEqual(others.count, 2)
        XCTAssertFalse(others.contains(fx.installer.settingsKey))
    }

    func testStatusLineScriptRewrittenAfterUninstallIsValidShell() throws {
        let fx = try makeFixture()
        let other = installer(for: try makeSecondConfig(fx), fx)
        try fx.installer.install()
        try other.install()
        try fx.installer.uninstall()
        let script = fx.installer.paths.statusLineScriptURL
        XCTAssertTrue(FileManager.default.fileExists(atPath: script.path))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-n", script.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    func testUninstallLastConfigRemovesSharedFiles() throws {
        let fx = try makeFixture()
        let other = installer(for: try makeSecondConfig(fx), fx)
        try fx.installer.install()
        try other.install()
        try Data("{}".utf8).write(to: fx.installer.paths.usageLimitsURL)
        try fx.installer.uninstall()
        try other.uninstall()
        let leftovers = sharedFileURLs(fx) + [fx.installer.paths.statusLineOriginalURL, fx.installer.paths.usageLimitsURL]
        for url in leftovers {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), url.lastPathComponent)
        }
    }

    func testOtherSettingsWithoutOwnEntriesDoNotKeepScripts() throws {
        let fx = try makeFixture()
        let other = installer(for: try makeSecondConfig(fx), fx)
        try fx.installer.install()
        try other.install()
        try Data("{}".utf8).write(to: other.settingsURL)
        try fx.installer.uninstall()
        for url in sharedFileURLs(fx) {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), url.lastPathComponent)
        }
    }

    func testDeletedOtherSettingsDoNotKeepScripts() throws {
        let fx = try makeFixture()
        let other = installer(for: try makeSecondConfig(fx), fx)
        try fx.installer.install()
        try other.install()
        try FileManager.default.removeItem(at: other.settingsURL)
        try fx.installer.uninstall()
        for url in sharedFileURLs(fx) {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), url.lastPathComponent)
        }
    }

    func testUnreadableOtherSettingsKeepScripts() throws {
        let fx = try makeFixture()
        let other = installer(for: try makeSecondConfig(fx), fx)
        try fx.installer.install()
        try other.install()
        try Data("{".utf8).write(to: other.settingsURL)
        try fx.installer.uninstall()
        for url in sharedFileURLs(fx) {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), url.lastPathComponent)
        }
    }

    func testUninstallRewritesStatusLineScriptForRemainingConfig() throws {
        let fx = try makeFixture()
        try Data("{\"statusLine\":{\"type\":\"command\",\"command\":\"~/a.sh\"}}".utf8).write(to: fx.settings)
        let other = installer(for: try makeSecondConfig(fx), fx)
        try fx.installer.install()
        try other.install()
        try other.uninstall()
        let script = try String(contentsOf: fx.installer.paths.statusLineScriptURL, encoding: .utf8)
        XCTAssertTrue(script.contains("/bin/sh -c '~/a.sh'"))
    }

    func testReferencesAgentNotch() throws {
        let fx = try makeFixture()
        try fx.installer.install()
        let full = try ClaudeSettingsHooks.parse(try Data(contentsOf: fx.settings))
        var hooksOnly = full
        hooksOnly.removeValue(forKey: ClaudeSettingsStatusLine.key)
        var statusLineOnly = full
        statusLineOnly.removeValue(forKey: "hooks")
        XCTAssertTrue(ClaudeHookInstaller.referencesAgentNotch(hooksOnly))
        XCTAssertTrue(ClaudeHookInstaller.referencesAgentNotch(statusLineOnly))
        XCTAssertFalse(ClaudeHookInstaller.referencesAgentNotch([:]))
        let foreign = try ClaudeSettingsHooks.parse(Data(
            "{\"hooks\":{\"Stop\":[{\"hooks\":[{\"type\":\"command\",\"command\":\"echo agent-notch-hook.sh\"}]}]}}".utf8))
        XCTAssertFalse(ClaudeHookInstaller.referencesAgentNotch(foreign))
    }
}
