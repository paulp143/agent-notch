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
    @Default(.agentUsageClosedNotchMode) var usageClosedNotchMode
    @Default(.agentUsageFiveHourThreshold) var fiveHourThreshold
    @Default(.agentUsageSevenDayThreshold) var sevenDayThreshold

    private var currentUsageText: String {
        let parts = UsageLimitKind.allCases.compactMap { kind -> String? in
            guard let window = manager.usageLimits.window(kind) else { return nil }
            return "\(UsageLimitFormatter.label(kind)) \(UsageLimitFormatter.percentText(window))"
        }
        return parts.isEmpty ? "No data yet" : parts.joined(separator: " · ")
    }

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
                Defaults.Toggle(key: .agentUsageShowInAgentsTab) {
                    Text("Show usage limits in the Agents tab")
                }
                Picker("Closed notch", selection: $usageClosedNotchMode) {
                    ForEach(ClosedNotchUsageMode.allCases, id: \.self) { mode in
                        Text(Self.usageModeLabel(mode)).tag(mode.rawValue)
                    }
                }
                thresholdSlider("5-hour warning", value: $fiveHourThreshold)
                thresholdSlider("Weekly warning", value: $sevenDayThreshold)
                HStack {
                    Text("Current")
                    Spacer()
                    Text(currentUsageText).foregroundStyle(.secondary)
                }
            } header: {
                Text("Usage limits")
            } footer: {
                Text("Usage comes from the Claude Code status line, which Install hooks sets up. Limits are only reported for claude.ai subscriptions (Pro, Max) and appear after the first response in a session. An existing status line keeps working and is restored on uninstall. Claude Code only runs the status line in trusted folders, and not with disableAllHooks.")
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
                Text("A backup of settings.json is created before every change. Existing hooks are kept. Restart running Claude Code sessions to pick up changes. CLAUDE_CONFIG_DIR is only visible to Agent Notch if it is set for GUI apps; otherwise use the override. Also sets up the status line that reports usage limits.")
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

    private func thresholdSlider(_ title: String, value: Binding<Double>) -> some View {
        HStack {
            Slider(value: value, in: 50...100, step: 5) {
                Text(title)
            }
            Text("\(Int(value.wrappedValue))%")
                .monospacedDigit()
                .frame(width: 44, alignment: .trailing)
        }
    }

    static func usageModeLabel(_ mode: ClosedNotchUsageMode) -> String {
        switch mode {
        case .never: return "Never"
        case .atWarning: return "From warning threshold"
        case .whenIdle: return "When idle"
        }
    }
}
