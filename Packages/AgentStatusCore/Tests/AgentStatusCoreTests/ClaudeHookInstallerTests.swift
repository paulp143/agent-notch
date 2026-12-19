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
}
