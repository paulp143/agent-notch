import Foundation

/// Display texts for usage limits (English UI, 24-hour clock).
public enum UsageLimitFormatter {
    public static func label(_ kind: UsageLimitKind) -> String {
        switch kind {
        case .fiveHour: return "5h"
        case .sevenDay: return "Week"
        }
    }

    /// "23%"
    public static func percentText(_ window: UsageLimitWindow) -> String {
        "\(window.displayPercent)%"
    }

    /// <= 0 s: "resetting"; < 60 s: "resets in <1 min"; < 1 h: "resets in N min" (minutes rounded up);
    /// < 24 h: "resets in H h M min" or "resets in H h"; otherwise "resets Mon 14:30".
    public static func resetText(resetsAt: Date, now: Date, timeZone: TimeZone = .current) -> String {
        let remaining = resetsAt.timeIntervalSince(now)
        if remaining <= 0 { return "resetting" }
        if remaining < 60 { return "resets in <1 min" }
        let totalMinutes = Int((remaining / 60).rounded(.up))
        if totalMinutes < 60 { return "resets in \(totalMinutes) min" }
        if remaining < 24 * 3600 {
            let hours = totalMinutes / 60
            let minutes = totalMinutes % 60
            return minutes == 0 ? "resets in \(hours) h" : "resets in \(hours) h \(minutes) min"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEE HH:mm"
        return "resets \(formatter.string(from: resetsAt))"
    }
}
