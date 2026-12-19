//
//  AgentStatusSettingsView.swift
//  boringNotch
//
//  Settings for Claude Code agent status and hook installation (#7).
//

import AgentStatusCore
import AppKit
import Defaults
import SwiftUI

struct AgentStatusSettings: View {
    @ObservedObject var manager = AgentStatusManager.shared
    @Default(.agentClaudeConfigDirOverride) var configOverride
    @Default(.agentPermissionTimeout) var permissionTimeout

    private var hookStatusText: String {
        switch manager.hookStatus {
        case .installed: return "Installed"
        case .notInstalled: return "Not installed"
        case .outdated: return "Needs update"
        case .unreadable(let reason): return "Error: \(reason)"
        }
    }

    var body: some View {
        Form {
            Section {
                Defaults.Toggle(key: .agentStatusEnabled) {
                    Text("Show Claude Code session status")
                }
                Defaults.Toggle(key: .agentStatusShowInClosedNotch) {
                    Text("Show indicator in closed notch")
                }
                HStack {
                    Text("Listener")
                    Spacer()
                    Text(manager.isListening ? "Listening" : (manager.serverError ?? "Stopped"))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            } header: {
                Text("General")
            }

            Section {
                Defaults.Toggle(key: .agentPermissionsEnabled) {
                    Text("Answer permission requests in the notch")
                }
                Defaults.Toggle(key: .agentQuestionsEnabled) {
                    Text("Answer Claude's questions in the notch")
                }
                Picker("Wait for an answer", selection: $permissionTimeout) {
                    ForEach(PermissionHookScript.timeoutOptions, id: \.self) { seconds in
                        Text(Self.timeoutLabel(seconds)).tag(seconds)
                    }
                }
                Defaults.Toggle(key: .agentPermissionAutoOpen) {
                    Text("Open the notch for new requests")
                }
                Defaults.Toggle(key: .agentPermissionSound) {
                    Text("Play a sound for new requests")
                }
            } header: {
                Text("Permissions")
            } footer: {
                Text("Without an answer in time, or when Agent Notch is not running, Claude Code asks in the terminal as usual. After changing the wait time, click Install hooks again and restart running Claude Code sessions. Questions (AskUserQuestion) need both switches on; long or unusual questions and plan approvals (ExitPlanMode) are always answered in the terminal. Choose a longer wait time if you need more time to answer questions.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Text("Status")
                    Spacer()
                    Text(hookStatusText).foregroundStyle(.secondary)
                }
                HStack {
                    Text("Config directory")
                    Spacer()
                    Text(manager.configDirectory.path)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                HStack {
                    TextField("Config directory override", text: $configOverride)
                        .onSubmit { manager.refreshHookStatus() }
                    Button("Choose…") { chooseConfigDirectory() }
                }
                HStack {
                    Button("Install hooks") { manager.installHooks() }
                    Button("Uninstall hooks") { manager.uninstallHooks() }
                }
                if let message = manager.lastInstallMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Claude Code hooks")
            } footer: {
                Text("A backup of settings.json is created before every change. Existing hooks are kept. Restart running Claude Code sessions to pick up changes. CLAUDE_CONFIG_DIR is only visible to Agent Notch if it is set for GUI apps; otherwise use the override.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Agents")
        .onAppear { manager.refreshHookStatus() }
    }

    private func chooseConfigDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = manager.configDirectory
        if panel.runModal() == .OK, let url = panel.url {
            configOverride = url.path
            manager.refreshHookStatus()
        }
    }

    static func timeoutLabel(_ seconds: Int) -> String {
        seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min"
    }
}
