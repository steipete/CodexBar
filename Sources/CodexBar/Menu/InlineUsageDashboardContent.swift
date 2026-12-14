import CodexBarCore
import SwiftUI

struct InlineUsageDashboardModel: Equatable {
    struct HoverDetail: Equatable {
        let dateLabel: String
        let cost: Double?
        let tokenCount: Int?
        let currencyCode: String
        var incompleteRequestCount: Int = 0
        var tokensOnly = false

        var summary: String {
            let cost = self.cost.map { UsageFormatter.currencyString($0, currencyCode: self.currencyCode) } ?? "—"
            let tokens = self.tokenCount.map(UsageFormatter.tokenCountString) ?? "—"
            if self.tokensOnly {
                return L("%@: %@", self.dateLabel, L("%@ tokens", tokens))
                    + UsageFormatter.incompleteUsageSuffix(self.incompleteRequestCount)
            }
            return L("%@: %@ · %@ tokens", self.dateLabel, cost, tokens)
                + UsageFormatter.incompleteUsageSuffix(self.incompleteRequestCount)
        }
    }

    struct KPI: Equatable {
        let title: String
        let value: String
        let emphasis: Bool
    }

    struct Point: Equatable, Identifiable {
        let id: String
        let label: String
        let value: Double?
        let accessibilityValue: String
        var hoverDetail: HoverDetail?
    }

    enum ValueStyle: Equatable {
        case currencyUSD
        case currency(symbol: String)
        case tokens
        case points
    }

    struct QuotaWindow: Equatable, Identifiable {
        let id: String
        let title: String
        let range: String
        let value: String
        var note: String?
    }

    let accessibilityLabel: String
    let valueStyle: ValueStyle
    let kpis: [KPI]
    let points: [Point]
    let detailLines: [String]
    /// Codex/Claude weekly quota windows, newest first. Empty for other cost dashboards.
    var quotaWindows: [QuotaWindow] = []
    /// Provider branding color used to fill the mini usage bars. When nil the bars fall back to a
    /// neutral palette derived from `valueStyle`.
    var barColor: Color?
    /// ISO 4217 currency code for cost dashboards. When non-nil, `MiniUsageBars` shows a max-cost scale label.
    /// Nil for token/points dashboards.
    var currencyCode: String?
    var chartTitle: String?
}

extension UsageMenuCardView.Model {
    static func apiProviderUsageNotes(input: Input) -> [String] {
        let menuCard = Self.menuCardPresentation(for: input.provider)
        switch menuCard.usageNotes(context: ProviderUsageNotesContext(
            snapshot: input.snapshot,
            isRefreshing: input.isRefreshing,
            costSummaryInlineEnabled: input.costSummaryInlineEnabled,
            showOptionalUsage: input.showOptionalCreditsAndExtraUsage))
        {
        case let .openAIAPI(usage):
            return self.openAIAPIUsageNotes(usage)
        case let .localized(keys):
            return keys.map { L($0) }
        case .unhandled:
            return []
        }
    }

    private static func openAIAPIUsageNotes(_ usage: OpenAIAPIUsageSnapshot) -> [String] {
        let today = usage.currentDay
        let seven = usage.last7Days
        let thirty = usage.last30Days
        let historyLabel = usage.historyWindowLabel
        let todayNote = String(
            format: L("Today: %@ · %@ tokens"),
            UsageFormatter.usdString(today.costUSD),
            UsageFormatter.tokenCountString(today.totalTokens))
        let sevenDayNote = "7d: \(UsageFormatter.usdString(seven.costUSD)) · " +
            "\(UsageFormatter.tokenCountString(seven.requests)) \(L("requests"))"
        let thirtyDayNote =
            "\(historyLabel): \(UsageFormatter.tokenCountString(thirty.totalTokens)) \(L("tokens")) · " +
            "\(UsageFormatter.tokenCountString(thirty.requests)) \(L("requests"))"
        var notes = [todayNote, sevenDayNote, thirtyDayNote]
        if let topModel = usage.topModels.first {
            notes.append("\(L("Top model")): \(topModel.name)")
        }
        return notes
    }

    static func inlineUsageDashboard(input: Input) -> InlineUsageDashboardModel? {
        guard input.costSummaryInlineEnabled else { return nil }
        let menuCard = Self.menuCardPresentation(for: input.provider)
        let snapshot: CostUsageTokenSnapshot
        if menuCard.usesProviderCostHistoryAsPrimaryDashboard,
           let primary = primaryCostHistorySnapshot(input: input),
           !primary.daily.isEmpty || primary.historyEndDate != nil
        {
            snapshot = primary
        } else if menuCard.supportsInlineTokenCostDashboard,
                  let token = input.tokenSnapshot,
                  !token.daily.isEmpty || token.historyEndDate != nil ||
                  token.meteredCostUSD != nil || token.cursorGrokBot != nil
        {
            snapshot = token
        } else {
            return nil
        }
        var model = Self.costHistoryInlineDashboard(input: input, snapshot: snapshot)
        model.barColor = Self.inlineDashboardBarColor(for: input.provider)
        return model
    }

    /// Provider branding color for the inline usage bars, matching the provider's switcher tab and
    /// detailed cost-history chart.
    static func inlineDashboardBarColor(for provider: UsageProvider) -> Color {
        let color = ProviderAccentPalette.color(for: provider)
        return Color(red: color.red, green: color.green, blue: color.blue)
    }

    static func usesProviderCostHistoryAsPrimaryDashboard(_ provider: UsageProvider) -> Bool {
        self.menuCardPresentation(for: provider).usesProviderCostHistoryAsPrimaryDashboard
    }

    static func primaryCostHistorySnapshot(input: Input) -> CostUsageTokenSnapshot? {
        self.menuCardPresentation(for: input.provider).primaryCostHistory(
            snapshot: input.snapshot,
            tokenSnapshot: input.tokenSnapshot)
    }

    static func menuCardPresentation(for provider: UsageProvider) -> ProviderMenuCardPresentation {
        ProviderDescriptorRegistry.descriptor(for: provider).presentation.menuCard
    }

    private static func quotaWeeks(input: Input, snapshot: CostUsageTokenSnapshot, historyDays: Int)
        -> [CostUsageQuotaWeek]
    {
        let presentation = ProviderDescriptorRegistry.descriptor(for: input.provider).presentation
        guard presentation.menuCard.showsQuotaWeekCost, historyDays >= 7 else { return [] }
        let weeklyWindow = input.snapshot.flatMap { presentation.semanticWindows(snapshot: $0).weekly }
        // A provider whose surfaced reset is not one stable account-wide quota cannot derive past
        // boundaries from observed resets: those instants belong to different quotas. Nominal
        // weekly strides from the live reset remain correct, so only the observations are dropped.
        let ignoresObservedResets = presentation.menuCard.ignoresObservedQuotaResetBoundaries
        let resetAt = CostUsageTokenSnapshot.quotaWeekReset(from: weeklyWindow)
        var observations = ignoresObservedResets ? [] : input.observedWeeklyResets
        if !ignoresObservedResets, let resetAt, let capturedAt = input.snapshot?.updatedAt {
            observations.append(.init(capturedAt: capturedAt, resetsAt: resetAt))
        }
        return snapshot.quotaWeekSummaries(
            resetAt: resetAt,
            windowMinutes: weeklyWindow?.windowMinutes,
            observedResetInstants: ignoresObservedResets ? [] : Self.redeemedWeeklyResetInstants(from: input.snapshot),
            resetObservations: observations,
            now: input.now,
            calendar: input.costUsageBucketCalendar)
            .filter { $0.isCurrent || $0.entryCount > 0 }
    }

    private static func costHistoryDetailLines(
        input: Input,
        snapshot: CostUsageTokenSnapshot,
        labels: (window: String, requests: String),
        incompleteCount: Int,
        displayCurrencyCode: String) -> [String]
    {
        let tokenCost = ProviderDescriptorRegistry.descriptor(for: input.provider).tokenCost
        let calendar = tokenCost.chartCalendar ?? input.costUsageBucketCalendar
        let unpricedCount = snapshot.daily.reduce(0) { $0 + max(0, $1.unpricedRequestCount ?? 0) }
        var details: [String] = []
        if input.costComparisonPeriodsEnabled {
            details.append(contentsOf: snapshot.comparisonSummaries(calendar: calendar).map {
                Self.costWindowLine(
                    summary: $0,
                    currencyCode: displayCurrencyCode,
                    sourceCurrencyCode: snapshot.currencyCode,
                    historyIsFullyScanned: snapshot.historyIsFullyScanned)
            })
        }
        if let coverage = Self.tokenHistoryCoverageHint(snapshot) { details.append(coverage) }
        if let note = UsageFormatter.unpricedUsageNote(unpricedCount) { details.append(note) }
        if let note = UsageFormatter.incompleteUsageNote(incompleteCount) { details.append(note) }
        if let topModel = Self.topCostModel(from: snapshot.daily) {
            details.append("\(L("Top model")): \(Self.shortModelName(topModel))")
        }
        if let grokBot = snapshot.cursorGrokBot {
            details.append(Self.cursorGrokBotLine(
                spend: grokBot,
                preferredCurrencyCode: input.preferredCurrencyCode,
                providerCurrencyCode: snapshot.currencyCode,
                windowLabel: labels.window))
        }
        let hintLines = Self.tokenUsageHintLines(provider: input.provider)
        if tokenCost.hintPlacement == .beforeRequestHistory {
            details.append(contentsOf: hintLines)
        }
        if tokenCost.showsRequestHistory {
            if let requestCount = snapshot.last30DaysRequests {
                details
                    .append("\(labels.requests): \(UsageFormatter.tokenCountString(requestCount)) \(L("requests"))")
            }
            if tokenCost.hintPlacement == .afterRequestHistory {
                details.append(contentsOf: hintLines.isEmpty ? [L("cost_estimate_hint")] : hintLines)
            }
        }
        return details
    }

    private static func costHistoryInlineDashboard(
        input: Input,
        snapshot: CostUsageTokenSnapshot) -> InlineUsageDashboardModel
    {
        let tokenCost = ProviderDescriptorRegistry.descriptor(for: input.provider).tokenCost
        let calendar = tokenCost.chartCalendar ?? input.costUsageBucketCalendar
        if tokenCost.presentation.showsTokensOnly(hasEstimates: snapshot.last30DaysCostUSD != nil) {
            return self.tokenHistoryInlineDashboard(
                provider: input.provider,
                snapshot: snapshot,
                comparisonPeriodsEnabled: input.costComparisonPeriodsEnabled,
                calendar: calendar)
        }
        let displayCurrencyCode = UsageFormatter.convertedCost(
            0,
            preferredCurrency: input.preferredCurrencyCode,
            providerCurrency: snapshot.currencyCode).currencyCode
        func convertedValue(_ value: Double) -> Double {
            UsageFormatter.convertedCost(
                value,
                preferredCurrency: input.preferredCurrencyCode,
                providerCurrency: snapshot.currencyCode).value
        }
        func convertedString(_ value: Double) -> String {
            UsageFormatter.convertedCostString(
                value,
                preferredCurrency: input.preferredCurrencyCode,
                providerCurrency: snapshot.currencyCode)
        }

        let historyDays = snapshot.displayHistoryDays(calendar: calendar)
        let explicitLabel = snapshot.historyLabel.map { L($0) }
        let period = explicitLabel ?? Self.costHistoryWindowLabel(days: historyDays)
        let legacyMonth = explicitLabel == nil && historyDays == 30
        let historyTitle = if legacyMonth {
            tokenCost.historyTitleStyle == .compact ? "30d" : L("30d cost")
        } else if explicitLabel != nil || tokenCost.historyTitleStyle == .compact || historyDays == 1 {
            period
        } else {
            "\(period) \(L("Cost"))"
        }
        let tokenHistoryTitle = legacyMonth ? L("30d tokens") : String(format: L("%@ tokens"), period)
        let requestHistoryTitle = legacyMonth ? L("30d requests") : String(format: L("%@ requests"), period)
        let accessibilityCostLabel = legacyMonth ? L("30d cost") : L("%@ cost", period)
        let points = Self.inlineCostHistoryPoints(
            days: Self.inlineCostHistoryDays(
                snapshot: snapshot,
                historyDays: historyDays,
                calendar: calendar),
            displayCurrencyCode: displayCurrencyCode,
            convertedValue: convertedValue)
        let latest = CostUsageTokenSnapshot.latestEntry(in: snapshot.daily)
        let usesLatestPrimary = tokenCost.primaryValue == .latestDaily
        let primaryCostUSD = usesLatestPrimary ? latest?.costUSD : snapshot.sessionCostUSD
        let incompleteCount = CostUsageIncompleteRequests.sum(snapshot.daily.lazy.map(\.incompleteRequestCount))
        let primaryIncompleteCount = usesLatestPrimary ? latest?.incompleteRequestCount ?? 0
            : snapshot.summary(forLastDays: 1, calendar: calendar).incompleteRequestCount
        let primarySuffix = UsageFormatter.incompleteUsageSuffix(primaryIncompleteCount)
        let historySuffix = UsageFormatter.incompleteUsageSuffix(incompleteCount)
        let weeks = Self.quotaWeeks(input: input, snapshot: snapshot, historyDays: historyDays)
        var details = Self.costHistoryDetailLines(
            input: input,
            snapshot: snapshot,
            labels: (period, requestHistoryTitle),
            incompleteCount: incompleteCount,
            displayCurrencyCode: displayCurrencyCode)
        if !weeks.isEmpty, let note = menuCardPresentation(for: input.provider).quotaWindowNote {
            details.append(L(note))
        }
        let providerName = ProviderDefaults.metadata[input.provider]?.displayName ?? input.provider.rawValue
        let todayKPI = InlineUsageDashboardModel.KPI(
            title: usesLatestPrimary ? L("Latest") : L("Today"),
            value: (primaryCostUSD.map(convertedString) ?? "—") + primarySuffix,
            emphasis: true)
        let historyCost = InlineUsageDashboardModel.KPI(
            title: historyTitle,
            value: (snapshot.last30DaysCostUSD.map(convertedString) ?? "—") + historySuffix,
            emphasis: false)
        let historyTokens = InlineUsageDashboardModel.KPI(
            title: tokenHistoryTitle,
            value: (snapshot.last30DaysTokens.map(UsageFormatter.tokenCountString) ?? "—") + historySuffix,
            emphasis: false)
        var kpis: [InlineUsageDashboardModel.KPI]
        if let requests = snapshot.last30DaysRequests {
            let count = UsageFormatter.tokenCountString(requests)
            kpis = [todayKPI, historyCost, historyTokens, .init(title: L("Requests"), value: count, emphasis: false)]
        } else {
            let latestTokens = InlineUsageDashboardModel.KPI(
                title: L("Latest tokens"),
                value: (latest?.totalTokens.map(UsageFormatter.tokenCountString) ?? "—")
                    + UsageFormatter.incompleteUsageSuffix(latest?.incompleteRequestCount ?? 0),
                emphasis: false)
            if let week = weeks.first(where: { $0.isCurrent }) {
                let title = L("Current window")
                let tokens = L("%@ tokens", title)
                let weekCost = InlineUsageDashboardModel.KPI(
                    title: week.boundariesAreEstimated ? L("Estimated: %@", title) : title,
                    value: Self.quotaMetricValue(week.totalCostUSD.map(convertedString), complete: week.costIsComplete),
                    emphasis: true)
                let weekTokens = InlineUsageDashboardModel.KPI(
                    title: week.boundariesAreEstimated ? L("Estimated: %@", tokens) : tokens,
                    value: Self.quotaMetricValue(
                        week.totalTokens.map(UsageFormatter.tokenCountString), complete: week.tokensAreComplete),
                    emphasis: false)
                kpis = [todayKPI, weekCost, latestTokens, weekTokens]
                if historyDays > 7 { kpis += [historyCost, historyTokens] }
            } else {
                kpis = [todayKPI, historyCost, latestTokens, historyTokens]
            }
        }
        // Provider-specific by design: Cursor separates metered billing from its local token estimate.
        if input.provider == .cursor, let meteredCostUSD = snapshot.meteredCostUSD {
            kpis.insert(
                .init(
                    title: L("Grok Build-metered"),
                    value: convertedString(meteredCostUSD),
                    emphasis: true),
                at: 0)
        }
        return InlineUsageDashboardModel(
            accessibilityLabel: L("%@: %@", providerName, accessibilityCostLabel),
            valueStyle: Self.costValueStyle(currencyCode: displayCurrencyCode),
            kpis: kpis,
            points: points,
            detailLines: details,
            quotaWindows: weeks.map {
                Self.quotaWindowRow(
                    week: $0,
                    cost: $0.totalCostUSD.map(convertedString) ?? "—",
                    calendar: input.costUsageBucketCalendar)
            },
            currencyCode: displayCurrencyCode,
            chartTitle: L("Daily spend · %@", period))
    }

    private static func redeemedWeeklyResetInstants(from snapshot: UsageSnapshot?) -> [Date] {
        snapshot?.codexResetCredits?.credits.compactMap { credit in
            guard credit.status == .redeemed else { return nil }
            return credit.redeemedAt
        } ?? []
    }

    static func quotaMetricValue(_ value: String?, complete: Bool) -> String {
        guard let value else { return "—" }
        return complete ? value : "≥ \(value)"
    }

    static func quotaWindowRow(
        week: CostUsageQuotaWeek,
        cost: String,
        calendar: Calendar) -> InlineUsageDashboardModel.QuotaWindow
    {
        let costValue = Self.quotaMetricValue(week.totalCostUSD == nil ? nil : cost, complete: week.costIsComplete)
        let tokenValue = Self.quotaMetricValue(
            week.totalTokens.map(UsageFormatter.tokenCountString), complete: week.tokensAreComplete)
        let value: String = if week.totalTokens != nil {
            "\(costValue) · \(tokenValue)"
        } else {
            costValue
        }
        let range = Self.quotaWindowRangeLabel(start: week.start, end: week.end, calendar: calendar)
        return InlineUsageDashboardModel.QuotaWindow(
            id: "\(week.offset)-\(Int(week.start.timeIntervalSince1970))",
            title: Self.quotaWeekHistoryLabel(week: week),
            range: week.boundariesAreEstimated ? L("Estimated: %@", range) : range,
            value: value,
            note: (!week.costIsComplete && week.totalCostUSD != nil)
                || (!week.tokensAreComplete && week.totalTokens != nil) ? L("Partial estimate") : nil)
    }

    static func quotaWindowRangeLabel(
        start: Date,
        end: Date,
        calendar: Calendar,
        locale: Locale = codexBarLocalizedResourceLocale()) -> String
    {
        let startDay = calendar.dateComponents([.year, .month, .day], from: start)
        let endDay = calendar.dateComponents([.year, .month, .day], from: end)
        let sameYear = startDay.year == endDay.year
        let sameDay = sameYear && startDay.month == endDay.month && startDay.day == endDay.day
        func formatter(template: String) -> DateFormatter {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.setLocalizedDateFormatFromTemplate(template)
            return formatter
        }
        let rangeFormatter = formatter(template: sameYear ? "MMMdjmm" : "yMMMdjmm")
        let endFormatter = sameDay ? formatter(template: "jmm") : rangeFormatter
        return "\(rangeFormatter.string(from: start)) – \(endFormatter.string(from: end))"
    }

    private static func quotaWeekHistoryLabel(week: CostUsageQuotaWeek) -> String {
        switch week.offset {
        case 0:
            L("Current window")
        case 1:
            L("Previous window")
        default:
            L("%d windows ago", week.offset)
        }
    }

    private static func tokenHistoryInlineDashboard(
        provider: UsageProvider,
        snapshot: CostUsageTokenSnapshot,
        comparisonPeriodsEnabled: Bool,
        calendar: Calendar) -> InlineUsageDashboardModel
    {
        let historyDays = snapshot.displayHistoryDays(calendar: calendar)
        let historyLabel = snapshot.historyLabel.map { L($0) } ?? Self.costHistoryWindowLabel(days: historyDays)
        var kpis = [InlineUsageDashboardModel.KPI(
            title: L("Today"),
            value: L("%@ tokens", snapshot.sessionTokens.map(UsageFormatter.tokenCountString) ?? "—"),
            emphasis: true)]
        if historyDays > 1 {
            kpis.append(.init(
                title: historyLabel,
                value: L("%@ tokens", snapshot.last30DaysTokens.map(UsageFormatter.tokenCountString) ?? "—"),
                emphasis: false))
        }
        var details = Self.tokenUsageHintLines(provider: provider, tokensOnly: true)
        if details.isEmpty { details.append(L("Local token history · dollar costs unavailable")) }
        if let coverage = Self.tokenHistoryCoverageHint(snapshot) { details.append(coverage) }
        if comparisonPeriodsEnabled {
            details.append(contentsOf: snapshot.comparisonSummaries(calendar: calendar).map {
                Self.tokenWindowLine(label: Self.costHistoryWindowLabel(days: $0.days), tokens: $0.totalTokens)
            })
        }
        let points = Self.inlineCostHistoryPoints(
            days: Self.inlineCostHistoryDays(
                snapshot: snapshot,
                historyDays: historyDays,
                calendar: calendar),
            displayCurrencyCode: "USD",
            convertedValue: { $0 },
            tokensOnly: true)
        let name = ProviderDescriptorRegistry.descriptor(for: provider).metadata.displayName
        return InlineUsageDashboardModel(
            accessibilityLabel: L("%@: %@", name, L("Token history")),
            valueStyle: .tokens,
            kpis: kpis,
            points: points,
            detailLines: details)
    }

    private static func costValueStyle(currencyCode: String) -> InlineUsageDashboardModel.ValueStyle {
        if currencyCode == "USD" {
            return .currencyUSD
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currencyCode
        formatter.locale = Locale(identifier: "en_US")
        let symbol = formatter.currencySymbol ?? currencyCode
        return .currency(symbol: symbol)
    }

    static func shortDayLabel(_ day: String) -> String {
        let pieces = day.split(separator: "-")
        guard pieces.count == 3, let rawDay = Int(pieces[2]) else { return day }
        return "\(rawDay)"
    }

    static func inlineCostHistoryDays(
        snapshot: CostUsageTokenSnapshot,
        historyDays: Int,
        calendar sourceCalendar: Calendar)
        -> [(date: String, costUSD: Double?, totalTokens: Int?, incompleteRequestCount: Int)]
    {
        guard snapshot.historyEndDate != nil || !snapshot.daily.isEmpty
            || snapshot.last30DaysTokens != nil || snapshot.last30DaysCostUSD != nil
        else {
            return []
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = (snapshot.bucketCalendar ?? sourceCalendar).timeZone
        let endDate = calendar.startOfDay(for: snapshot.historyEndDate ?? snapshot.updatedAt)
        guard let startDate = calendar.date(byAdding: .day, value: -(historyDays - 1), to: endDate) else {
            return []
        }

        let entriesByDay = Dictionary(
            snapshot.daily.lazy.map { ($0.date, $0) },
            uniquingKeysWith: { _, newer in newer })
        let tracksCost = snapshot.last30DaysCostUSD != nil || snapshot.daily.contains { $0.costUSD != nil }
        let tracksTokens = snapshot.last30DaysTokens != nil || snapshot.daily.contains { $0.totalTokens != nil }
        return (0..<historyDays).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: startDate) else { return nil }
            let dayKey = Self.inlineCostHistoryDayKey(date, calendar: calendar)
            if let entry = entriesByDay[dayKey] {
                return (
                    date: dayKey,
                    costUSD: entry.costUSD,
                    totalTokens: entry.totalTokens,
                    incompleteRequestCount: entry.incompleteRequestCount)
            }
            // A missing date is zero only after the scan has covered the requested history.
            return (
                date: dayKey,
                costUSD: snapshot.historyIsFullyScanned && tracksCost ? 0 : nil,
                totalTokens: snapshot.historyIsFullyScanned && tracksTokens ? 0 : nil,
                incompleteRequestCount: 0)
        }
    }

    private static func inlineCostHistoryPoints(
        days: [(date: String, costUSD: Double?, totalTokens: Int?, incompleteRequestCount: Int)],
        displayCurrencyCode: String,
        convertedValue: (Double) -> Double,
        tokensOnly: Bool = false) -> [InlineUsageDashboardModel.Point]
    {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(secondsFromGMT: 0)
        parser.dateFormat = "yyyy-MM-dd"
        let formatter = DateFormatter()
        formatter.locale = codexBarLocalizedLocale()
        formatter.timeZone = parser.timeZone
        formatter.setLocalizedDateFormatFromTemplate("yMMMd")
        return days.map { day in
            let dateLabel = parser.date(from: day.date).map(formatter.string(from:)) ?? day.date
            let costUSD = tokensOnly ? nil : day.costUSD.flatMap { $0 >= 0 ? $0 : nil }
            let tokenCount = day.totalTokens.flatMap { $0 >= 0 ? $0 : nil }
            let convertedCost = costUSD.map(convertedValue)
            let hoverDetail: InlineUsageDashboardModel.HoverDetail? = if costUSD != nil || tokenCount != nil || day
                .incompleteRequestCount > 0
            {
                .init(
                    dateLabel: dateLabel,
                    cost: convertedCost,
                    tokenCount: tokenCount,
                    currencyCode: displayCurrencyCode,
                    incompleteRequestCount: day.incompleteRequestCount,
                    tokensOnly: tokensOnly)
            } else {
                nil
            }
            return InlineUsageDashboardModel.Point(
                id: day.date,
                label: Self.shortDayLabel(day.date),
                value: tokensOnly ? tokenCount.map(Double.init) : convertedCost,
                accessibilityValue: hoverDetail?.summary ?? "\(dateLabel): \(L("Unknown"))",
                hoverDetail: hoverDetail)
        }
    }

    private static func inlineCostHistoryDayKey(_ date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0)
    }

    private static func shortModelName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 26 else { return trimmed }
        return String(trimmed.prefix(25)) + "…"
    }

    private static func topCostModel(from entries: [CostUsageDailyReport.Entry]) -> String? {
        guard entries.allSatisfy({
            $0.incompleteRequestCount == 0
                && $0.coverageCounts.unpriced == 0
                && $0.coverageCounts.unmetered == 0
        }) else { return nil }
        var scores: [String: (cost: Double, tokens: Int)] = [:]
        for entry in entries {
            for model in entry.modelBreakdowns ?? [] {
                var score = scores[model.modelName] ?? (0, 0)
                score.cost += model.costUSD ?? 0
                let addition = score.tokens.addingReportingOverflow(model.totalTokens ?? 0)
                guard !addition.overflow else { return nil }
                score.tokens = addition.partialValue
                scores[model.modelName] = score
            }
        }
        return scores.max {
            if $0.value.cost == $1.value.cost {
                return $0.value.tokens < $1.value.tokens
            }
            return $0.value.cost < $1.value.cost
        }?.key
    }
}

struct InlineUsageDashboardContent: View {
    let model: InlineUsageDashboardModel
    var showsChart = true
    @Environment(\.menuItemHighlighted) private var isHighlighted

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            self.kpis
            if self.showsChart, !self.model.points.isEmpty {
                MiniUsageBars(model: self.model)
                    .frame(height: 58)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(self.model.accessibilityLabel)
            }
            if !self.model.quotaWindows.isEmpty {
                self.quotaWindows
            }
            self.detailLines
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var kpis: some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(minimum: 118), alignment: .leading),
                GridItem(.flexible(minimum: 100), alignment: .leading),
            ],
            alignment: .leading,
            spacing: 6)
        {
            ForEach(Array(self.model.kpis.enumerated()), id: \.offset) { _, kpi in
                KPIBlock(kpi: kpi)
            }
        }
    }

    private var quotaWindows: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Recent windows"))
                .font(.caption2)
                .foregroundStyle(MenuHighlightStyle.secondary(self.isHighlighted))
            ForEach(self.model.quotaWindows) { window in
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(window.title)
                            .font(.caption)
                            .foregroundStyle(MenuHighlightStyle.primary(self.isHighlighted))
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(window.value)
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(MenuHighlightStyle.primary(self.isHighlighted))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .monospacedDigit()
                    }
                    if let note = window.note {
                        Text(note)
                            .font(.caption2)
                            .foregroundStyle(MenuHighlightStyle.secondary(self.isHighlighted))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(window.range)
                        .font(.caption2)
                        .foregroundStyle(MenuHighlightStyle.secondary(self.isHighlighted))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var detailLines: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(self.model.detailLines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.caption)
                    .foregroundStyle(MenuHighlightStyle.secondary(self.isHighlighted))
                    .lineLimit(1)
            }
        }
    }

    private struct KPIBlock: View {
        let kpi: InlineUsageDashboardModel.KPI
        @Environment(\.menuItemHighlighted) private var isHighlighted

        var body: some View {
            VStack(alignment: .leading, spacing: 1) {
                Text(self.kpi.title)
                    .font(.caption2)
                    .foregroundStyle(MenuHighlightStyle.secondary(self.isHighlighted))
                    .fixedSize(horizontal: false, vertical: true)
                Text(self.kpi.value)
                    .font(self.kpi.emphasis ? .headline : .subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(MenuHighlightStyle.primary(self.isHighlighted))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private struct MiniUsageBars: View {
        let model: InlineUsageDashboardModel
        @Environment(\.menuItemHighlighted) private var isHighlighted
        @Environment(\.menuUsageBarSelection) private var injectedSelection
        @State private var selectedPointID: String?

        var body: some View {
            let scale = UsageChartScale(values: self.model.points.compactMap(\.value))
            let selection = self.injectedSelection ?? self.$selectedPointID
            let selectedID = selection.wrappedValue
            let hoverDetail = self.model.points.first { $0.id == selectedID }?.hoverDetail
            VStack(alignment: .trailing, spacing: 2) {
                if let currencyCode = self.model.currencyCode {
                    let scaleLabel = scale.maximum > 0
                        ? UsageFormatter.compactCurrencyString(scale.maximum, currencyCode: currencyCode)
                        : " "
                    Text(hoverDetail?.summary ?? scaleLabel)
                        .font(.caption2)
                        .foregroundStyle(MenuHighlightStyle.secondary(self.isHighlighted))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                        .allowsTightening(true)
                        .frame(maxWidth: .infinity, alignment: hoverDetail == nil ? .trailing : .leading)
                        .opacity(hoverDetail != nil || scale.maximum > 0 ? 1 : 0)
                        .accessibilityHidden(hoverDetail != nil)
                }
                MenuUsageBarStrip(
                    points: self.model.points.map(\.menuUsageBarPoint),
                    baseColor: self.model.chartColor,
                    selection: selection)
            }
        }
    }
}
