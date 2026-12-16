import CodexBarCore
import SwiftUI

extension UsageMenuCardView.Model {
    /// Resolves the displayed primary percentage/reset through the provider's binding quotas.
    /// Primary-owned detail text remains sourced from the raw primary window.
    static func bindingQuotaProjection(
        input: Input,
        primary: RateWindow,
        snapshot: UsageSnapshot) -> RateWindowBindingQuotaProjection?
    {
        let lanes = ProviderDescriptorRegistry.descriptor(for: input.provider)
            .presentation.primaryBindingQuotaLanes
        let bindingWindows = lanes.compactMap { lane -> RateWindow? in
            switch lane {
            case .primary: nil
            case .secondary: snapshot.secondary
            case .tertiary: snapshot.tertiary
            }
        }
        return RateWindow.bindingQuotaProjection(
            primary: primary,
            bindingLanes: bindingWindows,
            now: input.now)
    }

    struct PaceDetail {
        let leftLabel: String
        let rightLabel: String?
        let pacePercent: Double?
        let paceOnTop: Bool
        /// True only for text produced by a pace calculation. Defaults to false
        /// so provider-owned text sharing the detail slot is preserved.
        var isPaceDerived = false
    }

    struct PrimaryMetricPresentation {
        var statusText: String?
        var resetText: String?
        var detailText: String?
        var detailLeft: String?
        var detailRight: String?
        var pacePercent: Double?
        var paceOnTop = true
        var detailIsPaceDerived = false
    }

    static func applyPrimaryQuotaPresentation(
        _ presentation: inout PrimaryMetricPresentation,
        input: Input,
        primary: RateWindow)
    {
        let policy = Self.menuCardPresentation(for: input.provider)
        guard let detail = self.trimmedResetDescription(primary) else { return }
        switch policy.primaryDescriptionPlacement {
        case .reset:
            presentation.resetText = detail
        case .detailLeft:
            presentation.detailLeft = detail
        case .detail:
            presentation.detailText = detail
        case .standard:
            break
        }
    }

    static func applyPrimaryBalancePresentation(
        _ presentation: inout PrimaryMetricPresentation,
        input: Input,
        primary: RateWindow)
    {
        let policy = Self.menuCardPresentation(for: input.provider)
        if policy.showsPrimaryBalanceDescription,
           let detail = nonEmptyResetDescription(primary)
        {
            presentation.detailText = detail
        }
        switch policy.primaryDetailKind {
        case .poeBalance:
            presentation.detailText = Self.poeBalanceDetailText(input: input) ?? presentation.detailText
        case .kiroCredits:
            if let remaining = input.snapshot?.detailRow(label: "Credits left")?.value,
               let total = input.snapshot?.detailRow(label: "Credits total")?.value,
               total != "0"
            {
                presentation.detailText = String(format: L("%@ of %@ credits left"), remaining, total)
            }
        case .none, .requestQuota:
            break
        }
        if policy.clearsPrimaryReset {
            presentation.resetText = nil
        }
    }

    static func applyPrimaryResetPresentation(
        _ presentation: inout PrimaryMetricPresentation,
        input: Input,
        primary: RateWindow)
    {
        let policy = Self.menuCardPresentation(for: input.provider)
        if policy.usesRawPrimaryResetDescription {
            presentation.resetText = primary.resetDescription
        }
        if policy.hidesPrimaryResetWithoutDate, primary.resetsAt == nil {
            presentation.resetText = nil
        }
    }

    static func applyPrimaryPacePresentation(
        _ presentation: inout PrimaryMetricPresentation,
        input: Input,
        primary: RateWindow)
    {
        let policy = Self.menuCardPresentation(for: input.provider)
        if let paceDetail = sessionPaceDetail(
            provider: input.provider,
            window: primary,
            now: input.now,
            showUsed: input.usageBarsShowUsed)
        {
            self.apply(paceDetail, to: &presentation)
        }
        if policy.usesAbacusPace {
            presentation.detailText = Self.nonEmptyResetDescription(primary) ?? presentation.detailText
            if primary.resetsAt == nil {
                presentation.resetText = nil
            }
            if let paceDetail = Self.weeklyPaceDetail(
                provider: input.provider,
                window: primary,
                now: input.now,
                pace: input.weeklyPace,
                showUsed: input.usageBarsShowUsed)
            {
                Self.apply(paceDetail, to: &presentation)
            }
        } else if let paceDetail = Self.resetWindowPaceDetail(
            window: primary,
            input: input,
            pace: policy.resetWindowUsesWeeklyPace ? input.weeklyPace : nil)
        {
            Self.apply(paceDetail, to: &presentation)
        }
    }

    static func applyPrimaryFinalOverrides(
        _ presentation: inout PrimaryMetricPresentation,
        input: Input,
        primary: RateWindow)
    {
        let policy = Self.menuCardPresentation(for: input.provider)
        // Legacy request-based Cursor plans surface the raw used/limit quota on its own line.
        if case .requestQuota = policy.primaryDetailKind,
           let quota = input.snapshot?.detailRow(label: "Request quota")?.value
        {
            presentation.detailText = "\(L("Request quota")): \(quota)"
        }
        if policy.usesSyntheticRollingRegen,
           let regen = Self.syntheticRollingRegenDetail(
               window: primary,
               now: input.now,
               showUsed: input.usageBarsShowUsed)
        {
            presentation.resetText = regen.resetText
            Self.apply(regen.pace, to: &presentation)
        }
        // Provider-specific by design: DeepSeek's balance description is provider-owned copy localized here.
        if input.provider == .deepseek, let detail = presentation.detailText {
            presentation.detailText = Self.localizedDeepSeekBalanceDescription(detail)
        }
        if policy.movesPrimaryDetailToStatus(snapshot: input.snapshot) {
            presentation.statusText = presentation.detailText
            presentation.detailText = nil
        }
    }

    private static func apply(_ paceDetail: PaceDetail, to presentation: inout PrimaryMetricPresentation) {
        presentation.detailLeft = paceDetail.leftLabel
        presentation.detailRight = paceDetail.rightLabel
        presentation.pacePercent = paceDetail.pacePercent
        presentation.paceOnTop = paceDetail.paceOnTop
        presentation.detailIsPaceDerived = paceDetail.isPaceDerived
    }

    private static func nonEmptyResetDescription(_ window: RateWindow) -> String? {
        self.trimmedResetDescription(window) == nil ? nil : window.resetDescription
    }

    private static func trimmedResetDescription(_ window: RateWindow) -> String? {
        guard let detail = window.resetDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
              !detail.isEmpty
        else { return nil }
        return detail
    }

    private static func redactedMetricDetail(_ detail: String?, provider: UsageProvider, metricID: String) -> String? {
        guard let detail else { return nil }
        guard provider == .litellm,
              metricID == "secondary",
              detail.hasPrefix("Team "),
              let separator = detail.range(of: ": ", options: .backwards)
        else {
            return PersonalInfoRedactor.redactEmails(in: detail, isEnabled: true)
        }
        return PersonalInfoRedactor.redactEmails(in: "\(L("Team"))\(detail[separator.lowerBound...])", isEnabled: true)
    }

    static func blockingQuotaMetrics(_ metrics: [Metric], input: Input, snapshot: UsageSnapshot) -> [Metric] {
        guard let policy = menuCardPresentation(for: input.provider).blockingQuota,
              let blocker = snapshot.extraRateWindows?.first(where: { $0.id == policy.windowID && $0.usageKnown })
        else { return metrics }
        return metrics.map { metric in
            let window: RateWindow? = switch metric.id {
            case "primary": snapshot.primary
            case "secondary": snapshot.secondary
            case "tertiary": snapshot.tertiary
            default: snapshot.extraRateWindows?.first { $0.id == metric.id && $0.usageKnown }?.window
            }
            guard let window, !window.isSyntheticPlaceholder,
                  let projection = RateWindow.bindingQuotaProjection(
                      primary: window, bindingLanes: [blocker.window], now: input.now)
            else { return metric }
            var blocked = metric
            blocked.percent = input.usageBarsShowUsed ? projection.usedPercent : 100 - projection.usedPercent
            blocked.statusText = L(policy.message)
            // The blocking quota's own row owns its reset; shorter resets cannot restore access.
            blocked.resetText = nil
            blocked.detailText = nil
            blocked.detailLeftText = nil
            blocked.detailRightText = nil
            blocked.pacePercent = nil
            blocked.sessionEquivalentDetail = nil
            return blocked
        }
    }

    /// Clear only pace fields, preserving unrelated quota and workday decorations.
    static func paceGatedMetrics(_ metrics: [Metric], paceVisible: Bool) -> [Metric] {
        guard !paceVisible else { return metrics }
        return metrics.map { metric in
            var result = metric
            // Provider-owned balance and reset text shares these slots with pace forecasts.
            if metric.detailIsPaceDerived {
                result.detailLeftText = nil
                result.detailRightText = nil
            }
            result.pacePercent = nil
            result.sessionEquivalentDetail = nil
            return result
        }
    }

    static func redactedMetrics(
        _ metrics: [Metric],
        provider: UsageProvider,
        hidePersonalInfo: Bool) -> [Metric]
    {
        guard hidePersonalInfo else { return metrics }
        return metrics.map { metric in
            var result = metric
            result.title = PersonalInfoRedactor.redactEmails(in: metric.title, isEnabled: true) ?? metric.title
            result.statusText = PersonalInfoRedactor.redactEmails(in: metric.statusText, isEnabled: true)
            result.resetText = PersonalInfoRedactor.redactEmails(in: metric.resetText, isEnabled: true)
            result.detailText = Self.redactedMetricDetail(metric.detailText, provider: provider, metricID: metric.id)
            result.detailLeftText = PersonalInfoRedactor.redactEmails(in: metric.detailLeftText, isEnabled: true)
            result.detailRightText = PersonalInfoRedactor.redactEmails(in: metric.detailRightText, isEnabled: true)
            return result
        }
    }

    static func usageNotes(input: Input) -> [String] {
        let subscriptionNotes = self.subscriptionMetadataNotes(snapshot: input.snapshot, provider: input.provider)

        if input.provider == .kiro {
            return self.kiroUsageNotes(input: input) + subscriptionNotes
        }

        if input.provider == .kilo {
            var notes = Self.kiloLoginDetails(snapshot: input.snapshot)
            let resolvedSource = input.sourceLabel?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if input.kiloAutoMode,
               resolvedSource == "cli",
               !notes.contains(where: { $0.caseInsensitiveCompare("Using CLI fallback") == .orderedSame })
            {
                notes.append(L("Using CLI fallback"))
            }
            return notes + subscriptionNotes
        }

        if input.provider == .mimo, input.snapshot != nil {
            return Self.mimoUsageNotes(input: input, subscriptionNotes: subscriptionNotes)
        }

        if input.provider == .claude, input.snapshot?.dataConfidence == .percentOnly {
            // Both CLI scraping and restored history carry percentages without full usage detail.
            return [L("claude_limited_usage_detail")] + subscriptionNotes
        }

        // Provider-specific by design: OpenCode Go local quota windows need an explicit authority warning.
        if input.provider == .opencodego, input.snapshot?.dataConfidence == .estimated {
            return [L("Quota estimated from local usage history")] + subscriptionNotes
        }

        // Provider-specific by design: Muse browser-team quotas come from a user-selected dev.meta.ai team.
        if input.provider == .muse, input.snapshot?.dataConfidence == .estimated {
            return [L("Quota from the selected dev.meta.ai browser team")] + subscriptionNotes
        }

        return self.apiProviderUsageNotes(input: input) + subscriptionNotes
    }

    var isOverviewErrorOnly: Bool {
        self.subtitleStyle == .error && !self.hasUsageContent &&
            self.creditsRemaining == nil && self.providerCost == nil && self.tokenUsage == nil
    }

    var hasUsageContent: Bool {
        self.hasUsageContentAboveCloudCredits || self.openAIAPIUsage != nil ||
            self.cloudCredits != nil || self.placeholder != nil
    }

    /// The cloud-credit row only needs a divider when another usage row is drawn before it.
    var hasUsageContentAboveCloudCredits: Bool {
        self.hasUsageRows || self.inlineUsageDashboard != nil
    }

    private var hasUsageRows: Bool {
        !self.metrics.isEmpty || !self.usageNotes.isEmpty || !self.providerDetails.isEmpty ||
            self.throughput != nil || self.limitResetCredits != nil
    }

    func showsOverviewSupplementalContent(compact: Bool) -> Bool {
        !compact || self.metrics.isEmpty
    }

    var creditsOnlyInlineUsageDashboard: Bool {
        self.creditsText != nil && self.inlineUsageDashboard != nil && !self.hasUsageRows &&
            self.openAIAPIUsage == nil && self.cloudCredits == nil && self.placeholder == nil
    }

    var usesStackedDetailLayout: Bool {
        !self.metrics.isEmpty ||
            self.creditsText != nil ||
            self.limitResetCredits != nil ||
            self.cloudCredits != nil ||
            self.providerCost != nil ||
            self.tokenUsage != nil
    }

    func hasCompatibleTrackedLayout(with candidate: Self) -> Bool {
        self.hasCompatibleTrackedLayoutIgnoringMetrics(with: candidate) &&
            self.metrics.elementsEqual(candidate.metrics, by: Self.hasCompatibleMetricLayout)
    }

    func hasCompatibleTrackedMetricSubset(of candidate: Self) -> Bool {
        guard self.metrics.count < candidate.metrics.count,
              self.hasCompatibleTrackedLayoutIgnoringMetrics(with: candidate)
        else {
            return false
        }
        return self.metrics.allSatisfy { metric in
            candidate.metrics.contains { Self.hasCompatibleMetricLayout(metric, $0) }
        }
    }

    private func hasCompatibleTrackedLayoutIgnoringMetrics(with candidate: Self) -> Bool {
        guard self.provider == candidate.provider,
              self.accountIdentityFingerprint == candidate.accountIdentityFingerprint,
              self.usageNotes == candidate.usageNotes,
              self.throughput?.summaryLine == candidate.throughput?.summaryLine,
              self.throughput?.presentation?.action == candidate.throughput?.presentation?.action,
              self.throughput?.presentation?.limitLine == candidate.throughput?.presentation?.limitLine,
              self.providerDetails == candidate.providerDetails,
              (self.openAIAPIUsage == nil) == (candidate.openAIAPIUsage == nil),
              self.creditsShowProgress == candidate.creditsShowProgress,
              self.hasCompatibleCreditsLayout(with: candidate),
              self.creditsHintText == candidate.creditsHintText,
              // The hosted section has a fixed shape. Count and expiry strings can update in place.
              (self.limitResetCredits == nil) == (candidate.limitResetCredits == nil),
              Self.hasCompatibleProviderCostLayout(self.cloudCredits, candidate.cloudCredits),
              self.placeholder == candidate.placeholder,
              Self.hasCompatibleDashboardLayout(self.inlineUsageDashboard, candidate.inlineUsageDashboard)
        else { return false }
        return Self.hasCompatibleProviderCostLayout(self.providerCost, candidate.providerCost) &&
            Self.hasCompatibleTokenUsageLayout(self.tokenUsage, candidate.tokenUsage)
    }

    private static func hasCompatibleMetricLayout(_ current: Metric, _ candidate: Metric) -> Bool {
        current.id == candidate.id &&
            current.title == candidate.title &&
            current.percentStyle == candidate.percentStyle &&
            (current.statusText == nil) == (candidate.statusText == nil) &&
            current.showsBlockedBar == candidate.showsBlockedBar &&
            (current.resetText == nil) == (candidate.resetText == nil) &&
            (current.detailText == nil) == (candidate.detailText == nil) &&
            current.cardStyle == candidate.cardStyle &&
            (candidate.linePresentation(title: candidate.title).metaText == nil ||
                current.linePresentation(title: current.title).metaText != nil)
    }

    private func hasCompatibleCreditsLayout(with candidate: Self) -> Bool {
        guard let currentText = self.creditsText, let candidateText = candidate.creditsText else {
            return self.creditsText == candidate.creditsText
        }
        // Numeric balances render as a fixed single line beside the full-scale label.
        // Multiline workspace balances retain their measured text until the menu reopens.
        guard (self.creditsRemaining == nil) == (candidate.creditsRemaining == nil) else { return false }
        return self.creditsRemaining != nil || currentText == candidateText
    }

    private static func hasCompatibleDashboardLayout(
        _ current: InlineUsageDashboardModel?,
        _ candidate: InlineUsageDashboardModel?) -> Bool
    {
        guard let current, let candidate else { return current == nil && candidate == nil }
        return current.valueStyle == candidate.valueStyle &&
            current.detailLines.count == candidate.detailLines.count &&
            current.kpis.elementsEqual(candidate.kpis) {
                $0.title == $1.title && $0.emphasis == $1.emphasis
            } &&
            current.points.elementsEqual(candidate.points) {
                $0.id == $1.id && $0.label == $1.label
            } &&
            current.quotaWindows.elementsEqual(candidate.quotaWindows) {
                $0.title == $1.title && $0.range == $1.range && $0.note == $1.note
            }
    }

    private static func hasCompatibleProviderCostLayout(
        _ current: ProviderCostSection?,
        _ candidate: ProviderCostSection?) -> Bool
    {
        current?.title == candidate?.title &&
            (current?.percentUsed == nil) == (candidate?.percentUsed == nil) &&
            (current?.percentLine == nil) == (candidate?.percentLine == nil) &&
            (current?.personalSpendLine == nil) == (candidate?.personalSpendLine == nil)
    }

    private static func hasCompatibleTokenUsageLayout(
        _ current: TokenUsageSection?,
        _ candidate: TokenUsageSection?) -> Bool
    {
        current?.comparisonLines.count == candidate?.comparisonLines.count &&
            current?.hintLine == candidate?.hintLine &&
            current?.errorLine == candidate?.errorLine &&
            (current?.meteredLine == nil) == (candidate?.meteredLine == nil)
    }

    /// Bar tint for cards whose latest refresh failed and therefore show the previous measurement.
    static let staleProgressColor = Color(nsColor: .secondaryLabelColor)

    static func progressColor(for provider: UsageProvider) -> Color {
        let branding = ProviderDescriptorRegistry.descriptor(for: provider).branding
        if branding.progressColorStyle == .label {
            return Color(nsColor: .labelColor)
        }

        return Self.inlineDashboardBarColor(for: provider)
    }

    static func rateWindowLabels(
        input: Input,
        snapshot: UsageSnapshot) -> (primary: String, secondary: String, tertiary: String, showsTertiary: Bool)
    {
        lazy var labels = ProviderDescriptorRegistry.descriptor(for: input.provider).presentation
            .rateWindowLabels(metadata: input.metadata, snapshot: snapshot, now: input.now)
        if input.provider == .factory, snapshot.tertiary != nil {
            return (L("5-hour"), L("Weekly"), L("Monthly"), true)
        }
        // Legacy request-based Cursor plans track a request quota, not the token-based "Total" pool.
        let primaryLabel = if input.provider == .cursor, snapshot.detailRow(label: "Request quota") != nil {
            "Requests"
        } else if input.provider == .grok {
            GrokProviderDescriptor.displayLabel(window: snapshot.primary, now: input.now) ?? input.metadata.sessionLabel
        } else if input.provider == .doubao {
            DoubaoProviderDescriptor.primaryLabel(window: snapshot.primary) ?? input.metadata.sessionLabel
        } else if input.provider == .sub2api {
            Sub2APIProviderDescriptor.primaryLabel(snapshot: snapshot) ?? input.metadata.sessionLabel
        } else if input.provider == .amp {
            AmpProviderDescriptor.primaryLabel(snapshot: snapshot) ?? input.metadata.sessionLabel
        } else if input.provider == .alibabatokenplan {
            AlibabaTokenPlanProviderDescriptor.primaryLabel(window: snapshot.primary) ?? input.metadata.sessionLabel
        } else if input.provider == .ollama {
            OllamaProviderDescriptor.primaryLabel(window: snapshot.primary) ?? input.metadata.sessionLabel
        } else {
            labels.primary
        }
        let secondaryLabel = if input.provider == .amp {
            AmpProviderDescriptor.secondaryLabel(snapshot: snapshot) ?? input.metadata.weeklyLabel
        } else if input.provider == .alibabatokenplan {
            AlibabaTokenPlanProviderDescriptor.secondaryLabel(window: snapshot.secondary) ?? input.metadata.weeklyLabel
        } else if input.provider == .sub2api {
            "Weekly"
        } else {
            labels.secondary
        }
        let tertiaryLabel = input.provider == .sub2api
            ? L("Monthly")
            : input.metadata.opusLabel.map(L) ?? L("Sonnet")
        return (
            localizedSessionQuotaLabel(primaryLabel, windowMinutes: snapshot.primary?.windowMinutes),
            L(secondaryLabel),
            tertiaryLabel,
            input.metadata.supportsOpus)
    }

    static func sub2APILocalizedDetails(_ details: [ProviderDetailSection]) -> [ProviderDetailSection] {
        details.map { section in
            guard section.title == "Usage summary" else { return section }

            do {
                var rows: [ProviderDetailSection.Row] = []
                var consumedLabels: Set<String> = []

                if let balance = section.rows.first(where: { $0.label == "Balance" }) {
                    try rows.append(ProviderDetailSection.Row(
                        label: L("Balance"),
                        value: balance.value,
                        secondaryValue: balance.secondaryValue))
                    consumedLabels.insert(balance.label)
                }

                for period in [
                    (label: "Today", requests: "Today requests", tokens: "Today tokens"),
                    (label: "Total", requests: "All time requests", tokens: "All time tokens"),
                ] {
                    guard let requests = section.rows.first(where: { $0.label == period.requests }),
                          let tokens = section.rows.first(where: { $0.label == period.tokens })
                    else { continue }

                    var secondaryParts = ["\(tokens.value) \(L("tokens"))"]
                    if let cost = tokens.secondaryValue {
                        secondaryParts.append("\(L("Cost")): \(cost)")
                    }
                    try rows.append(ProviderDetailSection.Row(
                        label: L(period.label),
                        value: "\(requests.value) \(L("requests"))",
                        secondaryValue: secondaryParts.joined(separator: " · ")))
                    consumedLabels.formUnion([period.requests, period.tokens])
                }

                rows.append(contentsOf: section.rows.filter { !consumedLabels.contains($0.label) })
                return try ProviderDetailSection(title: L("Usage"), rows: rows, chart: section.chart)
            } catch {
                return section
            }
        }
    }

    static func resetText(
        for window: RateWindow,
        style: ResetTimeDisplayStyle,
        now: Date) -> String?
    {
        UsageFormatter.resetLine(for: window, style: style, now: now)
    }

    static func placeholder(input: Input) -> String? {
        if self.shouldShowRateLimitsUnavailablePlaceholder(input: input) {
            return L("Limits not available")
        }

        if input.snapshot == nil, input.uncappedMonthlyCreditsUsed == nil, !input.isRefreshing, input.lastError == nil {
            return self.hasLocalCodexTokenUsage(input) ? nil : L("No usage yet")
        }

        return nil
    }

    static func lastError(input: Input) -> String? {
        guard let lastError = input.lastError?.trimmingCharacters(in: .whitespacesAndNewlines),
              !lastError.isEmpty
        else {
            return nil
        }
        // Local Codex session costs are independent from OAuth, CLI quota, and OpenAI web
        // dashboard access. Do not present a failed account-level quota fetch as a failure of
        // a valid local API-key ledger.
        if input.codexLocalSessionCostLedgerEnabled,
           self.hasLocalCodexTokenUsage(input),
           lastError.localizedCaseInsensitiveContains("Codex usage is temporarily unavailable")
        {
            return nil
        }
        if self.shouldShowRateLimitsUnavailablePlaceholder(input: input, lastError: lastError) {
            return nil
        }
        if self.hasCodexCreditOrRateMeters(input),
           UsageError.isNoRateLimitsFoundDescription(lastError)
           || ClaudeStatusProbe.isSubscriptionQuotaUnavailableDescription(lastError)
        {
            return nil
        }
        return lastError
    }

    static func dashboardHint(error: String?) -> String? {
        guard let error, !error.isEmpty else { return nil }
        return error
    }

    private static func mimoUsageNotes(input: Input, subscriptionNotes: [String]) -> [String] {
        let source = input.sourceLabel?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard source != "local", source != "api" else { return [] }
        return [
            L("Balance updates in near-real time (up to 5 min lag)"),
            L("Daily billing data finalizes at 07:00 UTC"),
        ] + subscriptionNotes
    }

    static func subscriptionMetadataNotes(snapshot: UsageSnapshot?, provider: UsageProvider) -> [String] {
        guard let snapshot,
              let date = snapshot.subscriptionRenewsAt ?? snapshot.subscriptionExpiresAt else { return [] }
        let renews = snapshot.subscriptionRenewsAt != nil
        let dateOnly = renews ? snapshot.subscriptionRenewsAtIsDateOnly : snapshot.subscriptionExpiresAtIsDateOnly
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.timeZone = dateOnly ? TimeZone(secondsFromGMT: 0) : self.subscriptionDateTimeZone(provider: provider)
        formatter.setLocalizedDateFormatFromTemplate("MMM d, yyyy")
        return [String(format: renews ? L("Plan renews: %@") : L("Plan expires: %@"), formatter.string(from: date))]
    }

    private static func subscriptionDateTimeZone(provider: UsageProvider) -> TimeZone {
        switch provider {
        case .minimax:
            TimeZone(identifier: "Asia/Shanghai") ?? .current
        default:
            .current
        }
    }

    private static func poeBalanceDetailText(input: Input) -> String? {
        guard input.provider == .poe else { return nil }
        return MenuBarLayoutBalanceResolver.balance(provider: input.provider, snapshot: input.snapshot)
    }

    private static func hasLocalCodexTokenUsage(_ input: Input) -> Bool {
        input.provider == .codex &&
            input.tokenCostUsageEnabled &&
            self.tokenUsageSnapshot(input: input) != nil
    }

    private static func shouldShowRateLimitsUnavailablePlaceholder(input: Input, lastError: String? = nil) -> Bool {
        let currentError = lastError ?? input.lastError
        if let currentError = currentError?.trimmingCharacters(in: .whitespacesAndNewlines),
           !currentError.isEmpty,
           !UsageError.isNoRateLimitsFoundDescription(currentError),
           !ClaudeStatusProbe.isSubscriptionQuotaUnavailableDescription(currentError)
        {
            return false
        }
        guard !self.hasCodexCreditOrRateMeters(input) else { return false }
        return input.limitsAvailability?.isUnavailable == true || UsageLimitsAvailability.resolve(
            provider: input.provider,
            snapshot: input.snapshot,
            account: input.account,
            lastErrorDescription: currentError).isUnavailable
    }

    private static func hasCodexCreditOrRateMeters(_ input: Input) -> Bool {
        if let lanes = input.codexProjection?.displayedRateLanes(
            showOptionalCreditsAndExtraUsage: input.showOptionalCreditsAndExtraUsage),
            !lanes.isEmpty
        {
            return true
        }
        guard input.showOptionalCreditsAndExtraUsage else { return false }
        return input.credits?.codexCreditLimit != nil || input.uncappedMonthlyCreditsUsed != nil
    }

    static func sessionPaceDetail(
        provider: UsageProvider,
        window: RateWindow,
        now: Date,
        showUsed: Bool) -> PaceDetail?
    {
        guard let detail = UsagePaceText.sessionDetail(provider: provider, window: window, now: now) else { return nil }
        return self.paceDetail(detail, window: window, showUsed: showUsed)
    }

    static func weeklyPaceDetail(
        provider: UsageProvider,
        window: RateWindow,
        now: Date,
        pace: UsagePace?,
        showUsed: Bool) -> PaceDetail?
    {
        guard let pace, window.remainingPercent > 0 else { return nil }
        let detail = UsagePaceText.weeklyDetail(provider: provider, pace: pace, now: now)
        return self.paceDetail(detail, window: window, showUsed: showUsed)
    }

    private static func paceDetail(
        _ detail: UsagePaceText.WeeklyDetail,
        window: RateWindow,
        showUsed: Bool) -> PaceDetail?
    {
        guard detail.expectedUsedPercent.isFinite, window.usedPercent.isFinite else { return nil }
        let expectedPercent = showUsed ? detail.expectedUsedPercent : (100 - detail.expectedUsedPercent)
        return PaceDetail(
            leftLabel: detail.leftLabel,
            rightLabel: detail.rightLabel,
            pacePercent: detail.stage == .onTrack ? nil : expectedPercent,
            paceOnTop: window.usedPercent <= detail.expectedUsedPercent,
            isPaceDerived: true)
    }

    static func standardWeeklyPace(input: Input, window: RateWindow) -> UsagePace? {
        input.weeklyPace ?? self.computedWeeklyPace(input: input, window: window)
    }

    private static func computedWeeklyPace(input: Input, window: RateWindow, pace: UsagePace? = nil) -> UsagePace? {
        let pace = pace ?? UsagePace.weekly(
            window: window,
            now: input.now,
            defaultWindowMinutes: 10080,
            workDays: input.workDaysPerWeek)
        guard let pace else { return nil }
        return pace.expectedUsedPercent >= 3 || pace.etaSeconds == 0 ? pace : nil
    }

    static func resetWindowPaceDetail(
        window: RateWindow,
        input: Input,
        pace: UsagePace? = nil) -> PaceDetail?
    {
        let capability = ProviderDescriptorRegistry.descriptor(for: input.provider).pace
        guard capability.supportsResetWindowPace(window: window, now: input.now),
              window.remainingPercent > 0
        else { return nil }
        // Resolve the monthly sentinel to the actual calendar cycle before scoring pace.
        let paceWindow = capability.resolvedResetWindowForPace(window)
        // Only reuse a caller's raw-window pace when the duration is unchanged.
        let reusablePace = paceWindow.windowMinutes == window.windowMinutes ? pace : nil
        return Self.weeklyPaceDetail(
            provider: input.provider,
            window: paceWindow,
            now: input.now,
            pace: Self.computedWeeklyPace(input: input, window: paceWindow, pace: reusablePace),
            showUsed: input.usageBarsShowUsed)
    }

    static func antigravityMetrics(input: Input, snapshot: UsageSnapshot) -> [Metric] {
        let percentStyle: PercentStyle = input.usageBarsShowUsed ? .used : .left
        let extra = Self.extraRateWindowMetrics(snapshot: snapshot, input: input, percentStyle: percentStyle)
        if snapshot.extraRateWindows?
            .contains(where: { AntigravityStatusSnapshot.isQuotaSummaryWindowID($0.id) }) == true
        {
            // The documented CLI reports enabled allowances. Passive statusLine keeps compact idle filtering.
            guard !input.showsAllUsageLanes, input.sourceLabel != "cli" else { return extra }
            let idleIDs = AntigravityQuotaFamilyVisibility.idleWindowIDs(in: snapshot)
            return idleIDs.isEmpty ? extra : extra.filter { !idleIDs.contains($0.id) }
        }

        var metrics: [Metric] = []
        func append(_ window: RateWindow?, id: String, title: @autoclosure () -> String) {
            guard let window else { return }
            let pace = Self.antigravityMetricPaceDetail(window: window, input: input)
            metrics.append(Metric(
                id: id,
                title: title(),
                percent: Self.clamped(input.usageBarsShowUsed ? window.usedPercent : window.remainingPercent),
                percentStyle: percentStyle,
                resetText: Self.resetText(for: window, style: input.resetTimeDisplayStyle, now: input.now),
                detailText: nil,
                detailLeftText: pace?.leftLabel,
                detailRightText: pace?.rightLabel,
                pacePercent: pace?.pacePercent,
                detailIsPaceDerived: pace?.isPaceDerived ?? false,
                paceOnTop: pace?.paceOnTop ?? true))
        }
        append(snapshot.primary, id: "primary", title: L(input.metadata.sessionLabel))
        append(snapshot.secondary, id: "secondary", title: L(input.metadata.weeklyLabel))
        if input.metadata.supportsOpus {
            append(snapshot.tertiary, id: "tertiary", title: input.metadata.opusLabel.map(L) ?? L("Gemini Flash"))
        }
        return metrics + extra
    }

    static func extraRateWindowMetrics(
        snapshot: UsageSnapshot,
        input: Input,
        percentStyle: PercentStyle) -> [Metric]
    {
        var extraRateWindows = snapshot.extraRateWindows ?? []
        if input.provider == .claude, input.showOptionalCreditsAndExtraUsage,
           MenuBarMetricWindowResolver.claudeSpendLimitWindow(snapshot: snapshot) != nil,
           let spend = snapshot.claudeMonthlySpendWindow
        {
            extraRateWindows.append(spend)
        }
        let menuCard = Self.menuCardPresentation(for: input.provider)
        // Codex additional limits (e.g. Codex Spark) are optional extra usage and follow the
        // "optional credits and extra usage" setting. Other providers' extra windows (Antigravity
        // per-model quotas, Factory core windows, etc.) are core data and must always render.
        if input.provider == .codex, !input.showOptionalCreditsAndExtraUsage {
            return []
        }
        if input.provider == .copilot, !input.copilotBudgetExtrasEnabled {
            return []
        }
        var visibleRateWindows = if input.provider == .codex, !input.codexSparkUsageVisible {
            extraRateWindows.filter { !Self.isCodexSparkRateWindow($0) }
        } else {
            extraRateWindows
        }
        if input.provider == .claude,
           !input.showOptionalCreditsAndExtraUsage || !input.claudeDailyRoutinesUsageVisible
        {
            visibleRateWindows.removeAll { $0.id == "claude-routines" }
        }
        return visibleRateWindows.map { namedWindow in
            let window = namedWindow.window
            let paceDetail = Self.extraRateWindowPaceDetail(window: window, input: input)
            let usageKnown = namedWindow.usageKnown
            let usesResetDetail = menuCard.extraRateWindowShowsResetDescriptionAsDetail(namedWindow)
            let resetText = usesResetDetail && window.resetsAt == nil
                ? nil
                : Self.extraRateWindowResetText(namedWindow: namedWindow, input: input)
            let detailText: String? = if namedWindow.id == "claude-extra-usage" {
                Self.providerCostSection(
                    cost: snapshot.providerCost,
                    style: .claude,
                    preferredCurrencyCode: input.preferredCurrencyCode).map {
                    [$0.spendLine, $0.balanceLine].compactMap(\.self).joined(separator: " · ")
                }
            } else if usesResetDetail {
                window.resetDescription
            } else {
                nil
            }
            let statusText: String? = if usageKnown {
                nil
            } else if let resetText {
                "\(L("Unavailable")) - \(resetText)"
            } else {
                L("Unavailable")
            }
            // Provider-specific by design: Claude's canonical scoped title remains stable outside the menu.
            let title = if input.provider == .claude, namedWindow.id.hasPrefix("claude-weekly-scoped-") {
                String(format: L("%@ weekly"), namedWindow.title.replacingOccurrences(
                    of: #"\s+only\s*$"#, with: "", options: [.regularExpression, .caseInsensitive]))
            } else if input.provider == .doubao, namedWindow.id.contains("-team-") {
                "\(L(namedWindow.title)) (\(L("Team")))"
            } else {
                L(namedWindow.title)
            }
            // Provider-specific by design: Kiro overage remaining copy is unique to that extra window.
            let detailLeftText: String? = if usageKnown {
                Self.kiroOverageRemainingDetail(
                    snapshot: snapshot,
                    namedWindow: namedWindow,
                    provider: input.provider)
                    ?? paceDetail?.leftLabel
            } else {
                nil
            }
            var metric = Metric(
                id: namedWindow.id,
                title: title,
                percent: Self.clamped(input.usageBarsShowUsed ? window.usedPercent : window.remainingPercent),
                percentStyle: percentStyle,
                statusText: statusText,
                resetText: usageKnown ? resetText : nil,
                detailText: usageKnown ? detailText : nil,
                detailLeftText: detailLeftText,
                detailRightText: usageKnown ? paceDetail?.rightLabel : nil,
                pacePercent: usageKnown ? paceDetail?.pacePercent : nil,
                detailIsPaceDerived: paceDetail?.isPaceDerived ?? false,
                paceOnTop: paceDetail?.paceOnTop ?? true,
                sessionEquivalentDetail: usageKnown
                    ? Self.sessionEquivalentDetail(
                        input: input,
                        weeklyWindow: window,
                        weeklyWindowID: namedWindow.id)
                    : nil)
            if input.provider == .antigravity, !usageKnown, namedWindow.isBlockedByWeeklyLimit {
                metric.statusText = L("Weekly limit reached")
                metric.showsBlockedBar = true
            }
            if namedWindow.id == "claude-extra-usage", snapshot.providerCost?.resetsAt == nil {
                metric.helpText = L("cost_reset_inferred_tooltip", "Claude")
            }
            return metric
        }
    }

    private static func isCodexSparkRateWindow(_ namedWindow: NamedRateWindow) -> Bool {
        namedWindow.id == CodexAdditionalRateLimitMapper.sparkWindowID ||
            namedWindow.id == CodexAdditionalRateLimitMapper.sparkWeeklyWindowID
    }

    private static func kiroOverageRemainingDetail(
        snapshot: UsageSnapshot,
        namedWindow: NamedRateWindow,
        provider: UsageProvider) -> String?
    {
        guard provider == .kiro, namedWindow.id == "kiro-overage",
              let remaining = snapshot.detailRow(label: "Overage credits left")?.value,
              let capPhrase = snapshot.detailRow(label: "Overage usage")?.secondaryValue,
              capPhrase.hasPrefix("of ")
        else { return nil }
        let total = String(capPhrase.dropFirst(3))
        guard !total.isEmpty else { return nil }
        return String(format: L("%@ of %@ credits left"), remaining, total)
    }

    private static func extraRateWindowResetText(
        namedWindow: NamedRateWindow,
        input: Input) -> String?
    {
        if input.provider == .antigravity,
           namedWindow.window.resetsAt == nil,
           AntigravityStatusSnapshot.isQuotaSummaryWindowID(namedWindow.id)
        {
            return self.antigravityQuotaSummaryResetText(namedWindow.window.resetDescription)
        }
        return self.resetText(
            for: namedWindow.window,
            style: input.resetTimeDisplayStyle,
            now: input.now)
    }

    private static func antigravityQuotaSummaryResetText(_ description: String?) -> String? {
        guard let description = description?.trimmingCharacters(in: .whitespacesAndNewlines),
              !description.isEmpty
        else { return nil }

        if let range = description.range(of: "fully refresh in ", options: .caseInsensitive) {
            var suffix = String(description[range.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            while suffix.last == "." {
                suffix.removeLast()
            }
            guard !suffix.isEmpty else { return description }
            return String(format: L("Resets in %@"), suffix)
        }

        return description
    }

    private static func extraRateWindowPaceDetail(window: RateWindow, input: Input) -> PaceDetail? {
        let provider = input.provider
        if let detail = resetWindowPaceDetail(window: window, input: input) { return detail }
        // Provider-specific by design: extra-window pacing covers Codex, Claude, Antigravity, and Cursor 7-day extras.
        if provider == .claude || provider == .cursor, window.windowMinutes != 10080 {
            return nil
        }
        guard provider == .codex || provider == .claude || provider == .antigravity || provider == .cursor else {
            return nil
        }
        switch window.windowMinutes {
        case 300:
            return self.sessionPaceDetail(
                provider: provider,
                window: window,
                now: input.now,
                showUsed: input.usageBarsShowUsed)
        case 10080:
            return Self.weeklyPaceDetail(
                provider: provider,
                window: window,
                now: input.now,
                pace: Self.computedWeeklyPace(input: input, window: window),
                showUsed: input.usageBarsShowUsed)
        default:
            return nil
        }
    }

    private static func antigravityMetricPaceDetail(
        window: RateWindow,
        input: Input) -> PaceDetail?
    {
        guard input.provider == .antigravity else { return nil }
        if window.windowMinutes == nil {
            return self.sessionPaceDetail(
                provider: input.provider,
                window: window,
                now: input.now,
                showUsed: input.usageBarsShowUsed)
        }
        return self.extraRateWindowPaceDetail(window: window, input: input)
    }

    static func syntheticRegenDetail(
        weekly window: RateWindow,
        cost: ProviderCostSnapshot?,
        now: Date,
        showUsed: Bool) -> (resetText: String, pace: PaceDetail)?
    {
        guard let resetsAt = window.resetsAt else { return nil }
        let nextRegenPercent: Double
        let ticksToFull: Double
        if let percent = window.nextRegenPercent, percent > 0 {
            nextRegenPercent = percent
            ticksToFull = max(0, window.usedPercent) / percent
        } else if let cost, cost.limit > 0, let amount = cost.nextRegenAmount, amount > 0 {
            nextRegenPercent = (amount / cost.limit) * 100
            ticksToFull = max(0, cost.used) / amount
        } else {
            return nil
        }

        let countdown = UsageFormatter.resetCountdownDescription(from: resetsAt, now: now)
        let resetText = String(format: L("Regenerates %@"), countdown)

        let afterNextRegenRemaining = min(100, window.remainingPercent + nextRegenPercent)
        let afterNextRegen = showUsed ? max(0, 100 - afterNextRegenRemaining) : afterNextRegenRemaining
        let suffix = showUsed ? L("used after next regen") : L("after next regen")
        let left = String(format: "%.0f%% %@", afterNextRegen, suffix)
        let right = if ticksToFull <= 0.1 {
            L("Near full")
        } else if ticksToFull < 1.5 {
            L("Full in ~1 regen")
        } else {
            String(format: L("Full in ~%.0f regens"), ceil(ticksToFull))
        }
        return (resetText, PaceDetail(
            leftLabel: left,
            rightLabel: right,
            pacePercent: nil,
            paceOnTop: true,
            isPaceDerived: true))
    }

    static func syntheticRollingRegenDetail(
        window: RateWindow,
        now: Date,
        showUsed: Bool) -> (resetText: String, pace: PaceDetail)?
    {
        self.syntheticRegenDetail(weekly: window, cost: nil, now: now, showUsed: showUsed)
    }
}
