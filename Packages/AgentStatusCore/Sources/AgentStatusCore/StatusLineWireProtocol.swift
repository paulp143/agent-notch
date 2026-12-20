import Foundation

public enum StatusLineWireError: Error, Equatable {
    case tooLarge
    case missingHeader
    case badMagic
    case invalidJSON
}

/// Wire format: "AGENTNOTCH-STATUS/1\n<status line JSON>\n" (one-way). Only rate_limits is read;
/// everything else in the payload (session, cwd, cost, transcript path) is never decoded.
public enum StatusLineWireProtocol {
    public static let magic = "AGENTNOTCH-STATUS/1"
    public static let maxMessageBytes = 1024 * 1024
    /// 01.01.2100; later reset times are treated as invalid.
    static let maxResetsAt: Double = 4_102_444_800

    /// Cheap header check; does not parse JSON.
    public static func isStatusLineMessage(_ data: Data) -> Bool {
        (try? header(of: data)) == magic
    }

    /// nil when rate_limits is missing or holds no valid window.
    public static func parse(_ data: Data) throws -> UsageLimits? {
        guard data.count <= maxMessageBytes else { throw StatusLineWireError.tooLarge }
        guard try header(of: data) == magic else { throw StatusLineWireError.badMagic }
        guard let newline = data.firstIndex(of: 0x0A) else { throw StatusLineWireError.missingHeader }
        let body = Data(data[data.index(after: newline)...])
        let payload: StatusLinePayload
        do {
            payload = try JSONDecoder().decode(StatusLinePayload.self, from: body)
        } catch {
            throw StatusLineWireError.invalidJSON
        }
        guard let rateLimits = payload.rateLimits else { return nil }
        let limits = UsageLimits(fiveHour: window(rateLimits.fiveHour), sevenDay: window(rateLimits.sevenDay))
        return limits.isEmpty ? nil : limits
    }

    static func header(of data: Data) throws -> String {
        guard let newline = data.firstIndex(of: 0x0A),
              data.distance(from: data.startIndex, to: newline) <= HookWireProtocol.maxHeaderBytes,
              let text = String(data: data[data.startIndex..<newline], encoding: .utf8)
        else { throw StatusLineWireError.missingHeader }
        return text.trimmingCharacters(in: .whitespaces)
    }

    static func window(_ raw: StatusLinePayload.Window?) -> UsageLimitWindow? {
        guard let raw,
              let used = raw.usedPercentage, used.isFinite,
              let resets = raw.resetsAt, resets.isFinite, resets > 0, resets < maxResetsAt
        else { return nil }
        return UsageLimitWindow(usedPercentage: used, resetsAt: Date(timeIntervalSince1970: resets))
    }
}

/// Decodes only rate_limits. Wrong types become nil instead of throwing.
struct StatusLinePayload: Decodable {
    let rateLimits: RateLimits?

    enum CodingKeys: String, CodingKey {
        case rateLimits = "rate_limits"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        rateLimits = (try? container.decodeIfPresent(RateLimits.self, forKey: .rateLimits)) ?? nil
    }

    struct RateLimits: Decodable {
        let fiveHour: Window?
        let sevenDay: Window?

        enum CodingKeys: String, CodingKey {
            case fiveHour = "five_hour"
            case sevenDay = "seven_day"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            fiveHour = (try? container.decodeIfPresent(Window.self, forKey: .fiveHour)) ?? nil
            sevenDay = (try? container.decodeIfPresent(Window.self, forKey: .sevenDay)) ?? nil
        }
    }

    struct Window: Decodable {
        let usedPercentage: Double?
        let resetsAt: Double?

        enum CodingKeys: String, CodingKey {
            case usedPercentage = "used_percentage"
            case resetsAt = "resets_at"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            usedPercentage = (try? container.decodeIfPresent(Double.self, forKey: .usedPercentage)) ?? nil
            resetsAt = (try? container.decodeIfPresent(Double.self, forKey: .resetsAt)) ?? nil
        }
    }
}
