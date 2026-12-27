import CodexBarCore
import Foundation
import SwiftUI

struct ProviderCostContent: View {
    let section: UsageMenuCardView.Model.ProviderCostSection
    let progressColor: Color
    @Environment(\.menuItemHighlighted) private var isHighlighted

    var body: some View {
        if self.section.presentation == .inlineValue {
            HStack(alignment: .firstTextBaseline) {
                Text(self.section.title)
                    .font(.body)
                    .fontWeight(.medium)
                Spacer()
                Text(self.section.spendLine).monospacedDigit()
                    .font(.footnote)
                    .lineLimit(1)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(self.section.title)
                        .font(.body)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let balanceLine = self.section.balanceLine {
                        Spacer(minLength: 8)
                        Text(balanceLine).monospacedDigit()
                            .font(.footnote)
                            .foregroundStyle(MenuHighlightStyle.secondary(self.isHighlighted))
                            .lineLimit(1)
                            .layoutPriority(1)
                    }
                }
                if let percent = self.section.displayPercent {
                    UsageProgressBar(
                        percent: percent,
                        tint: self.progressColor,
                        accessibilityLabel: self.section.progressAccessibilityLabel)
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(self.section.spendLine).monospacedDigit().font(.footnote).lineLimit(1)
                    Spacer()
                    if let percentLine = self.section.percentLine {
                        Text(percentLine).monospacedDigit()
                            .font(.footnote)
                            .foregroundStyle(MenuHighlightStyle.secondary(self.isHighlighted))
                            .lineLimit(1)
                    }
                }
                if let personalSpendLine = self.section.personalSpendLine {
                    Text(personalSpendLine).monospacedDigit()
                        .font(.footnote).foregroundStyle(MenuHighlightStyle.secondary(self.isHighlighted)).lineLimit(1)
                }
                if let target = self.section.dailyTargetText {
                    Text(target).monospacedDigit()
                        .font(.footnote).foregroundStyle(MenuHighlightStyle.secondary(self.isHighlighted))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

extension UsageMenuCardView.Model.ProviderCostSection {
    enum Presentation: Equatable {
        case detail
        case inlineValue
    }

    var displayPercent: Double? {
        self.percentUsed.map { self.percentStyle == .used ? $0 : 100 - $0 }
    }

    var progressAccessibilityLabel: String {
        self.percentStyle == .used ? L("Extra usage spent") : self.percentStyle.accessibilityLabel
    }

    static func inlineBalance(title: String, value: String, showsInProviderDetails: Bool = true) -> Self {
        Self(
            title: title,
            percentUsed: nil,
            spendLine: value,
            percentLine: nil,
            presentation: .inlineValue,
            showsInProviderDetails: showsInProviderDetails)
    }

    init(
        title: String,
        percentUsed: Double?,
        spendLine: String,
        percentLine: String?,
        balanceLine: String? = nil,
        presentation: Presentation = .detail,
        showsInProviderDetails: Bool = true,
        percentStyle: UsageMenuCardView.Model.PercentStyle = .used)
    {
        self.init(
            title: title,
            percentUsed: percentUsed,
            spendLine: spendLine,
            percentLine: percentLine,
            balanceLine: balanceLine,
            personalSpendLine: nil,
            presentation: presentation,
            showsInProviderDetails: showsInProviderDetails,
            percentStyle: percentStyle)
    }
}

extension UsageMenuCardView.Model {
    static func providerCostFollowsSummaryStyle(
        cost: ProviderCostSnapshot?,
        style: ProviderCostMenuCardStyle,
        isClaudeAdminAPI: Bool) -> Bool
    {
        // Provider-specific by design: Claude Admin API spend is a summary, while Claude extra-usage balance is not.
        switch style {
        case .apiSpend, .payAsYouGoSpend:
            true
        case .claude:
            isClaudeAdminAPI
        case .clawRouter:
            (cost?.limit ?? 0) <= 0
        case .generic, .hidden, .extraUsageBalance, .creditsUsage, .zenBalance, .pointsBalance, .prepaidCredits,
             .payAsYouGoBalance:
            false
        }
    }

    static func tokenUsageSnapshot(input: Input) -> CostUsageTokenSnapshot? {
        if usesProviderCostHistoryAsPrimaryDashboard(input.provider), input.snapshot != nil {
            return primaryCostHistorySnapshot(input: input)
        }
        return input.tokenSnapshot
    }

    static func creditsLine(
        metadata: ProviderMetadata,
        snapshot: UsageSnapshot?,
        credits: CreditsSnapshot?,
        error: String?) -> String?
    {
        guard metadata.supportsCredits else { return nil }
        let visibility = ProviderDescriptorRegistry.descriptor(for: metadata.id).presentation.menuCard.creditsVisibility
        if visibility == .hidden ||
            (visibility == .requiresValueOrError && credits == nil && error == nil) ||
            (visibility == .hiddenWhenUsageSnapshotPresent && snapshot != nil)
        {
            return nil
        }
        if let credits {
            if let remaining = credits.displayRemaining {
                return UsageFormatter.creditsString(from: remaining)
            }
            return "\(L("Credits")) · \(L("Balance")): \(L("Unavailable"))"
        }
        if let error, !error.isEmpty {
            return error.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return L(metadata.creditsHint)
    }

    static func creditsProgressPercent(credits: CreditsSnapshot?) -> Double? {
        guard credits?.hasWorkspaceBalance != true else { return nil }
        if let limit = credits?.codexCreditLimit { return limit.remainingPercent }
        guard let balance = credits?.displayRemaining, let scale = self.fallbackCreditsScale(credits: credits) else {
            return nil
        }
        return min(100, max(0, balance / scale * 100))
    }

    static func creditsScaleText(credits: CreditsSnapshot?) -> String? {
        guard credits?.hasWorkspaceBalance != true else { return nil }
        if let limit = credits?.codexCreditLimit {
            return L("of %@", UsageFormatter.creditsNumberString(from: limit.limit))
        }
        guard let scale = self.fallbackCreditsScale(credits: credits) else { return nil }
        let number = Int(exactly: scale).map(UsageFormatter.tokenCountString)
            ?? UsageFormatter.creditsNumberString(from: scale)
        return "\(number) \(L("tokens"))"
    }

    private static func fallbackCreditsScale(credits: CreditsSnapshot?) -> Double? {
        guard let balance = credits?.displayRemaining, balance.isFinite else { return nil }
        let maximum = max(balance, credits?.codexCreditLimit?.limit ?? 0)
        let exponent = maximum > 0 ? floor(log10(maximum)) + 1 : 0
        return min(Double.greatestFiniteMagnitude, pow(10, exponent))
    }

    static func codexCreditLimitDetail(credits: CreditsSnapshot?, now: Date) -> String? {
        guard credits?.hasWorkspaceBalance != true else { return nil }
        guard let limit = credits?.codexCreditLimit else { return nil }
        var parts = [
            L("%@ used", UsageFormatter.creditsNumberString(from: limit.used)),
        ]
        if let resetsAt = limit.resetsAt {
            parts.append(L("resets %@", UsageFormatter.resetDescription(from: resetsAt, now: now)))
        }
        return parts.joined(separator: " · ")
    }

    static func tokenUsageSection(
        provider: UsageProvider,
        enabled: Bool,
        isRefreshing: Bool = false,
        comparisonPeriodsEnabled: Bool,
        snapshot: CostUsageTokenSnapshot?,
        error: String?,
        preferredCurrencyCode: String = "auto",
        calendar sourceCalendar: Calendar = .current) -> TokenUsageSection?
    {
        let tokenCost = ProviderDescriptorRegistry.descriptor(for: provider).tokenCost
        guard tokenCost.supportsTokenCost, enabled, let snapshot else { return nil }
        let presentation = tokenCost.presentation
        let tokensOnly = presentation.showsTokensOnly(hasEstimates: snapshot.last30DaysCostUSD != nil)
        let calendar = tokenCost.chartCalendar ?? sourceCalendar

        let sessionCost = snapshot.sessionCostUSD.map {
            UsageFormatter.convertedCostString(
                $0,
                preferredCurrency: preferredCurrencyCode,
                providerCurrency: snapshot.currencyCode)
        } ?? "—"
        let sessionTokens = snapshot.sessionTokens.map { UsageFormatter.tokenCountString($0) }
        let sessionLabel = if provider == .bedrock || provider == .mistral {
            Self.latestBillingDayLabel(from: snapshot)
        } else {
            L("Today")
        }
        let sessionLine: String = {
            if tokensOnly { return Self.tokenWindowLine(label: sessionLabel, tokens: snapshot.sessionTokens) }
            if let sessionTokens {
                return String(format: L("%@: %@ · %@ tokens"), sessionLabel, sessionCost, sessionTokens)
            }
            return "\(sessionLabel): \(sessionCost)"
        }()

        let monthCost = snapshot.last30DaysCostUSD.map {
            UsageFormatter.convertedCostString(
                $0,
                preferredCurrency: preferredCurrencyCode,
                providerCurrency: snapshot.currencyCode)
        } ?? "—"
        let fallbackTokens: Int? = {
            var sum = 0
            for t in snapshot.daily.compactMap(\.totalTokens) {
                let (res, of) = sum.addingReportingOverflow(t)
                if of { return nil }
                sum = res
            }
            return sum > 0 ? sum : nil
        }()
        let monthTokensValue = snapshot.last30DaysTokens ?? fallbackTokens
        let monthTokens = monthTokensValue.map { UsageFormatter.tokenCountString($0) }
        let windowLabel = if let historyLabel = snapshot.historyLabel {
            historyLabel
        } else if provider == .mistral,
                  snapshot.historyDays == 1,
                  Self.bedrockLatestBillingDay(from: snapshot.daily) != nil
        {
            L("Latest billing day")
        } else {
            Self.costHistoryWindowLabel(days: snapshot.historyDays)
        }
        let monthLine: String = {
            if tokensOnly { return Self.tokenWindowLine(label: windowLabel, tokens: monthTokensValue) }
            if let monthTokens {
                return String(format: L("%@: %@ · %@ tokens"), windowLabel, monthCost, monthTokens)
            }
            return "\(windowLabel): \(monthCost)"
        }()
        // Plan-metered spend over the same window (what the provider actually deducts);
        // only providers that report it (currently Cursor) populate `meteredCostUSD`.
        let meteredLine: String? = (tokensOnly ? nil : snapshot.meteredCostUSD).map {
            let amount = UsageFormatter.convertedCostString(
                $0,
                preferredCurrency: preferredCurrencyCode,
                providerCurrency: snapshot.currencyCode)
            return String(format: L("Grok Build-metered: %@ (%@)"), amount, windowLabel.lowercased())
        }
        let grokBotLine: String? = (tokensOnly ? nil : snapshot.cursorGrokBot).map { spend in
            Self.cursorGrokBotLine(
                spend: spend,
                preferredCurrencyCode: preferredCurrencyCode,
                providerCurrencyCode: snapshot.currencyCode,
                windowLabel: windowLabel)
        }
        let incompleteCount = CostUsageIncompleteRequests.sum(snapshot.daily.map(\.incompleteRequestCount))
        let todayIncompleteCount = snapshot.summary(forLastDays: 1, calendar: calendar).incompleteRequestCount
        let err = (error?.isEmpty ?? true) ? nil : error
        let showsCoverage = tokensOnly || presentation == .costWhenAvailable
        // A change to a wrapping hint blocks in-place menu updates. Keep live token counts in the dashboard.
        let unpricedCount = CostUsageDailyReport.unpricedRequestCount(in: snapshot.daily)
        let hints = [
            Self.tokenUsageHint(provider: provider, tokensOnly: tokensOnly),
            UsageFormatter.incompleteUsageNote(incompleteCount),
            showsCoverage ? Self.tokenHistoryCoverageHint(snapshot) : nil,
            !tokensOnly ? UsageFormatter.unpricedUsageNote(unpricedCount) : nil,
        ]
            .compactMap(\.self)
        return TokenUsageSection(
            isRefreshing: isRefreshing,
            sessionLine: sessionLine + UsageFormatter.incompleteUsageSuffix(todayIncompleteCount),
            monthLine: monthLine + UsageFormatter.incompleteUsageSuffix(incompleteCount),
            meteredLine: meteredLine,
            comparisonLines: [grokBotLine].compactMap(\.self) + (comparisonPeriodsEnabled
                ? snapshot.comparisonSummaries(calendar: calendar).map {
                    tokensOnly ? Self.tokenWindowLine(
                        label: Self.costHistoryWindowLabel(days: $0.days), tokens: $0.totalTokens) : Self
                        .costWindowLine(
                            summary: $0,
                            currencyCode: UsageFormatter.effectiveCurrencyCode(
                                preferred: preferredCurrencyCode,
                                providerCurrency: snapshot.currencyCode),
                            sourceCurrencyCode: snapshot.currencyCode,
                            historyIsFullyScanned: snapshot.historyIsFullyScanned)
                }
                : []),
            hintLine: hints.isEmpty ? nil : hints.joined(separator: "\n"),
            errorLine: err,
            errorCopyText: err)
    }

    static func cursorGrokBotLine(
        spend: CursorGrokBotSpend,
        preferredCurrencyCode: String,
        providerCurrencyCode: String?,
        windowLabel: String) -> String
    {
        let amount = UsageFormatter.convertedCostString(
            spend.chargedUSD,
            preferredCurrency: preferredCurrencyCode,
            providerCurrency: providerCurrencyCode)
        let format = spend.requests == 1
            ? L("Grok Bot: %@ charged · %d request (%@)")
            : L("Grok Bot: %@ charged · %d requests (%@)")
        return String(format: format, amount, spend.requests, windowLabel.lowercased())
    }

    static func costWindowLine(
        summary: CostUsageWindowSummary,
        currencyCode: String,
        sourceCurrencyCode: String? = nil,
        historyIsFullyScanned: Bool = true) -> String
    {
        let period = Self.costHistoryWindowLabel(days: summary.days)
        let label = historyIsFullyScanned ? period : L("%@ (partial)", period)
        let cost = summary.totalCostUSD.map {
            UsageFormatter.convertedCostString(
                $0,
                preferredCurrency: currencyCode,
                providerCurrency: sourceCurrencyCode ?? currencyCode)
        } ?? "—"
        let suffix = UsageFormatter.incompleteUsageSuffix(summary.incompleteRequestCount)
        guard let totalTokens = summary.totalTokens else { return "\(label): \(cost)\(suffix)" }
        return String(
            format: L("%@: %@ · %@ tokens"),
            label,
            cost,
            UsageFormatter.tokenCountString(totalTokens)) + suffix
    }

    static func tokenUsageHint(provider: UsageProvider, tokensOnly: Bool = false) -> String? {
        let lines = Self.tokenUsageHintLines(provider: provider, tokensOnly: tokensOnly)
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    static func tokenUsageHeader(provider: UsageProvider) -> String {
        ProviderDescriptorRegistry.descriptor(for: provider).tokenCost.presentation == .tokensOnly
            ? L("Token history") : L("Cost")
    }

    static func tokenWindowLine(label: String, tokens: Int?) -> String {
        let value = tokens.map { L("%@ tokens", UsageFormatter.tokenCountString($0)) } ?? "—"
        return L("%@: %@", label, value)
    }

    static func tokenHistoryCoverageHint(_ snapshot: CostUsageTokenSnapshot) -> String? {
        guard !snapshot.historyIsFullyScanned else { return nil }
        return snapshot.last30DaysTokens != nil || snapshot.sessionTokens != nil
            ? L("Partial local history · recorded token subtotal")
            : L("Local token history is unavailable or incomplete.")
    }

    static func tokenUsageHintLines(provider: UsageProvider, tokensOnly: Bool = false) -> [String] {
        let tokenCost = ProviderDescriptorRegistry.descriptor(for: provider).tokenCost
        if tokensOnly, tokenCost.presentation == .costWhenAvailable {
            return [L("Local token history · dollar costs unavailable")]
        }
        return tokenCost.menuHintLines.map { hint in
            switch hint {
            case let .localized(key): L(key)
            case .estimate: UsageFormatter.costEstimateHint(provider: provider)
            case let .literal(text): L(text)
            }
        }
    }

    static func costHistoryWindowLabel(days: Int) -> String {
        days == 1 ? L("Today") : String(format: L("Last %d days"), days)
    }

    private static func latestBillingDayLabel(from snapshot: CostUsageTokenSnapshot) -> String {
        guard let entry = bedrockLatestBillingDay(from: snapshot.daily),
              let displayDate = bedrockDisplayDate(from: entry.date)
        else { return L("Latest billing day") }
        return String(format: L("Latest billing day (%@)"), displayDate)
    }

    private static func bedrockLatestBillingDay(from entries: [CostUsageDailyReport.Entry])
        -> CostUsageDailyReport.Entry?
    {
        entries.compactMap { entry -> (entry: CostUsageDailyReport.Entry, dayKey: String)? in
            guard let dayKey = bedrockBillingDayKey(from: entry.date) else { return nil }
            return (entry, dayKey)
        }
        .max { lhs, rhs in
            if lhs.dayKey != rhs.dayKey {
                return lhs.dayKey < rhs.dayKey
            }
            let lCost = lhs.entry.costUSD ?? -1
            let rCost = rhs.entry.costUSD ?? -1
            if lCost != rCost {
                return lCost < rCost
            }
            let lTokens = lhs.entry.totalTokens ?? -1
            let rTokens = rhs.entry.totalTokens ?? -1
            if lTokens != rTokens {
                return lTokens < rTokens
            }
            return lhs.entry.date < rhs.entry.date
        }?.entry
    }

    private static func bedrockDisplayDate(from text: String) -> String? {
        guard let dayKey = bedrockBillingDayKey(from: text) else { return nil }
        let monthStart = dayKey.index(dayKey.startIndex, offsetBy: 5)
        let monthEnd = dayKey.index(monthStart, offsetBy: 2)
        let dayStart = dayKey.index(dayKey.startIndex, offsetBy: 8)
        guard
            let month = Int(dayKey[monthStart..<monthEnd]),
            let day = Int(dayKey[dayStart...]),
            (1...Self.bedrockMonthAbbreviations.count).contains(month),
            (1...31).contains(day)
        else { return nil }
        return "\(Self.bedrockMonthAbbreviations[month - 1]) \(day)"
    }

    private static let bedrockMonthAbbreviations = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ]

    private static func bedrockBillingDayKey(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 10 else { return nil }
        for (offset, character) in trimmed.enumerated() {
            switch offset {
            case 4, 7:
                guard character == "-" else { return nil }
            default:
                guard character.isNumber else { return nil }
            }
        }
        let monthStart = trimmed.index(trimmed.startIndex, offsetBy: 5)
        let monthEnd = trimmed.index(monthStart, offsetBy: 2)
        let dayStart = trimmed.index(trimmed.startIndex, offsetBy: 8)
        let yearEnd = trimmed.index(trimmed.startIndex, offsetBy: 4)
        guard
            let year = Int(trimmed[..<yearEnd]),
            let month = Int(trimmed[monthStart..<monthEnd]),
            let day = Int(trimmed[dayStart...]),
            (1...Self.bedrockMonthAbbreviations.count).contains(month),
            (1...Self.daysInBedrockBillingMonth(month, year: year)).contains(day)
        else { return nil }
        return trimmed
    }

    private static func daysInBedrockBillingMonth(_ month: Int, year: Int) -> Int {
        switch month {
        case 2:
            if year.isMultiple(of: 400) {
                return 29
            }
            if year.isMultiple(of: 100) {
                return 28
            }
            return year.isMultiple(of: 4) ? 29 : 28
        case 4, 6, 9, 11:
            return 30
        default:
            return 31
        }
    }

    static func providerCostSection(
        cost: ProviderCostSnapshot?,
        style: ProviderCostMenuCardStyle,
        percentStyle: PercentStyle = .used,
        isClaudeAdminAPI: Bool = false,
        preferredCurrencyCode: String = "auto") -> ProviderCostSection?
    {
        guard style != .hidden, let cost else { return nil }

        // Formats a cost value using the user's currency preference.
        func formatCost(_ value: Double) -> String {
            UsageFormatter.convertedCostString(
                value,
                preferredCurrency: preferredCurrencyCode,
                providerCurrency: cost.currencyCode)
        }

        func balanceSection(_ title: String, _ value: String) -> ProviderCostSection {
            ProviderCostSection(
                title: title,
                percentUsed: nil,
                spendLine: "\(L("Balance")): \(value)",
                percentLine: nil)
        }

        switch style {
        case .extraUsageBalance:
            return balanceSection(L("Extra usage"), formatCost(cost.used))
        case .zenBalance:
            return balanceSection(L("Zen balance"), formatCost(cost.used))
        case .pointsBalance:
            return balanceSection(L("Credits"), String(format: "%.0f", cost.used))
        case .prepaidCredits:
            return balanceSection(
                L("Credits"),
                UsageFormatter.currencyString(cost.used, currencyCode: cost.currencyCode))
        case .payAsYouGoBalance:
            return balanceSection(L("metric_mistral_payg"), formatCost(cost.used))
        case .creditsUsage:
            return Self.creditsUsageSection(cost: cost, percentStyle: percentStyle)
        default:
            break
        }

        if style == .payAsYouGoSpend {
            let spend = formatCost(cost.used)
            let periodLabel = Self.localizedPeriodLabel(cost.period ?? "This month")
            let balanceLine = cost.balance.map { "\(L("Balance")): \(formatCost($0))" }
            return ProviderCostSection(
                title: L("metric_mistral_payg"),
                percentUsed: nil,
                spendLine: "\(periodLabel): \(spend)",
                percentLine: nil,
                balanceLine: balanceLine)
        }

        if style == .apiSpend || (style == .claude && isClaudeAdminAPI) {
            let spend = formatCost(cost.used)
            let periodLabel = Self.localizedPeriodLabel(cost.period ?? "Last 30 days")
            return ProviderCostSection(
                title: L("API spend"),
                percentUsed: nil,
                spendLine: "\(periodLabel): \(spend)",
                percentLine: nil)
        }

        if style == .claude {
            if cost.limit <= 0 {
                guard let balance = cost.balance else {
                    // Uncapped spend-only accounts have no quota denominator, including at zero spend.
                    guard cost.limit == 0, cost.period == "This month", cost.used.isFinite, cost.used >= 0
                    else { return nil }
                    let periodLabel = Self.localizedPeriodLabel("This month")
                    return ProviderCostSection(
                        title: L("Extra usage"),
                        percentUsed: nil,
                        spendLine: "\(periodLabel): \(formatCost(cost.used))",
                        percentLine: nil)
                }
                let value = formatCost(balance)
                return .inlineBalance(
                    title: L("Credits"),
                    value: value,
                    showsInProviderDetails: false)
            }
        }

        if style == .clawRouter, cost.limit <= 0 {
            let spend = formatCost(cost.used)
            return ProviderCostSection(
                title: L("ClawRouter spend"),
                percentUsed: nil,
                spendLine: "\(L("This month")): \(spend)",
                percentLine: nil)
        }

        guard cost.limit > 0 else { return nil }

        let used: String
        let limit: String
        let title: String

        if style == .clawRouter {
            title = L("Monthly budget")
            used = formatCost(cost.used)
            limit = formatCost(cost.limit)
        } else if cost.currencyCode == "Quota" {
            title = L("Quota usage")
            used = String(format: "%.0f", cost.used)
            limit = String(format: "%.0f", cost.limit)
        } else {
            title = L("Extra usage")
            used = formatCost(cost.used)
            limit = formatCost(cost.limit)
        }

        let percentUsed = Self.clamped((cost.used / cost.limit) * 100)
        let periodLabel = Self.localizedPeriodLabel(cost.period ?? "This month")

        // When the headline budget is a shared pool (e.g. Cursor team on-demand), show the
        // account's own contribution underneath it.
        let personalSpendLine: String? = cost.personalUsed.flatMap { personal in
            personal > 0
                ? "\(L("Your spend")): \(formatCost(personal))"
                : nil
        }

        return ProviderCostSection(
            title: title,
            percentUsed: percentUsed,
            spendLine: "\(periodLabel): \(used) / \(limit)",
            percentLine: String(format: L("%.0f%% used"), percentUsed),
            balanceLine: style == .claude ? cost.balance.map { "\(L("Balance")): \(formatCost($0))" } : nil,
            personalSpendLine: personalSpendLine,
            showsInProviderDetails: style != .claude,
            percentStyle: style == .claude ? percentStyle : .used)
    }

    /// Provider-specific by design: Claude cloud credits share the inline balance style of prepaid credits.
    static func cloudCreditsSection(input: Input) -> ProviderCostSection? {
        guard input.provider == .claude,
              input.showOptionalCreditsAndExtraUsage,
              let details = input.snapshot?.details,
              let status = ClaudeCloudCreditsSnapshot.detailStatus(in: details, now: input.now)
        else { return nil }
        let value = switch status {
        case let .available(remainingDollars):
            UsageFormatter.convertedCostString(
                remainingDollars,
                preferredCurrency: input.preferredCurrencyCode,
                providerCurrency: "USD")
        case .expired:
            L("Expired")
        case .unavailable:
            L("Unavailable")
        }
        return .inlineBalance(title: L(ClaudeCloudCreditsSnapshot.detailTitle), value: value)
    }

    private static func creditsUsageSection(
        cost: ProviderCostSnapshot,
        percentStyle: PercentStyle) -> ProviderCostSection?
    {
        if cost.limit <= 0 {
            guard let balance = cost.balance else { return nil }
            return .inlineBalance(
                title: L("Extra usage"),
                value: "\(L("Balance")): \(UsageFormatter.creditsNumberString(from: balance))",
                showsInProviderDetails: false)
        }

        let used = UsageFormatter.creditsNumberString(from: cost.used)
        let limit = UsageFormatter.creditsNumberString(from: cost.limit)
        let percentUsed = Self.clamped((cost.used / cost.limit) * 100)
        let periodLabel = Self.localizedPeriodLabel(cost.period ?? "This month")
        let balanceLine = cost.balance.map {
            "\(L("Balance")): \(UsageFormatter.creditsNumberString(from: $0))"
        }
        return ProviderCostSection(
            title: L("Extra usage"),
            percentUsed: percentUsed,
            spendLine: "\(periodLabel): \(used) / \(limit)",
            percentLine: String(format: L("%.0f%% used"), min(100, max(0, percentUsed))),
            balanceLine: balanceLine,
            showsInProviderDetails: false,
            percentStyle: percentStyle)
    }

    private static func localizedPeriodLabel(_ label: String) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed.lowercased() {
        case "last 30 days":
            return L("Last 30 days")
        case "this month":
            return L("This month")
        case "today":
            return L("Today")
        default:
            return L(trimmed)
        }
    }

    static func clamped(_ value: Double) -> Double {
        min(100, max(0, value))
    }
}

extension UsageFormatter {
    static func incompleteUsageSuffix(_ count: Int) -> String {
        count > 0 ? " · \(L("Incomplete"))" : ""
    }

    static func incompleteUsageNote(_ count: Int) -> String? {
        count > 0 ? L("Excluded requests with missing final usage: %d", count) : nil
    }

    static func unpricedUsageNote(_ count: Int) -> String? {
        count > 0 ? "\(L("Partial estimate")) · \(L("Unpriced")) \(count)" : nil
    }

    static func unpricedUsageNote(_ daily: [CostUsageDailyReport.Entry]) -> String? {
        let count = CostUsageDailyReport.unpricedRequestCount(in: daily)
        guard count > 0 else { return nil }
        guard let coverage = CostUsageDailyReport.partialTokenCoverage(for: daily) else {
            return self.unpricedUsageNote(count)
        }
        // Rounding two large counts can hide or exaggerate a small difference.
        let excluded = coverage.total - coverage.priced
        if excluded < coverage.priced {
            return L("cost_estimate_excluded_tokens", self.tokenCountString(excluded))
        }
        return L(
            "cost_estimate_token_coverage",
            self.tokenCountString(coverage.priced),
            self.tokenCountString(coverage.total))
    }
}
