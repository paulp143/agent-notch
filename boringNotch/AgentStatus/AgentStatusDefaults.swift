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
}
