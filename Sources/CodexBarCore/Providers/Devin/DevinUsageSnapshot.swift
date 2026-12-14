import CoreFoundation
import Foundation

public enum DevinUsageError: LocalizedError, Sendable {
    case noSession
    case browserStorageUnreadable
    case missingOrganization
    case invalidCredentials
    case apiError(String)
    case parseFailed(String)

    private static let manualAuthHelp =
        "Manual auth: Settings → Providers → Devin → Auth source → Manual (app), " +
        "or cookieSource=manual in your CLI config (default ~/.config/codexbar/config.json). " +
        "Setup: https://github.com/steipete/CodexBar/blob/main/docs/devin.md#manual-auth"

    public var errorDescription: String? {
        switch self {
        case .noSession:
            "No Devin session found. Sign in to app.devin.ai in a supported Chromium browser on macOS, " +
                "then open Usage & Limits. " +
                Self.manualAuthHelp
        case .browserStorageUnreadable:
            "Could not read Chromium local storage for Devin. Reopen your browser and try again. " + Self.manualAuthHelp
        case .missingOrganization:
            "No Devin organization was found. For automatic auth, open the organization's Usage page " +
                "in your browser. " +
                "For manual auth, set Organization to the internal org-... or org_... ID from a successful quota " +
                "request's x-cog-org-id header."
        case .invalidCredentials:
            "Devin rejected the session token (invalid or expired). Sign in again or replace the token. " +
                Self.manualAuthHelp
        case let .apiError(message):
            "Devin API error: \(message)"
        case let .parseFailed(message):
            "Could not parse Devin usage: \(message)"
        }
    }
}

public struct DevinQuotaWindow: Sendable, Equatable {
    public let usedPercent: Double
    public let resetsAt: Date?

    public init(usedPercent: Double, resetsAt: Date? = nil) {
        self.usedPercent = min(100, max(0, usedPercent))
        self.resetsAt = resetsAt
    }
}

public struct DevinUsageSnapshot: Sendable, Equatable {
    public let daily: DevinQuotaWindow?
    public let weekly: DevinQuotaWindow?
    public let planName: String?
    public let organization: String?
    public let updatedAt: Date
    public let overageBalance: Double?

    public init(
        daily: DevinQuotaWindow?,
        weekly: DevinQuotaWindow?,
        planName: String?,
        organization: String?,
        updatedAt: Date,
        overageBalance: Double? = nil)
    {
        self.daily = daily
        self.weekly = weekly
        self.planName = planName
        self.organization = organization
        self.updatedAt = updatedAt
        self.overageBalance = overageBalance
    }

    public func toUsageSnapshot() -> UsageSnapshot {
        func window(_ quota: DevinQuotaWindow?, days: Int, label: String) -> RateWindow? {
            quota.map {
                RateWindow(
                    usedPercent: $0.usedPercent,
                    windowMinutes: days * 24 * 60,
                    resetsAt: $0.resetsAt,
                    resetDescription: label)
            }
        }
        let identity = ProviderIdentitySnapshot(
            providerID: .devin,
            accountEmail: nil,
            accountOrganization: self.organization,
            loginMethod: self.planName)
        let providerCost: ProviderCostSnapshot? = self.overageBalance.map {
            ProviderCostSnapshot(
                used: $0,
                limit: 0,
                currencyCode: "USD",
                period: "Extra usage balance",
                updatedAt: self.updatedAt)
        }
        return UsageSnapshot(
            primary: window(self.daily, days: 1, label: "Daily"),
            secondary: window(self.weekly, days: 7, label: "Weekly"),
            providerCost: providerCost,
            updatedAt: self.updatedAt,
            identity: identity)
    }
}

public enum DevinUsageParser {
    public static func parse(_ data: Data, organization: String?, now: Date = Date()) throws -> DevinUsageSnapshot {
        let object = try JSONSerialization.jsonObject(with: data)
        return try self.parse(object, organization: organization, now: now)
    }

    public static func parse(_ object: Any, organization: String?, now: Date = Date()) throws -> DevinUsageSnapshot {
        let dictionary = object as? [String: Any]
        let hideDaily = (dictionary?["hide_daily_quota"] as? NSNumber)
            .map { CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue } ?? false
        let daily = hideDaily ? nil : self.currentQuotaWindow(
            percent: dictionary?["daily_percentage"],
            resetsAt: dictionary?["daily_reset_at"]) ?? self.findWindow(in: object, matching: self.isDailyKey)
        let weekly = self.currentQuotaWindow(
            percent: dictionary?["weekly_percentage"],
            resetsAt: dictionary?["weekly_reset_at"]) ?? self.findWindow(in: object, matching: self.isWeeklyKey)
        guard daily != nil || weekly != nil else {
            throw DevinUsageError.parseFailed("Missing Devin quota windows.")
        }

        return DevinUsageSnapshot(
            daily: daily,
            weekly: weekly,
            planName: self.findPlanName(in: object),
            organization: self.displayOrganization(from: organization),
            updatedAt: now,
            overageBalance: self.nonnegativeFiniteDouble(dictionary?["overage_balance"])
                ?? self.nonnegativeFiniteDouble(dictionary?["overage_balance_cents"]).map { $0 / 100 })
    }

    private static func nonnegativeFiniteDouble(_ value: Any?) -> Double? {
        guard let value = self.double(value), value.isFinite, value >= 0 else { return nil }
        return value
    }

    private static func currentQuotaWindow(percent: Any?, resetsAt: Any?) -> DevinQuotaWindow? {
        guard let usedPercent = self.double(percent) else { return nil }
        return DevinQuotaWindow(
            usedPercent: usedPercent < 1 ? usedPercent * 100 : usedPercent,
            resetsAt: self.date(from: resetsAt))
    }

    private static func findWindow(in object: Any, matching keyMatches: (String) -> Bool) -> DevinQuotaWindow? {
        self.firstMatch(in: object) { dictionary in
            for (key, value) in dictionary where keyMatches(key) {
                if let window = self.window(from: value) { return window }
            }
            return nil
        }
    }

    private static func firstMatch<T>(in object: Any, match: ([String: Any]) -> T?) -> T? {
        if let dictionary = object as? [String: Any] {
            if let result = match(dictionary) { return result }
            for value in dictionary.values {
                if let found = self.firstMatch(in: value, match: match) { return found }
            }
        } else if let array = object as? [Any] {
            for value in array {
                if let found = self.firstMatch(in: value, match: match) { return found }
            }
        }
        return nil
    }

    private static func window(from object: Any) -> DevinQuotaWindow? {
        let dictionary = object as? [String: Any]
        if let percent = self.percent(from: object) {
            return DevinQuotaWindow(usedPercent: percent, resetsAt: dictionary.flatMap(self.findResetDate))
        }
        guard let dictionary else { return nil }
        for value in dictionary.values {
            if let window = self.window(from: value) { return window }
        }
        return nil
    }

    private static func percent(from object: Any) -> Double? {
        if let number = self.double(object) {
            return number <= 1 ? number * 100 : number
        }
        guard let dictionary = object as? [String: Any] else { return nil }

        let directKeys = [
            "used_percent",
            "usedPercent",
            "usage_percent",
            "usagePercent",
            "percent_used",
            "percentUsed",
            "percent",
        ]
        if let value = self.firstDouble(in: dictionary, keys: directKeys) {
            return value <= 1 ? value * 100 : value
        }
        let remainingKeys = ["remaining_percent", "remainingPercent", "percent_remaining", "percentRemaining"]
        if let value = self.firstDouble(in: dictionary, keys: remainingKeys) {
            return 100 - (value <= 1 ? value * 100 : value)
        }

        guard let limit = self.firstDouble(in: dictionary, keys: ["limit", "quota", "total", "max", "available"]),
              limit > 0 else { return nil }
        if let used = self.firstDouble(in: dictionary, keys: ["used", "usage", "used_count", "usedCount", "consumed"]) {
            return used / limit * 100
        }
        return self.firstDouble(in: dictionary, keys: ["remaining", "left", "available"])
            .map { (limit - $0) / limit * 100 }
    }

    private static func findPlanName(in object: Any) -> String? {
        self.firstMatch(in: object) { dictionary in
            for key in ["plan_name", "planName", "plan", "tier", "subscription_tier", "subscriptionTier"] {
                if let value = dictionary[key] as? String, let cleaned = self.cleanDisplay(value) { return cleaned }
            }
            return nil
        }
    }

    private static func findResetDate(in dictionary: [String: Any]) -> Date? {
        for (key, value) in dictionary where key.localizedCaseInsensitiveContains("reset") {
            if let date = self.date(from: value) {
                return date
            }
        }
        return nil
    }

    private static func date(from value: Any?) -> Date? {
        if let raw = value as? String, let date = ISO8601DateFormatter().date(from: raw) {
            return date
        }
        guard let number = self.double(value), number > 0 else { return nil }
        let seconds = number > 10_000_000_000 ? number / 1000 : number
        return Date(timeIntervalSince1970: seconds)
    }

    private static func firstDouble(in dictionary: [String: Any], keys: [String]) -> Double? {
        for key in keys {
            if let value = self.double(dictionary[key]) {
                return value
            }
        }
        return nil
    }

    private static func double(_ value: Any?) -> Double? {
        switch value {
        case let number as NSNumber:
            CFGetTypeID(number) == CFBooleanGetTypeID() ? nil : number.doubleValue
        case let string as String:
            Double(string.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            nil
        }
    }

    private static func isDailyKey(_ raw: String) -> Bool {
        let key = raw.lowercased()
        return !key.contains("hide") && (key.contains("daily") || key.contains("day"))
    }

    private static func isWeeklyKey(_ raw: String) -> Bool {
        let key = raw.lowercased()
        return !key.contains("hide") && key.contains("week")
    }

    private static func displayOrganization(from raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasPrefix("org/") {
            return String(raw.dropFirst(4))
        }
        if raw.hasPrefix("organizations/") {
            return String(raw.dropFirst("organizations/".count))
        }
        return raw
    }

    private static func cleanDisplay(_ raw: String) -> String? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        return cleaned.split(separator: "_").flatMap { $0.split(separator: "-") }.map { part in
            part.prefix(1).uppercased() + String(part.dropFirst())
        }.joined(separator: " ")
    }
}
