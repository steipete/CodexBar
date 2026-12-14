import Foundation

/// Shared parser for Alibaba Token Plan Personal/Solo rolling-window responses.
/// Both mainland and international variants expose the same payload contract.
enum AlibabaTokenPlanPersonalUsageParser {
    static func parse(
        from usageData: Data,
        subscriptionData: Data?,
        quotaConfigData: Data?,
        now: Date) throws -> AlibabaTokenPlanUsageSnapshot
    {
        let payload = try AlibabaTokenPlanUsageFetcher.validatedPayload(from: usageData)
        guard let snapshot = AlibabaTokenPlanUsageSnapshot.personalUsage(
            in: payload,
            subscriptionData: subscriptionData,
            quotaConfigData: quotaConfigData,
            defaultPlanName: "Personal",
            now: now)
        else {
            throw AlibabaTokenPlanUsageError.usageWindowsUnavailable
        }
        return snapshot
    }
}
