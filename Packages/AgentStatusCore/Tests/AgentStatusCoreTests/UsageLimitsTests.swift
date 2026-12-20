import XCTest
@testable import AgentStatusCore

final class UsageLimitsTests: XCTestCase {
    /// Sun 20.12.2026 08:30 Europe/Berlin.
    let now = Date(timeIntervalSince1970: 1_797_751_800)

    func window(_ percent: Double, inHours hours: Double) -> UsageLimitWindow {
        UsageLimitWindow(usedPercentage: percent, resetsAt: now.addingTimeInterval(hours * 3600))
    }

    func testWindowClampsAndRoundsDown() {
        XCTAssertEqual(window(-5, inHours: 1).usedPercentage, 0)
        XCTAssertEqual(window(130, inHours: 1).usedPercentage, 100)
        XCTAssertEqual(window(79.9, inHours: 1).displayPercent, 79)
    }

    func testIsExpiredAtBoundary() {
        let value = window(10, inHours: 1)
        XCTAssertFalse(value.isExpired(at: now.addingTimeInterval(3599)))
        XCTAssertTrue(value.isExpired(at: now.addingTimeInterval(3600)))
    }

    func testApplyIntoEmptyStore() {
        var store = UsageLimitsStore()
        XCTAssertTrue(store.apply(UsageLimits(fiveHour: window(23.5, inHours: 2), sevenDay: window(41.2, inHours: 100)), at: now))
        XCTAssertEqual(store.limits.fiveHour?.usedPercentage, 23.5)
        XCTAssertEqual(store.limits.sevenDay?.usedPercentage, 41.2)
        XCTAssertFalse(store.apply(UsageLimits(fiveHour: window(23.5, inHours: 2)), at: now))
    }

    func testExpiredIncomingWindowIsIgnored() {
        var store = UsageLimitsStore()
        XCTAssertFalse(store.apply(UsageLimits(fiveHour: window(50, inHours: -1)), at: now))
        XCTAssertTrue(store.limits.isEmpty)
    }

    func testNewerWindowReplaces() {
        var store = UsageLimitsStore()
        store.apply(UsageLimits(fiveHour: window(90, inHours: 1)), at: now)
        store.apply(UsageLimits(fiveHour: window(5, inHours: 6)), at: now)
        XCTAssertEqual(store.limits.fiveHour?.usedPercentage, 5)
        XCTAssertEqual(store.limits.fiveHour?.resetsAt, now.addingTimeInterval(6 * 3600))
    }

    func testStaleWindowIsIgnored() {
        var store = UsageLimitsStore()
        store.apply(UsageLimits(fiveHour: window(5, inHours: 6)), at: now)
        XCTAssertFalse(store.apply(UsageLimits(fiveHour: window(90, inHours: 1)), at: now))
        XCTAssertEqual(store.limits.fiveHour?.usedPercentage, 5)
    }

    func testSameWindowKeepsMaximum() {
        var store = UsageLimitsStore()
        store.apply(UsageLimits(fiveHour: window(41, inHours: 2)), at: now)
        store.apply(UsageLimits(fiveHour: window(30, inHours: 2.1)), at: now)
        XCTAssertEqual(store.limits.fiveHour?.usedPercentage, 41)
        XCTAssertEqual(store.limits.fiveHour?.resetsAt, now.addingTimeInterval(2.1 * 3600))
        store.apply(UsageLimits(fiveHour: window(55, inHours: 2)), at: now)
        XCTAssertEqual(store.limits.fiveHour?.usedPercentage, 55)
    }

    func testMissingWindowKeepsOldValue() {
        var store = UsageLimitsStore()
        store.apply(UsageLimits(fiveHour: window(10, inHours: 2), sevenDay: window(20, inHours: 50)), at: now)
        store.apply(UsageLimits(fiveHour: window(12, inHours: 2)), at: now)
        XCTAssertEqual(store.limits.sevenDay?.usedPercentage, 20)
        XCTAssertEqual(store.limits.fiveHour?.usedPercentage, 12)
    }

    func testExpireRemovesWindows() {
        var store = UsageLimitsStore()
        store.apply(UsageLimits(fiveHour: window(10, inHours: 1), sevenDay: window(20, inHours: 50)), at: now)
        XCTAssertFalse(store.expire(at: now.addingTimeInterval(1800)))
        XCTAssertTrue(store.expire(at: now.addingTimeInterval(3600)))
        XCTAssertNil(store.limits.fiveHour)
        XCTAssertNotNil(store.limits.sevenDay)
        store.removeAll()
        XCTAssertTrue(store.limits.isEmpty)
    }

    func testThresholdsSnapAndClamp() {
        XCTAssertEqual(UsageLimitThresholds.clamped(47), 50)
        XCTAssertEqual(UsageLimitThresholds.clamped(83), 85)
        XCTAssertEqual(UsageLimitThresholds.clamped(120), 100)
        XCTAssertEqual(UsageLimitThresholds.clamped(.nan), 80)
        XCTAssertEqual(UsageLimitThresholds.clamped(1e300), 100)
        let thresholds = UsageLimitThresholds(fiveHour: 70, sevenDay: 90)
        XCTAssertEqual(thresholds.threshold(for: .fiveHour), 70)
        XCTAssertEqual(thresholds.threshold(for: .sevenDay), 90)
    }

    func testLevels() {
        XCTAssertEqual(UsageLimitLevel.level(usedPercentage: 79.9, threshold: 80), .normal)
        XCTAssertEqual(UsageLimitLevel.level(usedPercentage: 80, threshold: 80), .warning)
        XCTAssertEqual(UsageLimitLevel.level(usedPercentage: 100, threshold: 80), .exhausted)
        XCTAssertEqual(UsageLimitLevel.level(usedPercentage: 100, threshold: 100), .exhausted)
    }

    func testClosedIndicator() {
        let thresholds = UsageLimitThresholds(fiveHour: 80, sevenDay: 80)
        let low = UsageLimits(fiveHour: window(30, inHours: 2), sevenDay: window(60, inHours: 50))
        XCTAssertNil(low.closedIndicator(mode: .never, thresholds: thresholds))
        XCTAssertNil(low.closedIndicator(mode: .atWarning, thresholds: thresholds))
        XCTAssertEqual(low.closedIndicator(mode: .whenIdle, thresholds: thresholds)?.kind, .sevenDay)
        XCTAssertEqual(low.closedIndicator(mode: .whenIdle, thresholds: thresholds)?.level, .normal)

        let high = UsageLimits(fiveHour: window(85, inHours: 2), sevenDay: window(60, inHours: 50))
        XCTAssertEqual(high.closedIndicator(mode: .atWarning, thresholds: thresholds)?.kind, .fiveHour)
        XCTAssertEqual(high.closedIndicator(mode: .atWarning, thresholds: thresholds)?.level, .warning)
        XCTAssertNil(high.closedIndicator(mode: .never, thresholds: thresholds))

        // 5h at 85 % is below its threshold of 90; the week at 60 % is above its threshold of 50.
        let weekOnly = high.closedIndicator(mode: .atWarning, thresholds: UsageLimitThresholds(fiveHour: 90, sevenDay: 50))
        XCTAssertEqual(weekOnly?.kind, .sevenDay)

        let tie = UsageLimits(fiveHour: window(90, inHours: 2), sevenDay: window(90, inHours: 50))
        XCTAssertEqual(tie.closedIndicator(mode: .whenIdle, thresholds: thresholds)?.kind, .fiveHour)
        XCTAssertNil(UsageLimits.empty.closedIndicator(mode: .whenIdle, thresholds: thresholds))
    }

    func testClosedIndicatorEdgeCases() {
        let both80 = UsageLimitThresholds(fiveHour: 80, sevenDay: 80)

        // Tie at the threshold: the 5-hour window wins.
        let tie = UsageLimits(fiveHour: window(80, inHours: 2), sevenDay: window(80, inHours: 50))
        XCTAssertEqual(tie.closedIndicator(mode: .atWarning, thresholds: both80)?.kind, .fiveHour)

        // Weekly limit exhausted beats a 5-hour warning.
        let weekExhausted = UsageLimits(fiveHour: window(85, inHours: 2), sevenDay: window(100, inHours: 50))
        let pick = weekExhausted.closedIndicator(mode: .atWarning, thresholds: both80)
        XCTAssertEqual(pick?.kind, .sevenDay)
        XCTAssertEqual(pick?.level, .exhausted)

        // Per-kind thresholds: 5 h meets its threshold of 70, the week at 75 is below its threshold of 80.
        let perKind = UsageLimits(fiveHour: window(70, inHours: 2), sevenDay: window(75, inHours: 50))
        let perKindPick = perKind.closedIndicator(mode: .atWarning, thresholds: UsageLimitThresholds(fiveHour: 70, sevenDay: 80))
        XCTAssertEqual(perKindPick?.kind, .fiveHour)
        XCTAssertEqual(perKindPick?.level, .warning)

        // Only one window known.
        XCTAssertEqual(UsageLimits(sevenDay: window(60, inHours: 50)).closedIndicator(mode: .whenIdle, thresholds: both80)?.kind, .sevenDay)

        // Mode never ignores even an exhausted window.
        XCTAssertNil(UsageLimits(fiveHour: window(100, inHours: 2)).closedIndicator(mode: .never, thresholds: both80))
    }

    func testIndicatorIsAlertOnlyAtOrAboveThreshold() {
        let below = UsageLimitIndicator(kind: .fiveHour, window: window(79, inHours: 2), level: .normal)
        let above = UsageLimitIndicator(kind: .fiveHour, window: window(80, inHours: 2), level: .warning)
        XCTAssertFalse(below.isAlert)
        XCTAssertTrue(above.isAlert)
    }

    func testSameWindowToleranceBoundary() {
        var store = UsageLimitsStore()
        store.apply(UsageLimits(fiveHour: window(50, inHours: 2)), at: now)
        // Exactly one hour later is still the same window (strict comparison).
        store.apply(UsageLimits(fiveHour: window(10, inHours: 3)), at: now)
        XCTAssertEqual(store.limits.fiveHour?.usedPercentage, 50)
        XCTAssertEqual(store.limits.fiveHour?.resetsAt, now.addingTimeInterval(3 * 3600))
        // Just over one hour later is a new window and replaces.
        store.apply(UsageLimits(fiveHour: UsageLimitWindow(usedPercentage: 5, resetsAt: now.addingTimeInterval(4 * 3600 + 0.001))), at: now)
        XCTAssertEqual(store.limits.fiveHour?.usedPercentage, 5)
    }

    func testInterleavedSessionsKeepMaximumAndLaterReset() {
        var store = UsageLimitsStore()
        store.apply(UsageLimits(fiveHour: window(10, inHours: 1)), at: now)
        store.apply(UsageLimits(fiveHour: window(30, inHours: 1.6)), at: now)
        XCTAssertEqual(store.limits.fiveHour?.usedPercentage, 30)
        XCTAssertEqual(store.limits.fiveHour?.resetsAt, now.addingTimeInterval(1.6 * 3600))
        // An older report from a stale session must neither lower the percentage nor move the reset time back.
        store.apply(UsageLimits(fiveHour: window(12, inHours: 1)), at: now)
        XCTAssertEqual(store.limits.fiveHour?.usedPercentage, 30)
        XCTAssertEqual(store.limits.fiveHour?.resetsAt, now.addingTimeInterval(1.6 * 3600))
    }
}
