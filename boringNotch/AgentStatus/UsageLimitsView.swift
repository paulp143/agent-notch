//
//  UsageLimitsView.swift
//  boringNotch
//
//  Usage limits (5-hour window, weekly limit) in the Agents tab and the closed notch.
//

import AgentStatusCore
import Defaults
import SwiftUI

extension UsageLimitLevel {
    var color: Color {
        switch self {
        case .normal: return .white.opacity(0.85)
        case .warning: return .orange
        case .exhausted: return .red
        }
    }
}

/// One row per known window, refreshed every 30 s so reset times stay current.
struct UsageLimitsBars: View {
    @ObservedObject var manager = AgentStatusManager.shared
    @Default(.agentUsageFiveHourThreshold) var fiveHourThreshold
    @Default(.agentUsageSevenDayThreshold) var sevenDayThreshold

    var body: some View {
        let thresholds = UsageLimitThresholds(fiveHour: fiveHourThreshold, sevenDay: sevenDayThreshold)
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(spacing: 4) {
                ForEach(UsageLimitKind.allCases, id: \.self) { kind in
                    if let window = manager.usageLimits.window(kind), !window.isExpired(at: context.date) {
                        UsageLimitBarRow(kind: kind, window: window,
                                         threshold: thresholds.threshold(for: kind), now: context.date)
                    }
                }
            }
        }
    }
}

struct UsageLimitBarRow: View {
    let kind: UsageLimitKind
    let window: UsageLimitWindow
    let threshold: Int
    let now: Date

    var body: some View {
        let level = UsageLimitLevel.level(usedPercentage: window.usedPercentage, threshold: threshold)
        HStack(spacing: 8) {
            Text(UsageLimitFormatter.label(kind))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 36, alignment: .leading)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.12))
                    Capsule().fill(level.color)
                        .frame(width: geometry.size.width * window.usedPercentage / 100)
                }
            }
            .frame(height: 5)
            Text(UsageLimitFormatter.percentText(window))
                .font(.caption.monospacedDigit())
                .foregroundStyle(level.color)
                .frame(width: 36, alignment: .trailing)
            Text(UsageLimitFormatter.resetText(resetsAt: window.resetsAt, now: now))
                .font(.caption2)
                .foregroundStyle(.gray)
                .lineLimit(1)
                .frame(width: 120, alignment: .trailing)
        }
        .padding(.horizontal, 10)
    }
}

/// Closed-notch activity: gauge left (with the agent badge), percent of the shown window right.
struct UsageLimitLiveActivity: View {
    @EnvironmentObject var vm: BoringViewModel
    @ObservedObject var manager = AgentStatusManager.shared

    var body: some View {
        let side = max(0, vm.effectiveClosedNotchHeight - 12)
        let indicator = manager.usageClosedIndicator
        HStack {
            Image(systemName: "gauge.with.dots.needle.67percent")
                .foregroundStyle(indicator?.level.color ?? .white)
                .frame(width: side, height: side)
                .overlay(alignment: .bottomTrailing) { AgentStatusBadge().offset(x: 2, y: 2) }
            Rectangle()
                .fill(.black)
                .frame(width: vm.closedNotchSize.width - 20)
            Group {
                if let indicator {
                    Text(UsageLimitFormatter.percentText(indicator.window))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(indicator.level.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                } else {
                    Color.clear
                }
            }
            .frame(width: side, height: side)
        }
        .frame(height: vm.effectiveClosedNotchHeight, alignment: .center)
    }
}
