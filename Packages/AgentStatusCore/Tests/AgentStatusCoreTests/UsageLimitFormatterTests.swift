import XCTest
@testable import AgentStatusCore

final class UsageLimitFormatterTests: XCTestCase {
    /// Sun 20.12.2026 08:30 Europe/Berlin.
    let now = Date(timeIntervalSince1970: 1_797_751_800)
    let berlin = TimeZone(identifier: "Europe/Berlin") ?? .current

    func text(_ seconds: TimeInterval) -> String {
        UsageLimitFormatter.resetText(resetsAt: now.addingTimeInterval(seconds), now: now, timeZone: berlin)
    }

    func testResetTexts() {
        XCTAssertEqual(text(0), "resetting")
        XCTAssertEqual(text(-10), "resetting")
        XCTAssertEqual(text(30), "resets in <1 min")
        XCTAssertEqual(text(61), "resets in 2 min")
        XCTAssertEqual(text(7800), "resets in 2 h 10 min")
        XCTAssertEqual(text(10800), "resets in 3 h")
        XCTAssertEqual(text(30 * 3600), "resets Mon 14:30")
    }

    func testPercentAndLabels() {
        XCTAssertEqual(UsageLimitFormatter.percentText(UsageLimitWindow(usedPercentage: 23.5, resetsAt: now)), "23%")
        XCTAssertEqual(UsageLimitFormatter.label(.fiveHour), "5h")
        XCTAssertEqual(UsageLimitFormatter.label(.sevenDay), "Week")
    }
}
