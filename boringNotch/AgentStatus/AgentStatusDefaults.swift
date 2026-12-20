//
//  AgentStatusDefaults.swift
//  boringNotch
//
//  Settings keys for the Claude Code agent status (Phase 2, #5).
//  Usage limits (5-hour window, weekly limit) from the Claude Code status line.
//

import Defaults
import Foundation

extension Defaults.Keys {
    static let agentStatusEnabled = Key<Bool>("agentStatusEnabled", default: true)
    static let agentStatusShowInClosedNotch = Key<Bool>("agentStatusShowInClosedNotch", default: true)
    static let agentClaudeConfigDirOverride = Key<String>("agentClaudeConfigDirOverride", default: "")
    static let agentPermissionsEnabled = Key<Bool>("agentPermissionsEnabled", default: true)
    static let agentPermissionTimeout = Key<Int>("agentPermissionTimeout", default: 60)
    static let agentPermissionAutoOpen = Key<Bool>("agentPermissionAutoOpen", default: true)
    static let agentPermissionSound = Key<Bool>("agentPermissionSound", default: false)
    static let agentQuestionsEnabled = Key<Bool>("agentQuestionsEnabled", default: true)
    static let agentUsageShowInAgentsTab = Key<Bool>("agentUsageShowInAgentsTab", default: true)
    /// Raw value of ClosedNotchUsageMode.
    static let agentUsageClosedNotchMode = Key<String>("agentUsageClosedNotchMode", default: "atWarning")
    static let agentUsageFiveHourThreshold = Key<Double>("agentUsageFiveHourThreshold", default: 80)
    static let agentUsageSevenDayThreshold = Key<Double>("agentUsageSevenDayThreshold", default: 80)
    /// Shows only tool names instead of commands, file names, patterns and hosts (#28).
    static let agentHideCommands = Key<Bool>("agentHideCommands", default: false)
}
