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
    @Default(.agentStatusEnabled) var agentStatusEnabled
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
                    Text("Enable agent features")
                }
                Defaults.Toggle(key: .agentStatusShowInClosedNotch) {
                    Text("Show indicator in closed notch")
                }
                .disabled(!agentStatusEnabled)
                HStack {
                    Text("Listener")
                    Spacer()
                    Text(manager.isListening ? "Listening" : (manager.serverError ?? "Stopped"))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            } header: {
                Text("General")
            } footer: {
                Text("When off, Agent Notch stops listening and shows nothing from Claude Code. Installed hooks stay in settings.json but do nothing: they find no socket and exit at once, and Claude Code asks permissions and questions in the terminal. Use Uninstall hooks to remove them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
            .disabled(!agentStatusEnabled)

            Section {
                Defaults.Toggle(key: .agentHideCommands) { Text("Hide commands in the notch") }
            } header: { Text("Privacy") } footer: {
                Text("Shows only the tool name (for example Bash) instead of commands, file names, search patterns, web hosts and notification texts. Permission requests still show the full command, because you need to see what you allow. Turn off \"Open the notch for new requests\" while sharing your screen. Prompts are never shown or stored.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .disabled(!agentStatusEnabled)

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
            .disabled(!agentStatusEnabled)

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
                HStack { Text("Source"); Spacer(); Text(manager.resolvedConfigDirectory.source.label).foregroundStyle(.secondary) }
                if !manager.otherInstallations.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Also installed for")
                        ForEach(manager.otherInstallations, id: \.self) { path in
                            Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                }
                HStack {
                    TextField("Config directory override", text: $configOverride)
                        .onSubmit { manager.refreshHookStatus(); manager.refreshOtherInstallations() }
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
                Text("A backup of settings.json is created before every change. Existing hooks are kept. Restart running Claude Code sessions to pick up changes. Agent Notch uses the override if set, otherwise CLAUDE_CONFIG_DIR (only if set for GUI apps; a value from .zshrc is not visible to an app started from the Finder), otherwise ~/.claude. With several config directories, install hooks in each one; the shared scripts are removed only when no directory uses them anymore. Also sets up the status line that reports usage limits.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Agents")
        .onAppear { manager.refreshHookStatus(); manager.refreshOtherInstallations() }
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
            manager.refreshOtherInstallations()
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
