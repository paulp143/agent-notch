//
//  AgentStatusDefaults.swift
//  boringNotch
//
//  Settings keys for the Claude Code agent status (Phase 2, #5).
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
}
