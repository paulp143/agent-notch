import XCTest
@testable import AgentStatusCore

final class UsageLimitsFileTests: XCTestCase {
    let limits = UsageLimits(
        fiveHour: UsageLimitWindow(usedPercentage: 23.5, resetsAt: Date(timeIntervalSince1970: 1_797_759_000)),
        sevenDay: UsageLimitWindow(usedPercentage: 41.2, resetsAt: Date(timeIntervalSince1970: 1_798_200_000))
    )

    func makeDir() throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("anul-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testRoundTrip() throws {
        XCTAssertEqual(UsageLimitsFile.decode(try UsageLimitsFile.encode(limits)), limits)
        let onlyWeek = UsageLimits(sevenDay: limits.sevenDay)
        XCTAssertEqual(UsageLimitsFile.decode(try UsageLimitsFile.encode(onlyWeek)), onlyWeek)
    }

    func testBadDataIsEmpty() {
        XCTAssertTrue(UsageLimitsFile.decode(nil).isEmpty)
        XCTAssertTrue(UsageLimitsFile.decode(Data()).isEmpty)
        XCTAssertTrue(UsageLimitsFile.decode(Data("{".utf8)).isEmpty)
        XCTAssertTrue(UsageLimitsFile.decode(Data(#"{"version":2,"fiveHour":{"usedPercentage":1,"resetsAt":1797759000}}"#.utf8)).isEmpty)
        XCTAssertTrue(UsageLimitsFile.decode(Data(#"{"version":1,"fiveHour":{"usedPercentage":1,"resetsAt":0}}"#.utf8)).isEmpty)
    }

    func testSaveAndLoadWithPermissions() throws {
        let url = try makeDir().appendingPathComponent(UsageLimitsFile.fileName)
        try UsageLimitsFile.save(limits, to: url)
        XCTAssertEqual(UsageLimitsFile.load(from: url), limits)
        let mode = (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(mode, 0o600)
    }

    func testEmptyValueNeverOverwrites() throws {
        let url = try makeDir().appendingPathComponent(UsageLimitsFile.fileName)
        try UsageLimitsFile.save(limits, to: url)
        try UsageLimitsFile.save(.empty, to: url)
        XCTAssertEqual(UsageLimitsFile.load(from: url), limits)
        XCTAssertTrue(UsageLimitsFile.load(from: url.deletingLastPathComponent().appendingPathComponent("missing.json")).isEmpty)
    }

    func testPartialFileKeepsValidWindowAndClamps() {
        let data = Data(#"{"version":1,"fiveHour":{"usedPercentage":500,"resetsAt":1797759000},"sevenDay":{"usedPercentage":10,"resetsAt":4102444800}}"#.utf8)
        let decoded = UsageLimitsFile.decode(data)
        XCTAssertEqual(decoded.fiveHour?.usedPercentage, 100)
        XCTAssertNil(decoded.sevenDay)
    }

    func testSaveToMissingDirectoryThrows() throws {
        let url = try makeDir().appendingPathComponent("missing", isDirectory: true).appendingPathComponent(UsageLimitsFile.fileName)
        XCTAssertThrowsError(try UsageLimitsFile.save(limits, to: url))
    }
}
