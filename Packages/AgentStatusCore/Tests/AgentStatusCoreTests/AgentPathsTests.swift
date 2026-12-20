import XCTest
@testable import AgentStatusCore

final class AgentPathsTests: XCTestCase {
    let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)

    func testStandardPaths() {
        let paths = AgentPaths.standard(homeDirectory: home)
        XCTAssertEqual(paths.socketURL.path, "/Users/tester/Library/Application Support/AgentNotch/agent.sock")
        XCTAssertEqual(paths.hookScriptURL.lastPathComponent, "agent-notch-hook.sh")
        XCTAssertEqual(paths.permissionHookScriptURL.lastPathComponent, "agent-notch-permission-hook.sh")
        XCTAssertEqual(paths.statusLineScriptURL.lastPathComponent, "agent-notch-statusline.sh")
        XCTAssertEqual(paths.statusLineOriginalURL.lastPathComponent, "statusline-original.json")
        XCTAssertEqual(paths.usageLimitsURL.lastPathComponent, "usage-limits.json")
        XCTAssertTrue(paths.socketPathFitsSunPath)
    }

    func testSunPathLimit() {
        let fits = AgentPaths(supportDirectory: URL(fileURLWithPath: "/" + String(repeating: "a", count: 91), isDirectory: true))
        XCTAssertEqual(fits.socketURL.path.utf8.count, 103)
        XCTAssertTrue(fits.socketPathFitsSunPath)

        let tooLong = AgentPaths(supportDirectory: URL(fileURLWithPath: "/" + String(repeating: "a", count: 92), isDirectory: true))
        XCTAssertEqual(tooLong.socketURL.path.utf8.count, 104)
        XCTAssertFalse(tooLong.socketPathFitsSunPath)
    }

    func testConfigOverrideWins() {
        let url = ClaudeConfigLocator.configDirectory(override: "/tmp/cfg", environment: ["CLAUDE_CONFIG_DIR": "/env"], homeDirectory: home)
        XCTAssertEqual(url.path, "/tmp/cfg")
    }

    func testConfigEnvUsed() {
        let url = ClaudeConfigLocator.configDirectory(override: "  ", environment: ["CLAUDE_CONFIG_DIR": "/env/claude"], homeDirectory: home)
        XCTAssertEqual(url.path, "/env/claude")
    }

    func testConfigDefault() {
        let url = ClaudeConfigLocator.configDirectory(override: nil, environment: [:], homeDirectory: home)
        XCTAssertEqual(url.path, "/Users/tester/.claude")
    }

    func testTildeExpansion() {
        let dotfiles = ClaudeConfigLocator.configDirectory(override: "~/dotfiles/claude", environment: [:], homeDirectory: home)
        XCTAssertEqual(dotfiles.path, "/Users/tester/dotfiles/claude")
        let tilde = ClaudeConfigLocator.configDirectory(override: "~", environment: [:], homeDirectory: home)
        XCTAssertEqual(tilde.path, "/Users/tester")
    }

    func testEmptyEnvIgnored() {
        let url = ClaudeConfigLocator.configDirectory(override: nil, environment: ["CLAUDE_CONFIG_DIR": ""], homeDirectory: home)
        XCTAssertEqual(url.path, "/Users/tester/.claude")
    }

    func testResolveSourceOverride() {
        let resolved = ClaudeConfigLocator.resolve(override: "/tmp/cfg", environment: ["CLAUDE_CONFIG_DIR": "/env"], homeDirectory: home)
        XCTAssertEqual(resolved.url.path, "/tmp/cfg")
        XCTAssertEqual(resolved.source, .override)
    }

    func testResolveSourceEnvironment() {
        let resolved = ClaudeConfigLocator.resolve(override: nil, environment: ["CLAUDE_CONFIG_DIR": "/env/claude"], homeDirectory: home)
        XCTAssertEqual(resolved.url.path, "/env/claude")
        XCTAssertEqual(resolved.source, .environment)
    }

    func testResolveSourceStandard() {
        let resolved = ClaudeConfigLocator.resolve(override: nil, environment: [:], homeDirectory: home)
        XCTAssertEqual(resolved.url.path, "/Users/tester/.claude")
        XCTAssertEqual(resolved.source, .standard)
    }

    func testBlankOverrideFallsBackToEnvironmentSource() {
        let resolved = ClaudeConfigLocator.resolve(override: "  ", environment: ["CLAUDE_CONFIG_DIR": "/env/claude"], homeDirectory: home)
        XCTAssertEqual(resolved.url.path, "/env/claude")
        XCTAssertEqual(resolved.source, .environment)
    }

    func testSourceLabelsDistinct() {
        let labels = Set([ClaudeConfigSource.override, .environment, .standard].map(\.label))
        XCTAssertEqual(labels.count, 3)
    }

    func testBackupFileName() {
        let name = ClaudeConfigLocator.backupFileName(for: "settings.json", date: Date(timeIntervalSince1970: 0),
                                                      timeZone: TimeZone(identifier: "UTC") ?? .current)
        XCTAssertEqual(name, "settings.json.agent-notch-backup-19700101-000000")
    }

    func testRealHomeIsAbsolute() {
        let path = AgentPaths.realHomeDirectory().path
        XCTAssertTrue(path.hasPrefix("/"))
        XCTAssertFalse(path.contains("/Library/Containers/"))
    }
}
