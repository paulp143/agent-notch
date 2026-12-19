import XCTest
@testable import AgentStatusCore

final class ClaudeSettingsHooksTests: XCTestCase {
    let cmd = ClaudeSettingsHooks.command(forScriptPath: "/Users/t/Library/Application Support/AgentNotch/agent-notch-hook.sh")

    var foreign: [String: Any] {
        [
            "model": "opus",
            "permissions": ["allow": ["Bash(ls:*)"]],
            "hooks": [
                "PreToolUse": [
                    ["matcher": "Bash", "hooks": [["type": "command", "command": "/usr/local/bin/guard.sh"]]],
                    ["matcher": "Edit", "hooks": [["type": "command", "command": "prettier --write"]]],
                ],
            ],
        ]
    }

    func ownGroupCount(_ root: [String: Any], _ event: HookEventKind) -> Int {
        let groups = (root["hooks"] as? [String: Any])?[event.rawValue] as? [Any] ?? []
        return groups.filter { group in
            let handlers = (group as? [String: Any])?["hooks"] as? [Any] ?? []
            return handlers.contains { ClaudeSettingsHooks.isOwnHandler($0) }
        }.count
    }

    func testInstallKeepsForeign() throws {
        let root = try ClaudeSettingsHooks.installing(into: foreign, command: cmd)
        XCTAssertEqual(root["model"] as? String, "opus")
        XCTAssertNotNil(root["permissions"])
        let pre = (root["hooks"] as? [String: Any])?["PreToolUse"] as? [Any]
        XCTAssertEqual(pre?.count, 3)
        for event in HookEventKind.allCases {
            let groups = (root["hooks"] as? [String: Any])?[event.rawValue] as? [Any]
            XCTAssertEqual(ownGroupCount(root, event), 1, event.rawValue)
            let handler = ((groups?.last as? [String: Any])?["hooks"] as? [Any])?.first as? [String: Any]
            XCTAssertEqual(handler?["timeout"] as? Int, 5)
        }
        let first = (pre?[0] as? [String: Any])?["matcher"] as? String
        XCTAssertEqual(first, "Bash")
    }

    func testInstallThenUninstallRestoresOriginal() throws {
        let installed = try ClaudeSettingsHooks.installing(into: foreign, command: cmd)
        XCTAssertTrue(ClaudeSettingsHooks.isEqual(try ClaudeSettingsHooks.uninstalling(from: installed), foreign))
        let minimal: [String: Any] = ["model": "opus"]
        let minimalInstalled = try ClaudeSettingsHooks.installing(into: minimal, command: cmd)
        XCTAssertTrue(ClaudeSettingsHooks.isEqual(try ClaudeSettingsHooks.uninstalling(from: minimalInstalled), minimal))
    }

    func testInstallTwiceIsIdempotent() throws {
        let once = try ClaudeSettingsHooks.installing(into: foreign, command: cmd)
        let twice = try ClaudeSettingsHooks.installing(into: once, command: cmd)
        for event in HookEventKind.allCases {
            XCTAssertEqual(ownGroupCount(twice, event), 1, event.rawValue)
        }
    }

    func testMixedGroupKeepsForeignHandler() throws {
        let foreignHandler: [String: Any] = ["type": "command", "command": "/usr/bin/foreign.sh"]
        let ownHandler: [String: Any] = ["type": "command", "command": cmd, "timeout": 5]
        let root: [String: Any] = ["hooks": ["Stop": [["hooks": [foreignHandler, ownHandler]]]]]
        let result = try ClaudeSettingsHooks.uninstalling(from: root)
        let groups = (result["hooks"] as? [String: Any])?["Stop"] as? [Any]
        XCTAssertEqual(groups?.count, 1)
        let handlers = (groups?.first as? [String: Any])?["hooks"] as? [Any]
        XCTAssertEqual(handlers?.count, 1)
        XCTAssertEqual((handlers?.first as? [String: Any])?["command"] as? String, "/usr/bin/foreign.sh")
    }

    func testHooksNotAnObjectThrows() {
        XCTAssertThrowsError(try ClaudeSettingsHooks.installing(into: ["hooks": "x"], command: cmd)) { error in
            XCTAssertEqual(error as? ClaudeSettingsError, .hooksNotAnObject)
        }
    }

    func testEventNotAnArrayThrows() {
        XCTAssertThrowsError(try ClaudeSettingsHooks.installing(into: ["hooks": ["Stop": "x"]], command: cmd)) { error in
            XCTAssertEqual(error as? ClaudeSettingsError, .eventNotAnArray("Stop"))
        }
    }

    func testStatus() throws {
        XCTAssertEqual(ClaudeSettingsHooks.status(of: [:], command: cmd), .notInstalled)
        let installed = try ClaudeSettingsHooks.installing(into: [:], command: cmd)
        XCTAssertEqual(ClaudeSettingsHooks.status(of: installed, command: cmd), .installed)
        let oldCmd = ClaudeSettingsHooks.command(forScriptPath: "/old/agent-notch-hook.sh")
        let oldInstalled = try ClaudeSettingsHooks.installing(into: [:], command: oldCmd)
        XCTAssertEqual(ClaudeSettingsHooks.status(of: oldInstalled, command: cmd), .outdated)
        let partial = try ClaudeSettingsHooks.installing(into: [:], command: cmd, events: [.stop])
        XCTAssertEqual(ClaudeSettingsHooks.status(of: partial, command: cmd), .outdated)
    }

    func testParse() throws {
        XCTAssertEqual(try ClaudeSettingsHooks.parse(nil).count, 0)
        XCTAssertEqual(try ClaudeSettingsHooks.parse(Data("  \n".utf8)).count, 0)
        XCTAssertThrowsError(try ClaudeSettingsHooks.parse(Data("{".utf8))) { error in
            XCTAssertEqual(error as? ClaudeSettingsError, .invalidJSON)
        }
        XCTAssertThrowsError(try ClaudeSettingsHooks.parse(Data("[1]".utf8))) { error in
            XCTAssertEqual(error as? ClaudeSettingsError, .notAJSONObject)
        }
    }

    func testSerializeRoundTrip() throws {
        let data = try ClaudeSettingsHooks.serialize(foreign)
        XCTAssertTrue(ClaudeSettingsHooks.isEqual(try ClaudeSettingsHooks.parse(data), foreign))
        XCTAssertEqual(data.last, 0x0A)
        XCTAssertNil(String(data: data, encoding: .utf8)?.range(of: "\\/"))
    }

    func testForeignCommandMentioningMarkerIsKept() throws {
        let foreignHandler: [String: Any] = ["type": "command", "command": "/usr/local/bin/wrap agent-notch-hook.sh --log"]
        let quotedOther: [String: Any] = ["type": "command", "command": "'/x/not-agent-notch-hook.sh.bak'"]
        let root: [String: Any] = ["hooks": ["Stop": [["hooks": [foreignHandler, quotedOther]]]]]
        let installed = try ClaudeSettingsHooks.installing(into: root, command: cmd)
        let restored = try ClaudeSettingsHooks.uninstalling(from: installed)
        XCTAssertTrue(ClaudeSettingsHooks.isEqual(restored, root))
        XCTAssertEqual(ClaudeSettingsHooks.status(of: root, command: cmd), .notInstalled)
    }

    func testOwnHandlerRecognizedExactly() {
        XCTAssertTrue(ClaudeSettingsHooks.isOwnHandler(["type": "command", "command": cmd]))
        XCTAssertTrue(ClaudeSettingsHooks.isOwnHandler(
            ["type": "command", "command": ClaudeSettingsHooks.command(forScriptPath: "/old/it's here/agent-notch-hook.sh")]))
        XCTAssertFalse(ClaudeSettingsHooks.isOwnHandler(["type": "command", "command": "agent-notch-hook.sh"]))
        XCTAssertFalse(ClaudeSettingsHooks.isOwnHandler(["type": "command", "command": "'/a/agent-notch-hook.sh' extra"]))
        XCTAssertFalse(ClaudeSettingsHooks.isOwnHandler(["type": "http", "command": cmd]))
    }
}
