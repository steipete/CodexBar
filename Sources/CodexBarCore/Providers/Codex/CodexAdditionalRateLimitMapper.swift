import Foundation

/// Maps Codex `additional_rate_limits` entries (model-specific limits such as GPT-5.3-Codex-Spark)
/// into named extra rate windows.
///
/// These limits are reported by the `wham/usage` API alongside, but separately from, the primary and
/// weekly Codex windows, so we surface them through `UsageSnapshot.extraRateWindows` rather than the core
/// primary/secondary lanes. When the field is absent the mapper returns an empty list and the snapshot is
/// unchanged.
package enum CodexAdditionalRateLimitMapper {
    /// Stable ids/titles for GPT-5.3-Codex-Spark limits so SwiftUI identity stays constant even if the API
    /// label wording shifts. Keep the original 5-hour id for compatibility with the first Spark implementation.
    package static let sparkWindowID = "codex-spark"
    package static let sparkWeeklyWindowID = "codex-spark-weekly"

    static func extraRateWindows(
        from additionalRateLimits: [CodexUsageResponse.AdditionalRateLimit]?,
        now: Date = Date()) -> [NamedRateWindow]
    {
        var usedIDs = Set<String>()
        var windows: [NamedRateWindow] = []
        func append(_ snapshot: CodexUsageResponse.WindowSnapshot, id: String, title: String) {
            guard usedIDs.insert(id).inserted else { return }
            windows.append(self.namedWindow(id: id, title: title, snapshot: snapshot, now: now))
        }

        for entry in additionalRateLimits ?? [] {
            guard let limit = entry.rateLimit else { continue }
            let name = self.label(entry.limitName)
            let feature = self.label(entry.meteredFeature)
            if name?.lowercased().contains("spark") == true || feature?.lowercased().contains("spark") == true {
                // Known durations override position. Otherwise primary means five hours and secondary means weekly.
                for (snapshot, weekly) in [(limit.primaryWindow, false), (limit.secondaryWindow, true)] {
                    guard let snapshot else { continue }
                    let minutes = snapshot.limitWindowSeconds / 60
                    let isWeekly = switch minutes {
                    case 1...360: false
                    case (6 * 24 * 60)...: true
                    default: weekly
                    }
                    let title = isWeekly ? "Codex Spark Weekly" : "Codex Spark 5-hour"
                    append(snapshot, id: isWeekly ? self.sparkWeeklyWindowID : self.sparkWindowID, title: title)
                }
                continue
            }

            guard let snapshot = limit.primaryWindow ?? limit.secondaryWindow else { continue }
            guard let source = feature ?? name else { continue }
            let slug = TextParsing.slug(source)
            guard !slug.isEmpty else { continue }
            append(snapshot, id: "codex-\(slug)", title: name ?? source)
        }
        return windows
    }

    private static func label(_ value: String?) -> String? {
        guard let label = value?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else { return nil }
        return label
    }

    private static func namedWindow(
        id: String,
        title: String,
        snapshot: CodexUsageResponse.WindowSnapshot,
        now: Date) -> NamedRateWindow
    {
        let resetDate: Date? = snapshot.resetAt > 0
            ? Date(timeIntervalSince1970: TimeInterval(snapshot.resetAt))
            : nil
        let window = RateWindow(
            usedPercent: Double(snapshot.usedPercent),
            windowMinutes: snapshot.limitWindowSeconds > 0 ? snapshot.limitWindowSeconds / 60 : nil,
            resetsAt: resetDate,
            resetDescription: resetDate.map { UsageFormatter.resetDescription(from: $0, now: now) })
        return NamedRateWindow(id: id, title: title, window: window)
    }
}
