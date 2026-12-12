import Foundation

/// A weekly promotional balance reported by Claude Web, separate from cloud-session and prepaid credits.
public struct ClaudeDuetCreditSnapshot: Decodable, Equatable, Sendable {
    public static let detailTitle = "Claude Duet credit"
    private static let detailRowID = "claude-duet-credit"

    public let limitDollars: Double
    public let remainingDollars: Double
    public let resetsAt: Date
    public let endsAt: Date

    var deadline: Date {
        min(self.resetsAt, self.endsAt)
    }

    private enum CodingKeys: String, CodingKey {
        case limitDollars = "limit_dollars"
        case remainingDollars = "remaining_dollars"
        case resetsAt = "resets_at"
        case endsAt = "ends_at"
        case started
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let limit = try container.decode(Double.self, forKey: .limitDollars)
        let remaining = try container.decode(Double.self, forKey: .remainingDollars)
        let reset = try container.decode(String.self, forKey: .resetsAt)
        let end = try container.decode(String.self, forKey: .endsAt)
        let started = try container.decode(Bool.self, forKey: .started)
        guard started, limit.isFinite, limit > 0, remaining.isFinite, (0...limit).contains(remaining),
              let resetsAt = ISO8601DateParser.parse(reset), let endsAt = ISO8601DateParser.parse(end)
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .limitDollars,
                in: container,
                debugDescription: "Invalid or inactive Claude Duet credit")
        }
        self.limitDollars = limit
        self.remainingDollars = remaining
        self.resetsAt = resetsAt
        self.endsAt = endsAt
    }

    static func parse(_ value: Any?) -> Self? {
        guard let object = value as? [String: Any],
              JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object)
        else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func detailSection(now: Date) -> ProviderDetailSection? {
        let deadline = self.deadline
        guard deadline > now else { return nil }
        let remaining = UsageFormatter.currencyString(self.remainingDollars, currencyCode: "USD")
        let limit = UsageFormatter.currencyString(self.limitDollars, currencyCode: "USD")
        let timing = self.resetsAt < self.endsAt ? "Resets" : "Expires"
        return .makeSection(title: Self.detailTitle, rows: [
            .makeRow(
                id: Self.detailRowID,
                label: Self.detailTitle,
                value: "\(remaining) of \(limit) remaining",
                secondaryValue: "\(timing) \(deadline.ISO8601Format())",
                progress: .makeProgress(used: self.limitDollars - self.remainingDollars, total: self.limitDollars),
                usageValue: self.remainingDollars),
        ])
    }

    /// The generic detail row stores the deadline as an absolute timestamp for CLI output and caches.
    public static func detailTiming(in row: ProviderDetailSection.Row) -> (deadline: Date, expires: Bool)? {
        guard row.id == self.detailRowID,
              let parts = row.secondaryValue?.split(separator: " ", maxSplits: 1), parts.count == 2,
              parts[0] == "Resets" || parts[0] == "Expires",
              let deadline = ISO8601DateParser.parse(String(parts[1]))
        else { return nil }
        return (deadline, parts[0] == "Expires")
    }
}
