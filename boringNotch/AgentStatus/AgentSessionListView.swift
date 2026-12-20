//
//  AgentSessionListView.swift
//  boringNotch
//
//  Open-notch tab listing Claude Code sessions (#10).
//

import AgentStatusCore
import Defaults
import SwiftUI

struct AgentSessionListView: View {
    @ObservedObject var manager = AgentStatusManager.shared
    @Default(.agentUsageShowInAgentsTab) var showUsageInTab

    private var showsUsageBars: Bool { showUsageInTab && !manager.usageLimits.isEmpty }

    var body: some View {
        Group {
            if let request = manager.permissionRequests.first, let questionSet = request.questionSet {
                AgentQuestionView(request: request, questionSet: questionSet, total: manager.permissionRequests.count)
                    // New identity per request: answers, page and click guard restart for every request.
                    .id(request.id)
            } else if let request = manager.permissionRequests.first {
                AgentPermissionView(request: request, total: manager.permissionRequests.count)
                    // New identity per request: the click guard (isArmed) restarts for every request.
                    .id(request.id)
            } else if manager.sessions.isEmpty {
                VStack(spacing: 6) {
                    if showsUsageBars { UsageLimitsBars() }
                    VStack(spacing: 8) {
                        EmptyStateView(message: "No Claude Code sessions")
                        if manager.hookStatus != .installed {
                            Button {
                                SettingsWindowController.shared.showWindow(selecting: SettingsNavigation.agentsTab)
                            } label: {
                                Label("Set up hooks…", systemImage: "wrench.and.screwdriver")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityHint("Opens the Agents page in Agent Notch settings")
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                VStack(spacing: 6) {
                    if showsUsageBars { UsageLimitsBars() }
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(manager.sessions) { session in
                                AgentSessionRow(session: session)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .scrollIndicators(.never)
                }
            }
        }
        .onAppear { manager.refreshHookStatus() }
    }
}

struct AgentSessionRow: View {
    let session: AgentSession
    @ObservedObject var manager = AgentStatusManager.shared
    @Default(.agentHideCommands) var hideCommands

    private var indicator: ClosedNotchIndicator {
        switch session.state {
        case .working: return .working(count: 1)
        case .waitingForInput: return .waiting(count: 1)
        case .done: return .finished
        }
    }

    private var stateText: String {
        switch session.state {
        case .working: return "Working"
        case .waitingForInput: return "Waiting for input"
        case .done: return "Done"
        }
    }

    private var stateColor: Color {
        switch session.state {
        case .working: return .white
        case .waitingForInput: return .orange
        case .done: return .green
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            AgentStateGlyph(indicator: indicator)
                .frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.projectName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(session.displayedAction(hidingDetails: hideCommands))
                    .font(.caption)
                    .foregroundStyle(.gray)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(stateText)
                    .font(.caption)
                    .foregroundStyle(stateColor)
                Text(session.lastEventAt, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.gray)
            }
            if session.terminalBundleID != nil {
                Image(systemName: "arrow.up.forward.app")
                    .foregroundStyle(.gray)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.06)))
        .contentShape(Rectangle())
        .onTapGesture { manager.activateTerminal(for: session) }
    }
}
