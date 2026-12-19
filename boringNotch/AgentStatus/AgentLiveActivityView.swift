//
//  AgentLiveActivityView.swift
//  boringNotch
//
//  Closed-notch indicator for Claude Code sessions (#9).
//

import AgentStatusCore
import SwiftUI

struct AgentLiveActivity: View {
    @EnvironmentObject var vm: BoringViewModel
    @ObservedObject var manager = AgentStatusManager.shared

    private var count: Int {
        switch manager.closedIndicator {
        case .working(let count), .waiting(let count): return count
        case .finished, .hidden: return 0
        }
    }

    var body: some View {
        let side = max(0, vm.effectiveClosedNotchHeight - 12)
        HStack {
            AgentStateGlyph(indicator: manager.closedIndicator)
                .frame(width: side, height: side)
            Rectangle()
                .fill(.black)
                .frame(width: vm.closedNotchSize.width - 20)
            Group {
                if count > 1 {
                    Text("\(count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white)
                } else {
                    Color.clear
                }
            }
            .frame(width: side, height: side)
        }
        .frame(height: vm.effectiveClosedNotchHeight, alignment: .center)
    }
}

struct AgentStateGlyph: View {
    let indicator: ClosedNotchIndicator

    var body: some View {
        switch indicator {
        case .working:
            Image(systemName: "ellipsis")
                .foregroundStyle(.white)
                .symbolEffect(.variableColor.iterative.reversing, options: .repeating)
        case .waiting:
            Image(systemName: "exclamationmark.bubble.fill")
                .foregroundStyle(.orange)
                .symbolEffect(.pulse, options: .repeating)
        case .finished:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .hidden:
            EmptyView()
        }
    }
}

struct AgentStatusBadge: View {
    @ObservedObject var manager = AgentStatusManager.shared
    @State private var dimmed = false

    private var color: Color {
        if case .finished = manager.closedIndicator { return .green }
        return .white
    }

    private var isWorking: Bool {
        if case .working = manager.closedIndicator { return true }
        return false
    }

    var body: some View {
        if manager.showsMusicBadge {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .overlay(Circle().stroke(.black, lineWidth: 1.5))
                .opacity(isWorking && dimmed ? 0.35 : 1)
                .onAppear {
                    withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { dimmed = true }
                }
        }
    }
}
