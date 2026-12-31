import AppKit
import CodexBarCore
import SwiftUI

/// SwiftUI card used inside the NSMenu to mirror Apple's rich menu panels.
struct UsageMenuCardView: View {
    struct Model {
        enum PercentStyle: String {
            case left
            case used

            var labelSuffix: String {
                switch self {
                case .left: L("usage_percent_suffix_left")
                case .used: L("usage_percent_suffix_used")
                }
            }

            var accessibilityLabel: String {
                switch self {
                case .left: L("Usage remaining")
                case .used: L("Usage used")
                }
            }
        }

        struct Metric: Identifiable {
            struct LinePresentation: Equatable {
                let title: String
                let percentText: String
                var titleText: String {
                    "\(self.title) \(self.percentText)"
                }

                let resetText: String?
                let metaText: String?
            }

            let id: String
            var title: String
            var percent: Double
            let percentStyle: PercentStyle
            var statusText: String?
            var resetText: String?
            var detailText: String?
            var dailyTargetText: String?
            var detailLeftText: String?
            var detailRightText: String?
            var pacePercent: Double?
            /// True when detailLeftText/detailRightText came from a pace forecast.
            var detailIsPaceDerived = false
            var paceOnTop = true
            var warningMarkerPercents: [Double] = []
            var workdayMarkerPercents: [Double] = []
            var workdayTickAppearance: WorkdayTickAppearance = .subtle
            var sessionEquivalentDetail: UsagePaceText.SessionEquivalentDetail?
            var isSyntheticCreditLane = false
            var retainedMeasurementOverride: Bool?
            var helpText: String?

            static func status(id: String, title: String, text: String, percentStyle: PercentStyle) -> Self {
                Self(id: id, title: title, percent: 0, percentStyle: percentStyle, statusText: text)
            }

            mutating func apply(_ pace: PaceDetail?, usageKnown: Bool = true) {
                guard let pace else { return }
                self.detailIsPaceDerived = pace.isPaceDerived
                self.paceOnTop = pace.paceOnTop
                guard usageKnown else { return }
                self.detailLeftText = pace.leftLabel
                self.detailRightText = pace.rightLabel
                self.pacePercent = pace.pacePercent
            }

            var percentLabel: String {
                UsageFormatter.percentText(self.percent, suffix: self.percentStyle.labelSuffix)
            }

            func linePresentation(title: String) -> LinePresentation {
                let parts = self.metaParts
                return LinePresentation(
                    title: title,
                    percentText: self.percentLabel,
                    resetText: self.resetText,
                    metaText: parts.isEmpty ? nil : parts.joined(separator: " · "))
            }

            var metaParts: [String] {
                [
                    self.detailLeftText,
                    self.detailRightText,
                    self.sessionEquivalentDetail?.leftText,
                    self.sessionEquivalentDetail?.rightText,
                ].compactMap {
                    guard let text = $0?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !text.isEmpty else { return nil }
                    return text
                }
            }
        }

        enum SubtitleStyle {
            case info
            case loading
            case error
        }

        struct TokenUsageSection {
            var isRefreshing = false
            let sessionLine: String
            let monthLine: String
            var meteredLine: String?
            var comparisonLines: [String] = []
            let hintLine: String?
            let errorLine: String?
            let errorCopyText: String?
        }

        struct ProviderCostSection {
            let title: String
            let percentUsed: Double?
            let spendLine: String
            let percentLine: String?
            var balanceLine: String?
            var personalSpendLine: String?
            var dailyTargetText: String?
            var presentation: Presentation = .detail
            var showsInProviderDetails = true
            var percentStyle: PercentStyle = .used
        }

        let provider: UsageProvider
        var providerName: String
        var email: String
        var accountIdentityFingerprint: String?
        let subtitleText: String
        let subtitleStyle: SubtitleStyle
        var lastKnownUsageText: String?
        var usesLiveSubtitle: Bool = false
        let planText: String?
        var planEmphasis: PlanEmphasis = .none
        var metrics: [Metric]
        var usageNotes: [String]
        var subscriptionNotes: [String] = []
        var providerDetails: [ProviderDetailSection] = []
        var detailPaceVisible: Bool = true
        /// Provider-owned titles remain stable when the displayed sections are localized or redacted.
        var providerDetailRawTitles: [String?] = []
        var throughput: ProviderThroughputSection?
        let openAIAPIUsage: OpenAIAPIUsageSnapshot?
        let inlineUsageDashboard: InlineUsageDashboardModel?
        var creditsText: String?
        var creditsRemaining: Double?
        var creditsShowProgress = true
        var creditsProgressPercent: Double?, creditsScaleText: String?
        var creditsHintText: String?
        var creditsHintCopyText: String?
        var limitResetCredits: LimitResetCreditsPresentation?
        var cloudCredits: ProviderCostSection?
        var providerCost: ProviderCostSection?
        let tokenUsage: TokenUsageSection?
        let placeholder: String?
        /// The latest refresh failed, so the bars still show the previous measurement.
        var showsRetainedMeasurement = false
        let progressColor: Color
    }

    let model: Model
    var layoutModel: Model?
    let width: CGFloat
    var planAction: (() -> Void)?
    @Environment(\.menuItemHighlighted) private var isHighlighted
    @Environment(\.menuCardRefreshMonitor) private var refreshMonitor

    static func popupMetricTitle(provider: UsageProvider, metric: Model.Metric) -> String {
        if provider == .openrouter, metric.id == "primary" {
            return L("API key limit")
        }
        return metric.title
    }

    var body: some View {
        let liveModel = self.model.liveModel(using: self.refreshMonitor)
        let hasDetails = liveModel.hasUsageContent || liveModel.usesStackedDetailLayout
        VStack(alignment: .leading, spacing: 0) {
            UsageMenuCardHeaderView(
                model: self.layoutModel ?? self.model,
                planAction: self.planAction)

            if hasDetails {
                Divider()
                    .padding(.top, UsageMenuCardLayout.headerContentSpacing)
                    .padding(.bottom, Self.dividerBottomPadding(for: liveModel))
            }

            if !liveModel.usesStackedDetailLayout {
                liveModel.supplementalContent(stacked: false, highlighted: self.isHighlighted)
            } else {
                let creditsOnly = liveModel.creditsOnlyInlineUsageDashboard
                let hasUsage = liveModel.hasUsageContent && !creditsOnly
                let hasCredits = liveModel.creditsText != nil
                let hasProviderCost = liveModel.providerCost != nil
                let hasCost = liveModel.tokenUsage != nil || hasProviderCost

                VStack(alignment: .leading, spacing: 12) {
                    if hasUsage {
                        UsageMenuCardUsageContentView(
                            model: liveModel,
                            layoutModel: self.layoutModel ?? self.model,
                            showBottomDivider: false)
                    }
                    if hasUsage, hasCredits || hasCost {
                        Divider()
                    }
                    if let credits = liveModel.creditsText {
                        CreditsBarContent(creditsText: credits, model: liveModel)
                    }
                    if creditsOnly, let dashboard = liveModel.inlineUsageDashboard {
                        InlineUsageDashboardContent(model: dashboard)
                    }
                    if hasCredits, hasCost {
                        Divider()
                    }
                    if let providerCost = liveModel.providerCost {
                        ProviderCostContent(
                            section: providerCost,
                            progressColor: liveModel.progressColor)
                    }
                    if hasProviderCost, liveModel.tokenUsage != nil {
                        Divider()
                    }
                    if let tokenUsage = liveModel.tokenUsage {
                        TokenUsageSectionContent(
                            provider: liveModel.provider,
                            tokenUsage: tokenUsage,
                            showsCodexHint: liveModel.inlineUsageDashboard == nil)
                    }
                }
            }
        }
        // AppKit's following separator row adds bottom space to detail cards.
        .cardSection(
            width: self.width,
            top: hasDetails ? UsageMenuCardLayout.sectionTopPadding : UsageMenuCardLayout.headerOnlyVerticalPadding,
            bottom: hasDetails ? UsageMenuCardLayout.sectionBottomPadding : UsageMenuCardLayout
                .headerOnlyVerticalPadding)
    }

    static func dividerBottomPadding(for model: Model) -> CGFloat {
        if model.usesStackedDetailLayout, model.hasUsageContent {
            return UsageMenuCardLayout.postHeaderDividerContentSpacing
        }
        return UsageMenuCardLayout.sectionBottomPadding
    }
}

extension View {
    fileprivate func cardSection(width: CGFloat, top: CGFloat, bottom: CGFloat) -> some View {
        self.padding(.horizontal, UsageMenuCardLayout.horizontalPadding)
            .padding(.top, top)
            .padding(.bottom, bottom)
            .frame(width: width, alignment: .leading)
    }
}

private struct UsageMenuCardHeaderView: View {
    let model: UsageMenuCardView.Model
    var planAction: (() -> Void)?
    @Environment(\.menuItemHighlighted) private var isHighlighted
    @Environment(\.menuCardRefreshMonitor) private var refreshMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: UsageMenuCardLayout.headerLineSpacing) {
            HStack(alignment: .firstTextBaseline, spacing: UsageMenuCardLayout.headerColumnSpacing) {
                UsageMenuCardTitleView(title: self.model.providerName)
                Spacer()
                Text(self.model.email).font(.subheadline)
                    .foregroundStyle(MenuHighlightStyle.secondary(self.isHighlighted))
                    .lineLimit(1).truncationMode(.middle)
            }
            let liveSubtitle = self.liveSubtitle
            let displayed = liveSubtitle.displayed(reservesStaleRow: self.model.lastKnownUsageText != nil)
            // Keep the geometry AppKit measured for this hosted row. A new error stays one line
            // until the next rebuild; a recovered error keeps its reserved height until then.
            let usesErrorLayout = self.model.subtitleStyle == .error
            let subtitleAlignment: VerticalAlignment = usesErrorLayout ? .top : .firstTextBaseline
            HStack(alignment: subtitleAlignment, spacing: UsageMenuCardLayout.headerColumnSpacing) {
                if usesErrorLayout {
                    Text(MenuInlineCodeText.attributed(self.model.subtitleText))
                        .font(.footnote)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 4)
                        .hidden()
                        .overlay(alignment: .topLeading) {
                            Text(MenuInlineCodeText.attributed(displayed.subtitle))
                                .font(.footnote)
                                .foregroundStyle(self.subtitleColor(for: liveSubtitle.style))
                                .lineLimit(3)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .clipped()
                        .layoutPriority(1)
                } else {
                    Text(MenuInlineCodeText.attributed(displayed.subtitle))
                        .font(.footnote)
                        .foregroundStyle(self.subtitleColor(for: liveSubtitle.style))
                        .lineLimit(1)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(1)
                }
                Spacer()
                if usesErrorLayout {
                    let showsCopyButton = liveSubtitle.style == .error && !liveSubtitle.text.isEmpty
                    CopyIconButton(
                        copyText: liveSubtitle.text,
                        isHighlighted: self.isHighlighted,
                        isInteractive: showsCopyButton)
                        // Center the padded icon on the first footnote line, independent of wrapping.
                            .offset(y: -6)
                            .opacity(showsCopyButton ? 1 : 0)
                            .allowsHitTesting(showsCopyButton)
                            .accessibilityHidden(!showsCopyButton)
                }
                if let plan = self.model.planText {
                    Group {
                        if let planAction {
                            Button(action: planAction) {
                                Text(plan)
                            }
                            .buttonStyle(.plain)
                            .menuCardInteractiveControl()
                            .accessibilityLabel(plan)
                        } else {
                            Text(plan)
                        }
                    }
                    .font(.footnote)
                    .fontWeight(self.model.planEmphasis.isEmphasized ? .semibold : nil)
                    .foregroundStyle(self.model.planEmphasis.color(highlighted: self.isHighlighted))
                    .lineLimit(1)
                    .layoutPriority(2)
                }
            }
            // The reserved row keeps its measured height; a recovery hides it until the next rebuild.
            if let reservedStaleText = self.model.lastKnownUsageText {
                Text(displayed.staleRow ?? reservedStaleText)
                    .opacity(displayed.staleRow == nil ? 0 : 1)
                    .font(.footnote)
                    .foregroundStyle(MenuHighlightStyle.secondary(self.isHighlighted))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var liveSubtitle: MenuCardLiveSubtitle {
        let fallback = MenuCardLiveSubtitle(
            text: self.model.subtitleText,
            style: self.model.subtitleStyle,
            lastKnownUsageText: self.model.lastKnownUsageText)
        guard self.model.usesLiveSubtitle else { return fallback }
        return self.refreshMonitor?.subtitle(for: self.model.provider, fallback: fallback) ?? fallback
    }

    private func subtitleColor(for style: UsageMenuCardView.Model.SubtitleStyle) -> Color {
        switch style {
        case .info, .loading: MenuHighlightStyle.secondary(self.isHighlighted)
        case .error: MenuHighlightStyle.error(self.isHighlighted)
        }
    }
}

private struct CopyIconButtonStyle: ButtonStyle {
    let isHighlighted: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(4)
            .background {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(MenuHighlightStyle.secondary(self.isHighlighted).opacity(configuration.isPressed ? 0.18 : 0))
            }
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct CopyIconButton: View {
    let copyText: String
    let isHighlighted: Bool
    let isInteractive: Bool

    @State private var didCopy = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        Button {
            self.handleCopy()
        } label: {
            Image(systemName: self.didCopy ? "checkmark" : "doc.on.doc")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(MenuHighlightStyle.secondary(self.isHighlighted))
                .frame(width: 18, height: 18)
        }
        .buttonStyle(CopyIconButtonStyle(isHighlighted: self.isHighlighted))
        .menuCardInteractiveControl(isEnabled: self.isInteractive)
        .accessibilityLabel(self.didCopy ? L("Copied") : L("Copy error"))
    }

    private func handleCopy() {
        let text = self.copyText
        self.resetTask?.cancel()
        MenuPasteboardCopy.perform(text, completion: {
            self.didCopy = true
            self.resetTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(0.9))
                self.didCopy = false
            }
        })
    }
}

private struct TokenUsageSectionContent: View {
    let provider: UsageProvider
    let tokenUsage: UsageMenuCardView.Model.TokenUsageSection
    let showsCodexHint: Bool
    @Environment(\.menuItemHighlighted) private var isHighlighted

    private func usageLine(_ text: String) -> some View {
        Text(text).monospacedDigit().font(.footnote).lineLimit(1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(UsageMenuCardView.Model.tokenUsageHeader(provider: self.provider))
                    .font(.body)
                    .fontWeight(.medium)
                if self.tokenUsage.isRefreshing {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel(L("Refreshing"))
                }
            }
            self.usageLine(self.tokenUsage.sessionLine)
            self.usageLine(self.tokenUsage.monthLine)
            if let metered = self.tokenUsage.meteredLine, !metered.isEmpty {
                self.usageLine(metered)
            }
            ForEach(self.tokenUsage.comparisonLines, id: \.self) { line in
                self.usageLine(line)
            }
            if self.provider != .codex || self.showsCodexHint,
               let hint = self.tokenUsage.hintLine,
               !hint.isEmpty
            {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(MenuHighlightStyle.secondary(self.isHighlighted))
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = self.tokenUsage.errorLine, !error.isEmpty {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(MenuHighlightStyle.error(self.isHighlighted))
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .overlay {
                        ClickToCopyOverlay(copyText: self.tokenUsage.errorCopyText ?? error)
                    }
            }
        }
    }
}

private struct UsageNotesContent: View {
    let notes: [String]
    @Environment(\.menuItemHighlighted) private var isHighlighted

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(self.notes.enumerated()), id: \.offset) { _, note in
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(MenuHighlightStyle.secondary(self.isHighlighted))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct UsageMenuCardHeaderSectionView: View {
    let model: UsageMenuCardView.Model
    let showDivider: Bool
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: UsageMenuCardLayout.headerContentSpacing) {
            UsageMenuCardHeaderView(model: self.model)

            if self.showDivider {
                Divider()
            }
        }
        .cardSection(
            width: self.width,
            top: UsageMenuCardLayout.headerOnlyVerticalPadding,
            bottom: self.headerBottomPadding)
    }

    private var headerBottomPadding: CGFloat {
        self.model.subtitleStyle == .error || self.showDivider
            ? UsageMenuCardLayout.sectionBottomPadding
            : UsageMenuCardLayout.headerOnlyVerticalPadding
    }
}

private struct UsageMenuCardUsageContentView: View {
    let model: UsageMenuCardView.Model
    let layoutModel: UsageMenuCardView.Model
    let showBottomDivider: Bool
    var showsSectionDividers = true
    var compactMetrics = false
    @Environment(\.menuItemHighlighted) private var isHighlighted

    /// Doubao ships Coding Plan and Agent Plan subscriptions, each with personal
    /// and team editions whose windows share period labels. Split the two plan
    /// families here; team rows keep distinct ids and disclose their edition.
    private var doubaoSplitMetrics: (
        coding: [UsageMenuCardView.Model.Metric],
        agent: [UsageMenuCardView.Model.Metric])?
    {
        guard self.model.provider == .doubao else { return nil }
        let agent = self.model.metrics.filter { $0.id.hasPrefix("doubao-agent-") }
        guard !agent.isEmpty else { return nil }
        let coding = self.model.metrics.filter { !$0.id.hasPrefix("doubao-agent-") }
        return (coding, agent)
    }

    private func groupHeader(_ title: String) -> some View {
        Text(L(title))
            .font(.caption.weight(.semibold))
            .foregroundStyle(MenuHighlightStyle.secondary(self.isHighlighted))
            .textCase(.uppercase)
    }

    private func metricRows(_ metrics: [UsageMenuCardView.Model.Metric]) -> some View {
        ForEach(metrics, id: \.id) { metric in
            MetricRow(
                metric: metric,
                layoutMetric: self.layoutModel.metrics.first { $0.id == metric.id } ?? metric,
                title: UsageMenuCardView.popupMetricTitle(provider: self.model.provider, metric: metric),
                progressColor: self.model.progressColor,
                isRetainedMeasurement: self.model.showsRetainedMeasurement,
                compact: self.compactMetrics)
        }
    }

    var body: some View {
        let showsSupplemental = self.model.showsOverviewSupplementalContent(compact: self.compactMetrics)
        let quotaNotes = self.model.quotaSubscriptionNotes
        VStack(alignment: .leading, spacing: 12) {
            if let split = self.doubaoSplitMetrics {
                if !split.coding.isEmpty {
                    self.groupHeader("Coding Plan")
                    self.metricRows(split.coding)
                    if self.showsSectionDividers {
                        Divider()
                    }
                }
                self.groupHeader("Agent Plan")
                self.metricRows(split.agent)
            } else {
                self.metricRows(self.model.metrics)
            }
            if showsSupplemental, !quotaNotes.isEmpty {
                UsageNotesContent(notes: quotaNotes)
            }
            if let resetCredits = self.model.limitResetCredits {
                if !self.model.metrics.isEmpty, self.showsSectionDividers {
                    Divider()
                }
                LimitResetCreditsContent(presentation: resetCredits)
            }
            if showsSupplemental {
                self.model.supplementalContent(stacked: true, highlighted: self.isHighlighted)
                if let cloudCredits = self.model.cloudCredits {
                    if self.model.hasUsageContentAboveCloudCredits, self.showsSectionDividers {
                        Divider()
                    }
                    ProviderCostContent(section: cloudCredits, progressColor: self.model.progressColor)
                }
            }
            if self.showBottomDivider {
                Divider()
            }
        }
    }
}

@MainActor
extension UsageMenuCardView.Model {
    fileprivate func liveModel(using monitor: MenuCardRefreshMonitor?) -> Self {
        guard self.usesLiveSubtitle else { return self }
        return monitor?.model(for: self.provider, fallback: self) ?? self
    }

    @ViewBuilder
    fileprivate func supplementalContent(stacked: Bool, highlighted: Bool) -> some View {
        let notes = stacked ? self.supplementalUsageNotes : self.usageNotes
        if self.showsChartSwitch, let throughput = self.throughput,
           let dashboard = self.inlineUsageDashboard
        {
            ProviderMenuChartContent(
                provider: self.provider.instanceID,
                throughput: throughput,
                dashboard: dashboard,
                color: self.progressColor)
                .id(self.provider.instanceID)
        } else if let throughput = self.throughput {
            ProviderThroughputContent(section: throughput, color: self.progressColor)
        }
        if let dashboard = self.inlineUsageDashboard {
            InlineUsageDashboardContent(model: dashboard, showsChart: !self.showsChartSwitch)
            if stacked, self.quotaSubscriptionNotes.isEmpty, !self.subscriptionNotes.isEmpty {
                UsageNotesContent(notes: self.subscriptionNotes)
            }
        } else if !notes.isEmpty {
            UsageNotesContent(notes: notes)
        } else if let placeholder = self.placeholder,
                  !stacked || (self.metrics.isEmpty && self.limitResetCredits == nil && self.cloudCredits == nil)
        {
            Text(placeholder)
                .foregroundStyle(MenuHighlightStyle.secondary(highlighted))
                .font(.subheadline)
        }
        if !self.providerDetails.isEmpty {
            ProviderDetailSectionsContent(
                sections: self.providerDetails,
                chartColor: self.progressColor,
                paceVisible: self.detailPaceVisible)
        }
    }
}

struct UsageMenuCardUsageSectionView: View {
    let model: UsageMenuCardView.Model
    let layoutModel: UsageMenuCardView.Model
    let showBottomDivider: Bool
    let bottomPadding: CGFloat
    let width: CGFloat
    var showsSectionDividers = true
    var compactMetrics = false
    @Environment(\.menuCardRefreshMonitor) private var refreshMonitor

    var body: some View {
        let liveModel = self.model.liveModel(using: self.refreshMonitor)
        UsageMenuCardUsageContentView(
            model: liveModel,
            layoutModel: self.layoutModel,
            showBottomDivider: self.showBottomDivider,
            showsSectionDividers: self.showsSectionDividers,
            compactMetrics: self.compactMetrics)
            .cardSection(width: self.width, top: UsageMenuCardLayout.usageSectionTopPadding, bottom: self.bottomPadding)
    }
}

struct UsageMenuCardCreditsSectionView: View {
    let model: UsageMenuCardView.Model
    let showBottomDivider: Bool
    let topPadding: CGFloat
    let bottomPadding: CGFloat
    let width: CGFloat
    @Environment(\.menuCardRefreshMonitor) private var refreshMonitor

    var body: some View {
        let liveModel = self.model.liveModel(using: self.refreshMonitor)
        if let credits = liveModel.creditsText {
            VStack(alignment: .leading, spacing: 6) {
                CreditsBarContent(creditsText: credits, model: liveModel)
                if self.showBottomDivider {
                    Divider()
                }
            }
            .cardSection(width: self.width, top: self.topPadding, bottom: self.bottomPadding)
        }
    }
}

private struct CreditsBarContent: View {
    let creditsText: String
    let model: UsageMenuCardView.Model
    @Environment(\.menuItemHighlighted) private var isHighlighted

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Credits"))
                .font(.body)
                .fontWeight(.medium)
            if self.model.creditsShowProgress, let progressPercent = self.model.creditsProgressPercent {
                UsageProgressBar(
                    percent: min(100, max(0, progressPercent)),
                    tint: self.model.progressColor,
                    accessibilityLabel: L("Credits remaining"))
                HStack(alignment: .firstTextBaseline) {
                    Text(self.creditsText).monospacedDigit()
                        .font(.caption)
                        .lineLimit(1)
                    Spacer()
                    if let scaleText = self.model.creditsScaleText {
                        Text(scaleText).monospacedDigit()
                            .font(.caption)
                            .foregroundStyle(MenuHighlightStyle.secondary(self.isHighlighted))
                    }
                }
            } else {
                Text(self.creditsText).monospacedDigit()
                    .font(.caption)
            }
            if let hintText = self.model.creditsHintText, !hintText.isEmpty {
                Text(hintText)
                    .font(.footnote)
                    .foregroundStyle(MenuHighlightStyle.secondary(self.isHighlighted))
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .overlay {
                        ClickToCopyOverlay(copyText: self.model.creditsHintCopyText ?? hintText)
                    }
            }
        }
    }
}

struct UsageMenuCardExtraUsageSectionView: View {
    let model: UsageMenuCardView.Model
    let topPadding: CGFloat
    let bottomPadding: CGFloat
    let width: CGFloat
    @Environment(\.menuCardRefreshMonitor) private var refreshMonitor

    var body: some View {
        let liveModel = self.model.liveModel(using: self.refreshMonitor)
        if let providerCost = liveModel.providerCost {
            ProviderCostContent(section: providerCost, progressColor: liveModel.progressColor)
                .cardSection(width: self.width, top: self.topPadding, bottom: self.bottomPadding)
        }
    }
}

// MARK: - Model factory

extension UsageMenuCardView.Model {
    static func make(_ input: Input, calendar: Calendar = .current) -> UsageMenuCardView.Model {
        let descriptor = ProviderDescriptorRegistry.descriptor(for: input.provider)
        let paceVisible = input.paceVisible && descriptor.pace
            .allowsPace(dataConfidence: input.snapshot?.dataConfidence ?? .unknown)
        let rawMetrics = Self.metrics(input: input)
        let metrics = Self.redactedMetrics(
            Self.paceGatedMetrics(
                paceVisible ? Self.monthlyTargetMetrics(rawMetrics, input: input, calendar: calendar) : rawMetrics,
                paceVisible: paceVisible),
            provider: input.provider,
            hidePersonalInfo: input.hidePersonalInfo)
        let openAIAPIUsage = input.snapshot?.openAIAPIUsage
        let inlineUsageDashboard = Self.inlineUsageDashboard(input: input)
        let subscriptionNotes = Self.subscriptionMetadataNotes(snapshot: input.snapshot, provider: input.provider)
        let presentation = descriptor.presentation
        let menuCard = presentation.menuCard
        let rawCreditsText: String? = if !menuCard.showsCreditsSection ||
            !input.showOptionalCreditsAndExtraUsage ||
            (input.uncappedMonthlyCreditsUsed != nil && input.credits?.displayRemaining == nil &&
                input.credits?.creditsAvailable != true)
        {
            nil
        } else {
            Self.creditsLine(
                metadata: input.metadata,
                snapshot: input.snapshot,
                credits: input.credits,
                error: input.creditsError)
        }
        let creditsText = PersonalInfoRedactor.redactEmails(in: rawCreditsText, isEnabled: input.hidePersonalInfo)
        let creditsProgressPercent = Self.creditsProgressPercent(credits: input.credits)
        let creditsScaleText = Self.creditsScaleText(credits: input.credits)
        let codexCreditLimitDetail = Self.codexCreditLimitDetail(credits: input.credits, now: input.now)
        let isClaudeAdminAPI = input.snapshot?.loginMethod(for: input.provider) == "Admin API"
        let extraUsageCost = Self.resolvedProviderCost(input: input)
        let extraUsageSnapshot = extraUsageCost.map { cost in
            (input.snapshot ?? UsageSnapshot(
                primary: nil,
                secondary: nil,
                updatedAt: cost.updatedAt)).with(providerCost: cost)
        } ?? input.snapshot
        let showsProviderCost = menuCard.showsProviderCost(context: ProviderCostVisibilityContext(
            snapshot: extraUsageSnapshot,
            showOptionalUsage: input.showOptionalCreditsAndExtraUsage))
        let costPresentation = extraUsageSnapshot.map { presentation.cost(snapshot: $0) }
        let providerCostStyle = costPresentation?.menuCardStyle ?? .generic
        let providerCostFollowsSummaryStyle = Self.providerCostFollowsSummaryStyle(
            cost: extraUsageCost,
            style: providerCostStyle,
            isClaudeAdminAPI: isClaudeAdminAPI) && !menuCard.providerCostIsRequiredUsage
        var providerCost: ProviderCostSection? = if !showsProviderCost ||
            metrics.contains(where: { $0.id == "claude-extra-usage" }) ||
            (providerCostFollowsSummaryStyle && !input.costSummaryInlineEnabled)
        {
            nil
        } else {
            Self.providerCostSection(
                cost: extraUsageCost,
                style: providerCostStyle,
                percentStyle: input.usageBarsShowUsed ? .used : .left,
                isClaudeAdminAPI: isClaudeAdminAPI,
                preferredCurrencyCode: input.preferredCurrencyCode)
        }
        if paceVisible, providerCost?.percentUsed != nil {
            providerCost?.dailyTargetText = Self.monthlyCostTarget(
                cost: extraUsageCost, input: input, calendar: calendar)
        }
        let tokenUsageSnapshot = Self.tokenUsageSnapshot(input: input)
        let tokenUsage = Self.tokenUsageSection(
            provider: input.provider,
            enabled: input.tokenCostMenuSectionEnabled,
            isRefreshing: input.tokenCostIsRefreshing,
            comparisonPeriodsEnabled: input.costComparisonPeriodsEnabled,
            snapshot: tokenUsageSnapshot,
            error: input.tokenError,
            preferredCurrencyCode: input.preferredCurrencyCode,
            calendar: input.costUsageBucketCalendar)
        let subtitle = Self.subtitle(input: input)
        let accountLabel = Self.email(from: input)
        let dashboardError = input.dashboardError.flatMap { $0.isEmpty ? nil : $0 }
        // Derived from the refresh outcome, not the subtitle, which account overrides can replace.
        let showsRetainedMeasurement = input.snapshot != nil && input.quotaRefreshFailed
        let placeholder = Self.placeholder(input: input)
        let providerDetails = Self.visibleProviderDetails(
            input: input,
            replacedRows: providerCost == nil ? [:] : costPresentation?.replacedDetailRows ?? [:])

        return UsageMenuCardView.Model(
            provider: input.provider,
            providerName: input.metadata.displayName,
            email: PersonalInfoRedactor.redactAccountLabel(
                accountLabel, isEnabled: input.hidePersonalInfo, ordinal: input.accountPrivacyOrdinal),
            accountIdentityFingerprint: Self.trackedAccountIdentityFingerprint(
                input: input,
                accountLabel: accountLabel),
            subtitleText: PersonalInfoRedactor.redactEmails(in: subtitle.text, isEnabled: input.hidePersonalInfo)
                ?? subtitle.text,
            subtitleStyle: subtitle.style,
            lastKnownUsageText: input.lastKnownUsageCapturedAt.map {
                LastKnownUsagePresentation.message(capturedAt: $0, now: input.now)
            },
            usesLiveSubtitle: input.usesLiveSubtitle,
            planText: Self.plan(input: input),
            planEmphasis: input.planEmphasis,
            metrics: metrics,
            usageNotes: Self.usageNotes(input: input, subscriptionNotes: subscriptionNotes),
            subscriptionNotes: subscriptionNotes,
            providerDetails: providerDetails.sections,
            detailPaceVisible: input.paceVisible,
            providerDetailRawTitles: providerDetails.rawTitles,
            throughput: input.snapshot?.throughput.map {
                ProviderThroughputSection(snapshot: $0, presentation: input.throughputPresentation)
            },
            openAIAPIUsage: openAIAPIUsage,
            inlineUsageDashboard: inlineUsageDashboard,
            creditsText: creditsText,
            creditsRemaining: input.credits?.displayRemaining,
            creditsShowProgress: input.credits?.hasWorkspaceBalance != true,
            creditsProgressPercent: creditsProgressPercent,
            creditsScaleText: creditsScaleText,
            creditsHintText: codexCreditLimitDetail ?? PersonalInfoRedactor.redactEmails(
                in: dashboardError, isEnabled: input.hidePersonalInfo),
            creditsHintCopyText: codexCreditLimitDetail ?? dashboardError.map { input.hidePersonalInfo ? "" : $0 },
            limitResetCredits: Self.limitResetCredits(input: input),
            cloudCredits: Self.cloudCreditsSection(input: input),
            providerCost: providerCost,
            tokenUsage: tokenUsage,
            placeholder: placeholder,
            showsRetainedMeasurement: showsRetainedMeasurement,
            // Quota rows apply retained-measurement tint independently of supplemental costs and charts.
            progressColor: Self.progressColor(for: input.provider))
    }

    static func resolvedProviderCost(input: Input) -> ProviderCostSnapshot? {
        // Provider-specific by design: Codex extra credits come from member credit snapshots, not USD spend.
        guard input.provider == .codex else { return input.snapshot?.providerCost }
        if let projection = input.codexProjection { return projection.extraUsageCost }
        return CodexExtraUsageCost.resolving(liveCredits: input.credits, attached: input.snapshot?.providerCost)
    }

    private static func email(from input: Input) -> String {
        // Provider-specific by design: a claude-swap or tcr accountOverride is the display label
        // (alias or email · org). Other stacked sources keep fetched identity first.
        if input.accountIsAuthoritative,
           input.provider == .claude,
           input.sourceLabel.flatMap(ClaudeSwapAccountSource.init(identitySource:)) != nil,
           let email = input.account.email, !email.isEmpty
        {
            return email
        }
        if let email = input.snapshot?.accountEmail(for: input.provider), !email.isEmpty {
            return email
        }
        // Provider-specific by design: Cursor app auth can expose only a subject ID, so its card needs this fallback.
        if input.provider == .cursor {
            let raw = input.snapshot?.identity(for: .cursor)?.accountID
            let accountID = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !accountID.isEmpty {
                return accountID.split(separator: "|").last.map(String.init) ?? accountID
            }
        }
        if input.metadata.usesAccountFallback || input.accountIsAuthoritative,
           let email = input.account.email, !email.isEmpty
        {
            return email
        }
        return ""
    }

    private static func plan(input: Input) -> String? {
        let provider = input.provider
        let snapshot = input.snapshot
        if case let .label(label) = input.planOverride {
            return label.flatMap { $0.isEmpty ? nil : $0 }
        }
        if provider == .kiro,
           let plan = kiroPlan(snapshot: snapshot)
        {
            return plan
        }
        if provider == .kilo {
            return self.kiloLoginParts(snapshot: snapshot).pass.map { self.planDisplay($0, for: provider) }
        }
        if let plan = snapshot?.loginMethod(for: provider), !plan.isEmpty {
            return self.planDisplay(plan, for: provider)
        }
        if input.metadata.usesAccountFallback, let plan = input.account.plan, !plan.isEmpty {
            return Self.planDisplay(plan, for: provider)
        }
        return nil
    }

    private static func planDisplay(_ text: String, for provider: UsageProvider) -> String {
        if provider == .minimax {
            return self.miniMaxPlanDisplay(text)
        }
        let cleaned = if provider == .codex {
            CodexPlanFormatting.displayName(text) ?? UsageFormatter.cleanPlanName(text)
        } else {
            UsageFormatter.cleanPlanName(text)
        }
        return cleaned.isEmpty ? text : cleaned
    }

    private static func miniMaxPlanDisplay(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.lowercased()
        if normalized.contains("tokenplanplus") || normalized.contains("token plan plus") {
            return "Plus"
        }
        if normalized.contains("tokenplanmax") || normalized.contains("token plan max") {
            return "Max"
        }
        if normalized.contains("tokenplanultra") || normalized.contains("token plan ultra") {
            return "Ultra"
        }
        return trimmed
    }

    static func kiloLoginParts(snapshot: UsageSnapshot?) -> (pass: String?, details: [String]) {
        guard let loginMethod = snapshot?.loginMethod(for: .kilo) else {
            return (nil, [])
        }
        let parts = loginMethod
            .components(separatedBy: "·")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let first = parts.first, !first.lowercased().hasPrefix("auto top-up:") else {
            return (nil, parts)
        }
        return (first, Array(parts.dropFirst()))
    }

    private static func subtitle(input: Input) -> (text: String, style: SubtitleStyle) {
        if let override = input.subtitleOverride { return (override, .info) }
        if let lastError = Self.lastError(input: input) { return (L(lastError), .error) }
        if input.isRefreshing { return ("\(L("Refreshing"))…", .loading) }
        if input.lastKnownUsageCapturedAt != nil { return ("", .info) }
        if let updated = input.snapshot?.updatedAt {
            return (UsageFormatter.updatedString(from: updated, now: input.now), .info)
        }
        return (L("Not fetched yet"), .info)
    }

    private static func quotaResetText(for window: RateWindow, input: Input) -> String? {
        let inferred = input.snapshot?.dataConfidence == .estimated
            && ProviderDescriptorRegistry.descriptor(for: input.provider).presentation.estimatedResetsAreInferred
        return inferred
            ? UsageFormatter.estimatedResetLine(for: window, style: input.resetTimeDisplayStyle, now: input.now)
            : UsageFormatter.resetLine(for: window, style: input.resetTimeDisplayStyle, now: input.now)
    }

    private static func metrics(input: Input) -> [Metric] {
        var metrics: [Metric] = []
        let percentStyle: PercentStyle = input.usageBarsShowUsed ? .used : .left
        if let used = input.uncappedMonthlyCreditsUsed {
            let amount = L("%@ used", UsageFormatter.creditsNumberString(from: used))
            metrics.append(.status(
                id: "codex-monthly-credits",
                title: L("Monthly credits"),
                text: "\(amount) · \(L("No cap"))",
                percentStyle: percentStyle))
        }
        guard let snapshot = input.snapshot else { return metrics }
        if input.provider == .antigravity {
            return Self.antigravityMetrics(input: input, snapshot: snapshot)
        }
        let labels = Self.rateWindowLabels(input: input, snapshot: snapshot)
        if input.provider == .mistral, let credits = snapshot.mistralUsage?.credits {
            metrics.append(.status(
                id: "mistral-balance",
                title: L("Balance"),
                text: credits.formattedAvailableAmount,
                percentStyle: percentStyle))
        }
        if input.provider == .codex, let codexProjection = input.codexProjection {
            metrics.append(contentsOf: Self.codexRateMetrics(
                input: input,
                projection: codexProjection,
                percentStyle: percentStyle))
        } else if let primary = snapshot.primary?.measured {
            metrics.append(Self.primaryMetric(
                input: input,
                primary: primary,
                snapshot: snapshot,
                percentStyle: percentStyle,
                title: labels.primary))
        }
        if input.provider != .codex, let weekly = snapshot.secondary {
            metrics.append(Self.secondaryMetric(
                input: input,
                weekly: weekly,
                percentStyle: percentStyle,
                title: labels.secondary))
        }
        if labels.showsTertiary, let opus = snapshot.tertiary {
            let tertiaryDetailText = input.provider == .alibaba || input.provider == .alibabatokenplan
                ? Self.nonEmptyResetDescription(opus) : nil
            // Perplexity purchased credits don't reset; show balance without "Resets" prefix.
            let opusResetText: String? = input.provider == .perplexity || input.provider == .sub2api
                ? opus.resetDescription?.trimmingCharacters(in: .whitespacesAndNewlines)
                : Self.quotaResetText(for: opus, input: input)
            var tertiary = Metric(
                id: "tertiary",
                title: labels.tertiary,
                percent: Self.clamped(input.usageBarsShowUsed ? opus.usedPercent : opus.remainingPercent),
                percentStyle: percentStyle,
                resetText: tertiaryDetailText != nil && opus.resetsAt == nil ? nil : opusResetText,
                detailText: tertiaryDetailText,
                warningMarkerPercents: Self.warningMarkerPercents(
                    thresholds: input.quotaWarningThresholds[.weekly],
                    showUsed: input.usageBarsShowUsed))
            tertiary.apply(Self.resetWindowPaceDetail(window: opus, input: input))
            metrics.append(tertiary)
        }
        metrics.append(contentsOf: Self.extraRateWindowMetrics(
            snapshot: snapshot,
            input: input,
            percentStyle: percentStyle))
        if input.provider == .kilo || input.provider == .kimi,
           metrics.contains(where: { $0.id == "primary" }),
           metrics.contains(where: { $0.id == "secondary" })
        {
            let order = ["secondary": 0, "primary": 1]
            metrics.sort { lhs, rhs in
                (order[lhs.id] ?? Int.max) < (order[rhs.id] ?? Int.max)
            }
        }

        if let codexProjection = input.codexProjection,
           codexProjection.supplementalMetrics.contains(.codeReview),
           let remaining = codexProjection.remainingPercent(for: .codeReview)
        {
            let percent = input.usageBarsShowUsed ? (100 - remaining) : remaining
            let resetText = codexProjection.limitWindow(for: .codeReview).flatMap {
                Self.resetText(for: $0, style: input.resetTimeDisplayStyle, now: input.now)
            }
            metrics.append(Metric(
                id: "code-review",
                title: L("Code review"),
                percent: Self.clamped(percent),
                percentStyle: percentStyle,
                resetText: resetText,
                retainedMeasurementOverride: input.dashboardRefreshFailed))
        }
        return Self.blockingQuotaMetrics(metrics, input: input, snapshot: snapshot)
    }

    private static func primaryMetric(
        input: Input,
        primary: RateWindow,
        snapshot: UsageSnapshot,
        percentStyle: PercentStyle,
        title: String) -> Metric
    {
        let bindingProjection = Self.bindingQuotaProjection(input: input, primary: primary, snapshot: snapshot)
        let displayedUsedPercent = bindingProjection?.usedPercent ?? primary.usedPercent
        var presentation = Metric(
            id: "primary",
            title: title,
            percent: Self.clamped(input.usageBarsShowUsed ? displayedUsedPercent : 100 - displayedUsedPercent),
            percentStyle: percentStyle,
            resetText: Self.quotaResetText(for: primary, input: input),
            warningMarkerPercents: Self.warningMarkerPercents(
                thresholds: input.quotaWarningThresholds[
                    input.provider == .cursor && input.snapshot
                        .flatMap(CursorProviderDescriptor.sharedWeeklyPool) != nil
                        ? .weekly : .session,
                ],
                showUsed: input.usageBarsShowUsed),
            sessionEquivalentDetail: Self.sessionEquivalentDetail(
                input: input,
                weeklyWindow: primary,
                weeklyWindowID: nil))
        Self.applyPrimaryPresentation(
            &presentation,
            input: input,
            primary: primary,
            allowsPace: bindingProjection == nil)
        // Provider-specific by design: z.ai's textual 5-hour reset phrase is provider-owned copy localized here.
        if input.provider == .zai, let resetText = Self.localizedZaiPeriodicResetText(primary) {
            presentation.resetText = resetText
        }
        if let bindingProjection {
            let resetWindow = RateWindow(
                usedPercent: bindingProjection.usedPercent,
                windowMinutes: primary.windowMinutes,
                resetsAt: bindingProjection.resetsAt,
                resetDescription: bindingProjection.resetDescription)
            presentation.resetText = Self.resetText(
                for: resetWindow,
                style: input.resetTimeDisplayStyle,
                now: input.now)
        }
        return presentation
    }

    private static func secondaryMetric(
        input: Input,
        weekly: RateWindow,
        percentStyle: PercentStyle,
        title: String) -> Metric
    {
        // Kimi's secondary slot is its 5-hour rate limit rather than a weekly window.
        var paceDetail = if input.provider == .kimi {
            Self.sessionPaceDetail(
                provider: input.provider,
                window: weekly,
                now: input.now,
                showUsed: input.usageBarsShowUsed)
        } else {
            Self.weeklyPaceDetail(
                provider: input.provider,
                window: weekly,
                now: input.now,
                pace: input.weeklyPace,
                showUsed: input.usageBarsShowUsed)
        }
        let menuCard = Self.menuCardPresentation(for: input.provider)
        var weeklyResetText = Self.quotaResetText(for: weekly, input: input)
        var weeklyDetailText: String?
        if menuCard.showsSecondaryBalanceDescription, let detail = Self.nonEmptyResetDescription(weekly) {
            weeklyDetailText = detail
            if weekly.resetsAt == nil { weeklyResetText = nil }
        }
        if input.provider == .sub2api {
            weeklyResetText = weekly.resetDescription
        }
        if input.provider == .kiro,
           let bonus = input.snapshot?.details.flatMap(\.rows).first(where: { $0.id == "kiro-bonus-selected" })
           ?? input.snapshot?.detailRow(label: "Bonus credits left"),
           let totalText = bonus.secondaryValue?
               .split(separator: "·", maxSplits: 1)
               .first?
               .trimmingCharacters(in: .whitespacesAndNewlines)
               .replacingOccurrences(of: "of ", with: "")
        {
            paceDetail = PaceDetail(
                leftLabel: String(format: L("%@ of %@ bonus credits left"), bonus.value, totalText))
        }
        if [.copilot, .zenmux].contains(input.provider), let detail = Self.trimmedResetDescription(weekly) {
            paceDetail = PaceDetail(leftLabel: detail)
        }
        if input.provider == .zenmux, weekly.resetsAt == nil {
            weeklyResetText = nil
        }
        paceDetail = Self.resetWindowPaceDetail(window: weekly, input: input, pace: input.weeklyPace) ?? paceDetail
        // Perplexity bonus credits don't reset; show balance without "Resets" prefix.
        if input.provider == .perplexity, let detail = Self.trimmedResetDescription(weekly) {
            weeklyResetText = detail
        }
        if input.provider == .synthetic,
           let regen = Self.syntheticRegenDetail(
               weekly: weekly,
               cost: input.snapshot?.providerCost,
               now: input.now,
               showUsed: input.usageBarsShowUsed)
        {
            weeklyResetText = regen.resetText
            paceDetail = regen.pace
        }
        var metric = Metric(
            id: "secondary",
            title: title,
            percent: Self.clamped(input.usageBarsShowUsed ? weekly.usedPercent : weekly.remainingPercent),
            percentStyle: percentStyle,
            resetText: weeklyResetText,
            detailText: weeklyDetailText,
            warningMarkerPercents: Self.warningMarkerPercents(
                thresholds: input.quotaWarningThresholds[.weekly],
                showUsed: input.usageBarsShowUsed),
            workdayMarkerPercents: input.workdayTickAppearance == .hidden
                ? []
                : workDayMarkerPercents(
                    workDays: input.workDaysPerWeek,
                    windowMinutes: weekly.windowMinutes),
            workdayTickAppearance: input.workdayTickAppearance,
            sessionEquivalentDetail: Self.sessionEquivalentDetail(
                input: input,
                weeklyWindow: weekly,
                weeklyWindowID: nil))
        metric.apply(paceDetail)
        return metric
    }
}

extension UsageMenuCardView.Model {
    fileprivate static func trackedAccountIdentityFingerprint(input: Input, accountLabel: String) -> String? {
        let accountID = input.snapshot?.identity(for: input.provider.instanceID)?.accountID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let email = accountLabel
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let normalizedAccountID = accountID?.isEmpty == false ? accountID : nil
        guard !email.isEmpty || normalizedAccountID != nil else { return nil }
        return UsageStore.sha256Hex(
            "CodexBar.tracked-account:\(input.provider.rawValue):\(normalizedAccountID ?? ""):\(email)")
    }
}
