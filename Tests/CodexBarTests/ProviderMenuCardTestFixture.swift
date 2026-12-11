import CodexBarCore
import Foundation
@testable import CodexBar

enum ProviderMenuCardTestFixture {
    static func make(
        provider: UsageProvider,
        metadata: ProviderMetadata,
        snapshot: UsageSnapshot?,
        tokenSnapshot: CostUsageTokenSnapshot? = nil,
        account: AccountInfo = AccountInfo(email: nil, plan: nil),
        lastError: String? = nil,
        usageBarsShowUsed: Bool = false,
        resetTimeDisplayStyle: ResetTimeDisplayStyle = .countdown,
        tokenCostUsageEnabled: Bool = false,
        costSummaryInlineEnabled: Bool? = nil,
        tokenCostMenuSectionEnabled: Bool? = nil,
        costComparisonPeriodsEnabled: Bool = false,
        showOptionalCreditsAndExtraUsage: Bool = true,
        sourceLabel: String? = nil,
        hidePersonalInfo: Bool = true,
        weeklyPace: UsagePace? = nil,
        quotaWarningThresholds: [QuotaWarningWindow: [Int]] = [:],
        paceVisible: Bool = true,
        preferredCurrencyCode: String = "auto",
        now: Date) -> UsageMenuCardView.Model
    {
        UsageMenuCardView.Model.make(.init(
            provider: provider,
            metadata: metadata,
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: tokenSnapshot,
            tokenError: nil,
            account: account,
            isRefreshing: false,
            lastError: lastError,
            usageBarsShowUsed: usageBarsShowUsed,
            resetTimeDisplayStyle: resetTimeDisplayStyle,
            tokenCostUsageEnabled: tokenCostUsageEnabled,
            costSummaryInlineEnabled: costSummaryInlineEnabled,
            tokenCostMenuSectionEnabled: tokenCostMenuSectionEnabled,
            costComparisonPeriodsEnabled: costComparisonPeriodsEnabled,
            showOptionalCreditsAndExtraUsage: showOptionalCreditsAndExtraUsage,
            sourceLabel: sourceLabel,
            hidePersonalInfo: hidePersonalInfo,
            weeklyPace: weeklyPace,
            quotaWarningThresholds: quotaWarningThresholds,
            paceVisible: paceVisible,
            usesLiveSubtitle: false,
            preferredCurrencyCode: preferredCurrencyCode,
            now: now))
    }
}
