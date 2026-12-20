import XCTest
@testable import AgentStatusCore

final class StatusLineWireProtocolTests: XCTestCase {
    let sample = #"{"session_id":"abc","cwd":"/Users/t/p","model":{"id":"claude-opus-5-5"},"cost":{"total_cost_usd":1.2},"transcript_path":"/x.jsonl","rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1797759000},"seven_day":{"used_percentage":41.2,"resets_at":1798200000},"spend_limit":{"used_percentage":62.8,"resets_at":1799000000,"used_usd":314.12,"limit_usd":500,"period":"monthly"}}}"#

    func message(_ body: String, header: String = StatusLineWireProtocol.magic) -> Data {
        Data((header + "\n" + body + "\n").utf8)
    }

    func testDetectsStatusLineMessages() {
        XCTAssertTrue(StatusLineWireProtocol.isStatusLineMessage(message(sample)))
        XCTAssertFalse(StatusLineWireProtocol.isStatusLineMessage(message(sample, header: "AGENTNOTCH/1 -")))
        XCTAssertFalse(StatusLineWireProtocol.isStatusLineMessage(Data("no newline".utf8)))
    }

    func testParsesBothWindows() throws {
        let limits = try XCTUnwrap(try StatusLineWireProtocol.parse(message(sample)))
        XCTAssertEqual(limits.fiveHour?.usedPercentage, 23.5)
        XCTAssertEqual(limits.fiveHour?.resetsAt, Date(timeIntervalSince1970: 1_797_759_000))
        XCTAssertEqual(limits.sevenDay?.usedPercentage, 41.2)
        XCTAssertEqual(limits.sevenDay?.resetsAt, Date(timeIntervalSince1970: 1_798_200_000))
    }

    func testOnlyFiveHour() throws {
        let limits = try XCTUnwrap(try StatusLineWireProtocol.parse(message(#"{"rate_limits":{"five_hour":{"used_percentage":7,"resets_at":1797759000}}}"#)))
        XCTAssertEqual(limits.fiveHour?.usedPercentage, 7)
        XCTAssertNil(limits.sevenDay)
    }

    func testNoRateLimitsIsNil() throws {
        XCTAssertNil(try StatusLineWireProtocol.parse(message(#"{"session_id":"abc"}"#)))
        XCTAssertNil(try StatusLineWireProtocol.parse(message(#"{"rate_limits":{}}"#)))
    }

    func testInvalidWindowsAreDropped() throws {
        XCTAssertNil(try StatusLineWireProtocol.parse(message(#"{"rate_limits":{"five_hour":{"used_percentage":"23","resets_at":1797759000}}}"#)))
        XCTAssertNil(try StatusLineWireProtocol.parse(message(#"{"rate_limits":{"five_hour":{"used_percentage":23,"resets_at":0}}}"#)))
        XCTAssertNil(try StatusLineWireProtocol.parse(message(#"{"rate_limits":{"five_hour":{"used_percentage":23,"resets_at":5000000000}}}"#)))
        let mixed = try XCTUnwrap(try StatusLineWireProtocol.parse(message(#"{"rate_limits":{"five_hour":{"used_percentage":23},"seven_day":{"used_percentage":50,"resets_at":1798200000}}}"#)))
        XCTAssertNil(mixed.fiveHour)
        XCTAssertEqual(mixed.sevenDay?.usedPercentage, 50)
    }

    func testErrors() {
        XCTAssertThrowsError(try StatusLineWireProtocol.parse(message(sample, header: "AGENTNOTCH/1 -"))) { error in
            XCTAssertEqual(error as? StatusLineWireError, .badMagic)
        }
        XCTAssertThrowsError(try StatusLineWireProtocol.parse(Data("AGENTNOTCH-STATUS/1".utf8))) { error in
            XCTAssertEqual(error as? StatusLineWireError, .missingHeader)
        }
        XCTAssertThrowsError(try StatusLineWireProtocol.parse(message("not json"))) { error in
            XCTAssertEqual(error as? StatusLineWireError, .invalidJSON)
        }
        XCTAssertThrowsError(try StatusLineWireProtocol.parse(message("[1,2]"))) { error in
            XCTAssertEqual(error as? StatusLineWireError, .invalidJSON)
        }
        let big = message(#"{"pad":""# + String(repeating: "a", count: StatusLineWireProtocol.maxMessageBytes) + #""}"#)
        XCTAssertThrowsError(try StatusLineWireProtocol.parse(big)) { error in
            XCTAssertEqual(error as? StatusLineWireError, .tooLarge)
        }
    }

    func testHookParserStillRejectsStatusLineMessages() {
        XCTAssertThrowsError(try HookWireProtocol.parse(message(sample))) { error in
            XCTAssertEqual(error as? HookWireError, .badMagic)
        }
    }

    func testSizeLimitIsInclusive() throws {
        let header = StatusLineWireProtocol.magic + "\n"
        let open = #"{"p":""#
        let close = #""}"#
        // Total = header + open + padding + close + trailing newline.
        let padding = StatusLineWireProtocol.maxMessageBytes - header.utf8.count - open.utf8.count - close.utf8.count - 1
        let exact = Data((header + open + String(repeating: "a", count: padding) + close + "\n").utf8)
        XCTAssertEqual(exact.count, StatusLineWireProtocol.maxMessageBytes)
        XCTAssertNoThrow(try StatusLineWireProtocol.parse(exact))
        XCTAssertThrowsError(try StatusLineWireProtocol.parse(exact + Data("a".utf8))) { error in
            XCTAssertEqual(error as? StatusLineWireError, .tooLarge)
        }
    }

    func testHeaderLongerThanLimitIsRejected() {
        let longHeader = String(repeating: "A", count: HookWireProtocol.maxHeaderBytes + 1)
        XCTAssertThrowsError(try StatusLineWireProtocol.parse(message("{}", header: longHeader))) { error in
            XCTAssertEqual(error as? StatusLineWireError, .missingHeader)
        }
    }

    func testCarriageReturnInHeaderIsNotMagic() {
        // Pinned: only spaces are trimmed, so a CRLF line ending does not match the magic.
        XCTAssertFalse(StatusLineWireProtocol.isStatusLineMessage(message("{}", header: StatusLineWireProtocol.magic + "\r")))
    }

    func testWrongTypesAreIgnored() throws {
        XCTAssertNil(try StatusLineWireProtocol.parse(message(#"{"rate_limits":"x"}"#)))
        XCTAssertNil(try StatusLineWireProtocol.parse(message(#"{"rate_limits":{"five_hour":{"used_percentage":"50","resets_at":1797759000}}}"#)))
    }

    func testPercentageIsClampedAndMillisecondsRejected() throws {
        let high = try XCTUnwrap(try StatusLineWireProtocol.parse(message(#"{"rate_limits":{"five_hour":{"used_percentage":150,"resets_at":1797759000}}}"#)))
        XCTAssertEqual(high.fiveHour?.usedPercentage, 100)
        let low = try XCTUnwrap(try StatusLineWireProtocol.parse(message(#"{"rate_limits":{"five_hour":{"used_percentage":-5,"resets_at":1797759000}}}"#)))
        XCTAssertEqual(low.fiveHour?.usedPercentage, 0)
        XCTAssertNil(try StatusLineWireProtocol.parse(message(#"{"rate_limits":{"five_hour":{"used_percentage":10,"resets_at":1797759000000}}}"#)))
    }
}
