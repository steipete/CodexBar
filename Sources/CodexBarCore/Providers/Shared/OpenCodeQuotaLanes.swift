import Foundation

/// Shared quota-lane classification for OpenCode and OpenCode Go descriptors and history recording.
enum OpenCodeQuotaLanes {
    static func planUtilizationSeries(snapshot: UsageSnapshot) -> Set<ProviderPlanUtilizationSeries> {
        var series: Set<ProviderPlanUtilizationSeries> = []
        if snapshot.primary?.windowMinutes == 5 * 60 {
            series.insert(.session)
        }
        if snapshot.secondary?.windowMinutes == 7 * 24 * 60 {
            series.insert(.weekly)
        }
        if snapshot.tertiary?.windowMinutes == ProviderPaceCapability.monthlyWindowSentinelMinutes {
            series.insert(.monthly)
        }
        return series
    }
}
