import Foundation

/// Last known usage limits, kept across app restarts: only percentages and reset times, nothing from a session.
public enum UsageLimitsFile {
    public static let fileName = "usage-limits.json"
    public static let version = 1
    /// 01.01.2100; later reset times are treated as invalid.
    private static let maxResetsAt: Double = 4_102_444_800

    struct Stored: Codable {
        struct Window: Codable {
            let usedPercentage: Double
            let resetsAt: Double
        }

        let version: Int
        let fiveHour: Window?
        let sevenDay: Window?
    }

    public static func encode(_ limits: UsageLimits) throws -> Data {
        func stored(_ window: UsageLimitWindow?) -> Stored.Window? {
            window.map { Stored.Window(usedPercentage: $0.usedPercentage, resetsAt: $0.resetsAt.timeIntervalSince1970) }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(Stored(version: version, fiveHour: stored(limits.fiveHour), sevenDay: stored(limits.sevenDay)))
    }

    /// Missing, empty, corrupt or invalid data is an empty value; never throws.
    public static func decode(_ data: Data?) -> UsageLimits {
        guard let data, !data.isEmpty,
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              stored.version == version
        else { return .empty }
        func window(_ raw: Stored.Window?) -> UsageLimitWindow? {
            guard let raw, raw.usedPercentage.isFinite, raw.resetsAt.isFinite,
                  raw.resetsAt > 0, raw.resetsAt < maxResetsAt
            else { return nil }
            return UsageLimitWindow(usedPercentage: raw.usedPercentage, resetsAt: Date(timeIntervalSince1970: raw.resetsAt))
        }
        return UsageLimits(fiveHour: window(stored.fiveHour), sevenDay: window(stored.sevenDay))
    }

    /// A missing or unreadable file is an empty value.
    public static func load(from url: URL) -> UsageLimits {
        decode(try? Data(contentsOf: url))
    }

    /// Atomic write, 0600. An empty value is not written, so the last known state is never overwritten.
    public static func save(_ limits: UsageLimits, to url: URL) throws {
        guard !limits.isEmpty else { return }
        try encode(limits).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
