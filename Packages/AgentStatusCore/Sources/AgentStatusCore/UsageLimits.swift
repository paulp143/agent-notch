import Foundation

/// The two Claude Code usage windows Agent Notch shows.
public enum UsageLimitKind: String, CaseIterable, Sendable {
    case fiveHour
    case sevenDay
}

/// One usage window: used share (0...100) and the time it resets.
public struct UsageLimitWindow: Equatable, Sendable {
    public let usedPercentage: Double
    public let resetsAt: Date

    /// Clamps the percentage to 0...100.
    public init(usedPercentage: Double, resetsAt: Date) {
        self.usedPercentage = min(100, max(0, usedPercentage))
        self.resetsAt = resetsAt
    }

    public func isExpired(at now: Date) -> Bool { now >= resetsAt }

    /// Rounded down, so 79.9 % never shows as 80 %.
    public var displayPercent: Int { Int(usedPercentage.rounded(.down)) }
}

/// Both windows; either may be missing (API key users, before the first response, after a reset).
public struct UsageLimits: Equatable, Sendable {
    public var fiveHour: UsageLimitWindow?
    public var sevenDay: UsageLimitWindow?

    public static let empty = UsageLimits()

    public init(fiveHour: UsageLimitWindow? = nil, sevenDay: UsageLimitWindow? = nil) {
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
    }

    public var isEmpty: Bool { fiveHour == nil && sevenDay == nil }

    public func window(_ kind: UsageLimitKind) -> UsageLimitWindow? {
        switch kind {
        case .fiveHour: return fiveHour
        case .sevenDay: return sevenDay
        }
    }

    /// The window the closed notch shows, or nil. never: nil. atWarning: the highest window at or above
    /// its threshold. whenIdle: the highest window (ContentView decides when the closed notch shows it). On a tie the 5-hour window wins.
    public func closedIndicator(mode: ClosedNotchUsageMode, thresholds: UsageLimitThresholds) -> UsageLimitIndicator? {
        let candidates: [UsageLimitIndicator] = UsageLimitKind.allCases.compactMap { kind in
            guard let window = window(kind) else { return nil }
            let level = UsageLimitLevel.level(usedPercentage: window.usedPercentage,
                                              threshold: thresholds.threshold(for: kind))
            return UsageLimitIndicator(kind: kind, window: window, level: level)
        }
        let pool: [UsageLimitIndicator]
        switch mode {
        case .never: return nil
        case .atWarning: pool = candidates.filter { $0.level != .normal }
        case .whenIdle: pool = candidates
        }
        return pool.reduce(nil as UsageLimitIndicator?) { best, next in
            guard let best else { return next }
            return next.window.usedPercentage > best.window.usedPercentage ? next : best
        }
    }
}

/// Keeps the latest account-wide usage. Values are global, not per session.
public struct UsageLimitsStore: Equatable, Sendable {
    /// Reset times closer than this belong to the same window.
    public static let sameWindowTolerance: TimeInterval = 3600

    public private(set) var limits: UsageLimits = .empty

    public init() {}

    /// Merges an update. Returns true when the stored limits changed.
    @discardableResult
    public mutating func apply(_ update: UsageLimits, at now: Date) -> Bool {
        let next = UsageLimits(
            fiveHour: Self.merge(limits.fiveHour, update.fiveHour, now: now),
            sevenDay: Self.merge(limits.sevenDay, update.sevenDay, now: now)
        )
        guard next != limits else { return false }
        limits = next
        return true
    }

    /// Drops windows whose reset time has passed. Returns true when something was removed.
    @discardableResult
    public mutating func expire(at now: Date) -> Bool {
        var next = limits
        if next.fiveHour?.isExpired(at: now) == true { next.fiveHour = nil }
        if next.sevenDay?.isExpired(at: now) == true { next.sevenDay = nil }
        guard next != limits else { return false }
        limits = next
        return true
    }

    public mutating func removeAll() {
        limits = .empty
    }

    /// A later window replaces, an earlier one (stale session) is ignored, the same window keeps the maximum.
    /// A missing incoming window never clears the current one.
    static func merge(_ current: UsageLimitWindow?, _ incoming: UsageLimitWindow?, now: Date) -> UsageLimitWindow? {
        let current = current.flatMap { $0.isExpired(at: now) ? nil : $0 }
        guard let incoming, !incoming.isExpired(at: now) else { return current }
        guard let current else { return incoming }
        let delta = incoming.resetsAt.timeIntervalSince(current.resetsAt)
        if delta > sameWindowTolerance { return incoming }
        if delta < -sameWindowTolerance { return current }
        // Within the same window the later reset time wins, so an older report cannot move it back.
        return UsageLimitWindow(usedPercentage: max(current.usedPercentage, incoming.usedPercentage),
                                resetsAt: max(current.resetsAt, incoming.resetsAt))
    }
}

/// What the closed notch shows. Stored in Defaults by raw value.
/// whenIdle: below the threshold only while no music plays and no session works.
public enum ClosedNotchUsageMode: String, CaseIterable, Sendable {
    case never
    case atWarning
    case whenIdle
}

/// Warning thresholds in percent, one per window.
public struct UsageLimitThresholds: Equatable, Sendable {
    public static let range: ClosedRange<Int> = 50...100
    public static let step = 5
    public static let defaultValue = 80

    public let fiveHour: Int
    public let sevenDay: Int

    public init(fiveHour: Double, sevenDay: Double) {
        self.fiveHour = Self.clamped(fiveHour)
        self.sevenDay = Self.clamped(sevenDay)
    }

    /// Snaps to the step and clamps to the range. Non-finite values become the default.
    public static func clamped(_ value: Double) -> Int {
        guard value.isFinite else { return defaultValue }
        let bounded = min(Double(range.upperBound), max(Double(range.lowerBound), value))
        let snapped = Int((bounded / Double(step)).rounded()) * step
        return min(range.upperBound, max(range.lowerBound, snapped))
    }

    public func threshold(for kind: UsageLimitKind) -> Int {
        switch kind {
        case .fiveHour: return fiveHour
        case .sevenDay: return sevenDay
        }
    }
}

public enum UsageLimitLevel: Equatable, Sendable {
    case normal
    case warning
    case exhausted

    /// 100 % or more: exhausted. At or above the threshold: warning. Otherwise normal.
    public static func level(usedPercentage: Double, threshold: Int) -> UsageLimitLevel {
        if usedPercentage >= 100 { return .exhausted }
        if usedPercentage >= Double(threshold) { return .warning }
        return .normal
    }
}

public struct UsageLimitIndicator: Equatable, Sendable {
    public let kind: UsageLimitKind
    public let window: UsageLimitWindow
    public let level: UsageLimitLevel

    /// At or above the threshold: the closed notch shows it before music.
    public var isAlert: Bool { level != .normal }
}
