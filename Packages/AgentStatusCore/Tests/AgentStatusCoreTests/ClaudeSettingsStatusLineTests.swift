import XCTest
@testable import AgentStatusCore

final class ClaudeSettingsStatusLineTests: XCTestCase {
    let cmd = ClaudeSettingsHooks.command(forScriptPath: "/Users/t/Library/Application Support/AgentNotch/agent-notch-statusline.sh")
    let foreignValue: [String: Any] = ["type": "command", "command": "~/sl.sh", "padding": 2, "refreshInterval": 5]

    func testIsOwn() {
        XCTAssertTrue(ClaudeSettingsStatusLine.isOwn(["type": "command", "command": cmd]))
        XCTAssertFalse(ClaudeSettingsStatusLine.isOwn(["type": "command", "command": "echo agent-notch-statusline.sh"]))
        XCTAssertFalse(ClaudeSettingsStatusLine.isOwn(foreignValue))
        XCTAssertFalse(ClaudeSettingsStatusLine.isOwn("text"))
        XCTAssertFalse(ClaudeSettingsStatusLine.isOwn(nil))
    }

    func testEntryCopiesOptionalKeys() {
        let entry = ClaudeSettingsStatusLine.entry(command: cmd, original: StatusLineOriginal(value: foreignValue))
        XCTAssertEqual(entry["type"] as? String, "command")
        XCTAssertEqual(entry["command"] as? String, cmd)
        XCTAssertEqual(entry["padding"] as? Int, 2)
        XCTAssertEqual(entry["refreshInterval"] as? Int, 5)
        XCTAssertEqual(ClaudeSettingsStatusLine.entry(command: cmd, original: .absent).count, 2)
    }

    func testOriginalForInstall() {
        XCTAssertNil(ClaudeSettingsStatusLine.originalForInstall(root: ["model": "opus"], stored: nil).value)
        let own: [String: Any] = ["statusLine": ["type": "command", "command": cmd]]
        let stored = StatusLineOriginal(value: foreignValue)
        XCTAssertTrue(ClaudeSettingsStatusLine.originalForInstall(root: own, stored: stored).isEqual(to: stored))
        XCTAssertNil(ClaudeSettingsStatusLine.originalForInstall(root: own, stored: nil).value)
        let foreignRoot: [String: Any] = ["statusLine": foreignValue]
        XCTAssertTrue(ClaudeSettingsStatusLine.originalForInstall(root: foreignRoot, stored: nil).isEqual(to: stored))
    }

    func testInstallAndUninstallRestoreForeign() {
        let root: [String: Any] = ["model": "opus", "statusLine": foreignValue]
        let original = ClaudeSettingsStatusLine.originalForInstall(root: root, stored: nil)
        let installed = ClaudeSettingsStatusLine.installing(into: root, command: cmd, original: original)
        XCTAssertEqual(installed["model"] as? String, "opus")
        XCTAssertTrue(ClaudeSettingsStatusLine.isOwn(installed["statusLine"]))
        let restored = ClaudeSettingsStatusLine.uninstalling(from: installed, original: original)
        XCTAssertTrue(ClaudeSettingsHooks.isEqual(restored, root))
    }

    func testUninstallRemovesKeyWithoutOriginal() {
        let root: [String: Any] = ["model": "opus"]
        let installed = ClaudeSettingsStatusLine.installing(into: root, command: cmd, original: .absent)
        XCTAssertTrue(ClaudeSettingsHooks.isEqual(ClaudeSettingsStatusLine.uninstalling(from: installed, original: .absent), root))
        XCTAssertTrue(ClaudeSettingsHooks.isEqual(ClaudeSettingsStatusLine.uninstalling(from: installed, original: nil), root))
    }

    func testUninstallLeavesForeignValueAlone() {
        let root: [String: Any] = ["statusLine": foreignValue]
        XCTAssertTrue(ClaudeSettingsHooks.isEqual(ClaudeSettingsStatusLine.uninstalling(from: root, original: .absent), root))
    }

    func testStatus() {
        XCTAssertEqual(ClaudeSettingsStatusLine.status(of: ["model": "opus"], command: cmd, original: nil), .notInstalled)
        XCTAssertEqual(ClaudeSettingsStatusLine.status(of: ["statusLine": foreignValue], command: cmd, original: nil), .notInstalled)
        let original = StatusLineOriginal(value: foreignValue)
        let installed = ClaudeSettingsStatusLine.installing(into: [:], command: cmd, original: original)
        XCTAssertEqual(ClaudeSettingsStatusLine.status(of: installed, command: cmd, original: original), .installed)
        XCTAssertEqual(ClaudeSettingsStatusLine.status(of: installed, command: cmd, original: .absent), .outdated)
        let otherPath = ClaudeSettingsHooks.command(forScriptPath: "/other/agent-notch-statusline.sh")
        XCTAssertEqual(ClaudeSettingsStatusLine.status(of: installed, command: otherPath, original: original), .outdated)
    }

    func testCombined() {
        XCTAssertEqual(ClaudeSettingsStatusLine.combined(hooks: .installed, statusLine: .installed), .installed)
        XCTAssertEqual(ClaudeSettingsStatusLine.combined(hooks: .notInstalled, statusLine: .notInstalled), .notInstalled)
        XCTAssertEqual(ClaudeSettingsStatusLine.combined(hooks: .installed, statusLine: .notInstalled), .outdated)
        XCTAssertEqual(ClaudeSettingsStatusLine.combined(hooks: .notInstalled, statusLine: .installed), .outdated)
        XCTAssertEqual(ClaudeSettingsStatusLine.combined(hooks: .outdated, statusLine: .installed), .outdated)
        XCTAssertEqual(ClaudeSettingsStatusLine.combined(hooks: .unreadable("x"), statusLine: .installed), .unreadable("x"))
    }

    func testOriginalFileRoundTrip() throws {
        let data = try StatusLineOriginalFile.encode([
            "/a/settings.json": .absent,
            "/b/settings.json": StatusLineOriginal(value: foreignValue),
        ])
        let decoded = StatusLineOriginalFile.decode(data)
        XCTAssertEqual(decoded.count, 2)
        XCTAssertNotNil(decoded["/a/settings.json"])
        XCTAssertNil(decoded["/a/settings.json"]?.value)
        XCTAssertTrue(decoded["/b/settings.json"]?.isEqual(to: StatusLineOriginal(value: foreignValue)) == true)
        XCTAssertTrue(StatusLineOriginalFile.decode(Data("{".utf8)).isEmpty)
        XCTAssertTrue(StatusLineOriginalFile.decode(nil).isEmpty)
    }

    func testForeignCommand() {
        XCTAssertEqual(StatusLineOriginal(value: foreignValue).foreignCommand, "~/sl.sh")
        XCTAssertNil(StatusLineOriginal(value: ["type": "static", "command": "x"]).foreignCommand)
        XCTAssertNil(StatusLineOriginal(value: ["type": "command", "command": "a\0b"]).foreignCommand)
        XCTAssertNil(StatusLineOriginal(value: ["type": "command", "command": "  "]).foreignCommand)
        XCTAssertNil(StatusLineOriginal.absent.foreignCommand)
        XCTAssertNil(StatusLineOriginal(value: NSNull()).value)
    }
}
