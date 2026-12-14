import Foundation

/// Legacy dashboard parsing shared by both OpenCode providers. The base provider requires
/// two windows and supports unnamed candidates; Go keeps weekly and monthly windows optional.
struct OpenCodeSubscriptionParser {
    let requiresWeeklyUsage: Bool

    func parseSubscriptionJSON(text: String, now: Date) -> OpenCodeGoUsageSnapshot? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else { return nil }
        guard let dict = object as? [String: Any] else {
            return self.requiresWeeklyUsage ? self.parseUsageFromCandidates(object, now: now, renewsAt: nil) : nil
        }
        let renewsAt = Self.renewal(in: dict)
        if let snapshot = self.parseUsageDictionary(dict, now: now, renewsAt: renewsAt) {
            return snapshot
        }
        // The usage subtree already had first priority inside parseUsageDictionary.
        for key in ["data", "result", "billing", "payload"] {
            if let nested = dict[key] as? [String: Any],
               let snapshot = self.parseUsageDictionary(
                   nested,
                   now: now,
                   renewsAt: Self.renewal(in: nested) ?? renewsAt)
            {
                return snapshot
            }
        }
        return self.parseUsageNested(dict, now: now, depth: 0, renewsAt: renewsAt)
            ?? self.parseUsageFromCandidates(object, now: now, renewsAt: renewsAt)
    }

    private static func renewal(in dict: [String: Any]) -> Date? {
        OpenCodeWebParsing.dateValue(from: OpenCodeWebParsing.value(from: dict, keys: OpenCodeWebParsing.renewAtKeys))
    }

    private func parseUsageDictionary(_ dict: [String: Any], now: Date, renewsAt: Date?) -> OpenCodeGoUsageSnapshot? {
        if let usage = dict["usage"] as? [String: Any],
           let snapshot = self.parseUsageDictionary(usage, now: now, renewsAt: Self.renewal(in: usage) ?? renewsAt)
        {
            return snapshot
        }

        func window(_ keys: [String]) -> [String: Any]? {
            keys.lazy.compactMap { dict[$0] as? [String: Any] }.first
        }
        let rolling = window(["rollingUsage", "rolling", "rolling_usage", "rollingWindow", "rolling_window"])
        let weekly = window(["weeklyUsage", "weekly", "weekly_usage", "weeklyWindow", "weekly_window"])
        let monthly = self.requiresWeeklyUsage ? nil
            : window(["monthlyUsage", "monthly", "monthly_usage", "monthlyWindow", "monthly_window"])
        return self.buildSnapshot(rolling: rolling, weekly: weekly, monthly: monthly, now: now, renewsAt: renewsAt)
    }

    private static func isRolling(_ path: String) -> Bool {
        path.contains("rolling") || path.contains("hour") || path.contains("5h")
    }

    private func parseUsageNested(
        _ dict: [String: Any],
        now: Date,
        depth: Int,
        renewsAt: Date?) -> OpenCodeGoUsageSnapshot?
    {
        var rolling: [String: Any]?
        var weekly: [String: Any]?
        var monthly: [String: Any]?

        for (key, value) in dict {
            guard let sub = value as? [String: Any] else { continue }
            let lower = key.lowercased()
            if Self.isRolling(lower) {
                rolling = sub
            } else if lower.contains("week") {
                weekly = sub
            } else if !self.requiresWeeklyUsage, lower.contains("month") {
                monthly = sub
            }
        }

        if let snapshot = self.buildSnapshot(
            rolling: rolling, weekly: weekly, monthly: monthly, now: now, renewsAt: renewsAt)
        {
            return snapshot
        }

        guard depth < 3 else { return nil }
        for case let sub as [String: Any] in dict.values {
            if let snapshot = self.parseUsageNested(
                sub, now: now, depth: depth + 1, renewsAt: Self.renewal(in: sub) ?? renewsAt)
            {
                return snapshot
            }
        }
        return nil
    }

    private struct Candidate {
        let id: Int
        let percent: Double
        let resetInSec: Int
        let path: String

        static func shortest(_ lhs: Self, _ rhs: Self) -> Bool {
            lhs.resetInSec == rhs.resetInSec ? lhs.percent > rhs.percent : lhs.resetInSec < rhs.resetInSec
        }

        static func longest(_ lhs: Self, _ rhs: Self) -> Bool {
            lhs.resetInSec == rhs.resetInSec ? lhs.percent > rhs.percent : lhs.resetInSec > rhs.resetInSec
        }
    }

    private func parseUsageFromCandidates(_ object: Any, now: Date, renewsAt: Date?) -> OpenCodeGoUsageSnapshot? {
        var candidates: [Candidate] = []
        func collect(_ value: Any, path: String) {
            if let dict = value as? [String: Any] {
                if let window = OpenCodeGoUsageFetcher.parseWindow(
                    dict,
                    now: now,
                    usesBaseFields: self.requiresWeeklyUsage)
                {
                    candidates.append(Candidate(
                        id: candidates.count,
                        percent: window.percent,
                        resetInSec: window.resetInSec,
                        path: path.lowercased()))
                }
                for (key, child) in dict {
                    collect(child, path: path + "." + key)
                }
            } else if let array = value as? [Any] {
                for child in array {
                    collect(child, path: path)
                }
            }
        }
        collect(object, path: "")

        // Only base OpenCode can use an unnamed second window as weekly.
        let preferred = candidates.lazy.filter { Self.isRolling($0.path) }
        let fallback = candidates.lazy.filter {
            self.requiresWeeklyUsage || (!$0.path.contains("week") && !$0.path.contains("month"))
        }
        guard let rolling = preferred.min(by: Candidate.shortest) ?? fallback.min(by: Candidate.shortest) else {
            return nil
        }
        let remaining = candidates.lazy.filter { $0.id != rolling.id }
        let weekly = remaining.filter { $0.path.contains("week") }.min(by: Candidate.longest)
            ?? (self.requiresWeeklyUsage ? remaining.min(by: Candidate.longest) : nil)
        guard !self.requiresWeeklyUsage || weekly != nil else { return nil }
        let monthly = self.requiresWeeklyUsage ? nil : remaining
            .filter { $0.id != weekly?.id && $0.path.contains("month") }.min(by: Candidate.longest)

        return OpenCodeGoUsageSnapshot(
            hasWeeklyUsage: weekly != nil,
            hasMonthlyUsage: monthly != nil,
            rollingUsagePercent: rolling.percent,
            weeklyUsagePercent: weekly?.percent ?? 0,
            monthlyUsagePercent: monthly?.percent ?? 0,
            rollingResetInSec: rolling.resetInSec,
            weeklyResetInSec: weekly?.resetInSec ?? 0,
            monthlyResetInSec: monthly?.resetInSec ?? 0,
            renewsAt: renewsAt,
            updatedAt: now)
    }

    private func buildSnapshot(
        rolling: [String: Any]?,
        weekly: [String: Any]?,
        monthly: [String: Any]?,
        now: Date,
        renewsAt: Date?) -> OpenCodeGoUsageSnapshot?
    {
        guard let rolling, !self.requiresWeeklyUsage || weekly != nil else { return nil }
        return OpenCodeGoUsageFetcher.buildSnapshot(
            rolling: rolling,
            weekly: weekly,
            monthly: monthly,
            now: now,
            renewsAt: renewsAt,
            usesBaseFields: self.requiresWeeklyUsage)
    }
}
