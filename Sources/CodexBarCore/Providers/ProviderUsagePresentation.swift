import Foundation

public struct ProviderRateWindowLabels: Sendable, Equatable {
    public let primary: String
    public let secondary: String
    public let tertiary: String
    public let showsTertiary: Bool

    public init(primary: String, secondary: String, tertiary: String, showsTertiary: Bool) {
        self.primary = primary
        self.secondary = secondary
        self.tertiary = tertiary
        self.showsTertiary = showsTertiary
    }
}

public struct ProviderIdentityPresentation: Sendable, Equatable {
    public struct Detail: Sendable, Equatable {
        public let label: String
        public let value: String

        public init(label: String, value: String) {
            self.label = label
            self.value = value
        }
    }

    public let badge: String?
    public let plan: String?
    public let details: [Detail]

    public init(badge: String?, plan: String?, details: [Detail] = []) {
        self.badge = badge
        self.plan = plan
        self.details = details
    }
}

public struct ProviderPlanRowPresentation: Sendable, Equatable {
    public let label: String
    public let balancePrefixedLabel: String
    public let stripsBalancePrefix: Bool

    public init(
        label: String = "Plan",
        balancePrefixedLabel: String = "Balance",
        stripsBalancePrefix: Bool = false)
    {
        self.label = label
        self.balancePrefixedLabel = balancePrefixedLabel
        self.stripsBalancePrefix = stripsBalancePrefix
    }
}

public enum ProviderCostMenuCardStyle: Sendable, Equatable {
    case generic
    case hidden
    case extraUsageBalance
    /// Codex extra credits: used vs monthly cap in credit units, optional purchased balance.
    case creditsUsage
    case zenBalance
    case pointsBalance
    case prepaidCredits
    case payAsYouGoBalance
    /// Monthly spend without a configured limit, with the remaining prepaid balance alongside it.
    case payAsYouGoSpend
    case claude
    case apiSpend
    case clawRouter
}

public struct ProviderCostPresentation: Sendable, Equatable {
    public struct Balance: Sendable, Equatable {
        public let label: String
        public let amount: Double
        public let currencyCode: String

        public init(label: String, amount: Double, currencyCode: String) {
            self.label = label
            self.amount = amount
            self.currencyCode = currencyCode
        }
    }

    public let showsGenericFallback: Bool
    public let balances: [Balance]
    public let menuCardStyle: ProviderCostMenuCardStyle
    /// Detail rows replaced by the visible cost summary, keyed by section title.
    public let replacedDetailRows: [String: Set<String>]

    public init(
        showsGenericFallback: Bool = true,
        balances: [Balance] = [],
        menuCardStyle: ProviderCostMenuCardStyle = .generic,
        replacedDetailRows: [String: Set<String>] = [:])
    {
        self.showsGenericFallback = showsGenericFallback
        self.balances = balances
        self.menuCardStyle = menuCardStyle
        self.replacedDetailRows = replacedDetailRows
    }
}

public struct ProviderOptionalDetailsPresentation: Sendable, Equatable {
    public let hidesAllWithoutOptionalUsage: Bool
    public let hiddenTitlesWithoutOptionalUsage: Set<String>
    public let costSummaryTitles: Set<String>

    public init(
        hidesAllWithoutOptionalUsage: Bool = false,
        hiddenTitlesWithoutOptionalUsage: Set<String> = [],
        costSummaryTitles: Set<String> = [])
    {
        self.hidesAllWithoutOptionalUsage = hidesAllWithoutOptionalUsage
        self.hiddenTitlesWithoutOptionalUsage = hiddenTitlesWithoutOptionalUsage
        self.costSummaryTitles = costSummaryTitles
    }
}

public enum ProviderUsageLane: Sendable, Hashable {
    case primary
    case secondary
    case tertiary
}

public enum ProviderSemanticWindow: Sendable, Equatable {
    case session
    case weekly
}

public struct ProviderSemanticWindows: Sendable, Equatable {
    public let session: RateWindow?
    public let weekly: RateWindow?

    public init(session: RateWindow?, weekly: RateWindow?) {
        self.session = session
        self.weekly = weekly
    }
}

public struct ProviderUsageWindowPair: Sendable, Equatable {
    public let primary: RateWindow?
    public let secondary: RateWindow?

    public init(primary: RateWindow?, secondary: RateWindow?) {
        self.primary = primary
        self.secondary = secondary
    }
}

public struct ProviderIconDecorations: OptionSet, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let face = Self(rawValue: 1 << 0)
    public static let notches = Self(rawValue: 1 << 1)
    public static let gemini = Self(rawValue: 1 << 2)
    public static let antigravity = Self(rawValue: 1 << 3)
    public static let factory = Self(rawValue: 1 << 4)
    public static let warp = Self(rawValue: 1 << 5)
    public static let grok = Self(rawValue: 1 << 6)
}

public struct ProviderIconWindowContext: Sendable {
    public let snapshot: UsageSnapshot
    public let secondaryOverrideWindowID: String?
    public let now: Date

    public init(snapshot: UsageSnapshot, secondaryOverrideWindowID: String?, now: Date) {
        self.snapshot = snapshot
        self.secondaryOverrideWindowID = secondaryOverrideWindowID
        self.now = now
    }
}

public struct ProviderMenuBarWindowContext: Sendable {
    public let metric: ProviderMenuBarMetric
    public let snapshot: UsageSnapshot
    public let supportsAverage: Bool
    public let prioritizesExhaustedQuotas: Bool
    public let now: Date

    public init(
        metric: ProviderMenuBarMetric,
        snapshot: UsageSnapshot,
        supportsAverage: Bool,
        prioritizesExhaustedQuotas: Bool,
        now: Date)
    {
        self.metric = metric
        self.snapshot = snapshot
        self.supportsAverage = supportsAverage
        self.prioritizesExhaustedQuotas = prioritizesExhaustedQuotas
        self.now = now
    }
}

public enum ProviderMenuBarWindowResolution: Sendable {
    case unhandled
    case resolved(RateWindow?)
    case automaticCandidates([RateWindow])
}

public enum ProviderPlanUtilizationSeries: Sendable, Hashable {
    case session
    case weekly
    case tertiary
    case monthly
}

public enum ProviderWidgetFamily: Sendable {
    case small
    case medium
}

public struct ProviderUsageNotesContext: Sendable {
    public let snapshot: UsageSnapshot?
    public let isRefreshing: Bool
    public let costSummaryInlineEnabled: Bool
    public let showOptionalUsage: Bool

    public init(
        snapshot: UsageSnapshot?,
        isRefreshing: Bool,
        costSummaryInlineEnabled: Bool,
        showOptionalUsage: Bool)
    {
        self.snapshot = snapshot
        self.isRefreshing = isRefreshing
        self.costSummaryInlineEnabled = costSummaryInlineEnabled
        self.showOptionalUsage = showOptionalUsage
    }
}

public enum ProviderUsageNotesResolution: Sendable {
    case unhandled
    case openAIAPI(OpenAIAPIUsageSnapshot)
    case localized([String])
}

public enum ProviderCreditsVisibility: Sendable, Equatable {
    case standard
    case requiresValueOrError
    case hiddenWhenUsageSnapshotPresent
    case hidden
}

public struct ProviderCostVisibilityContext: Sendable {
    public let snapshot: UsageSnapshot?
    public let showOptionalUsage: Bool

    public init(snapshot: UsageSnapshot?, showOptionalUsage: Bool) {
        self.snapshot = snapshot
        self.showOptionalUsage = showOptionalUsage
    }
}

public enum ProviderPrimaryDescriptionPlacement: Sendable {
    case standard
    case reset
    case detail
    case detailLeft
}

public enum ProviderPrimaryDetailKind: Sendable {
    case none
    case poeBalance
    case kiroCredits
    case requestQuota
}

public struct ProviderMenuCardPresentation: Sendable {
    public typealias UsageNotesResolver = @Sendable (ProviderUsageNotesContext) -> ProviderUsageNotesResolution
    public typealias CostVisibilityResolver = @Sendable (ProviderCostVisibilityContext) -> Bool
    public typealias SnapshotPredicate = @Sendable (_ snapshot: UsageSnapshot?) -> Bool
    public typealias ExtraRateWindowPredicate = @Sendable (_ namedWindow: NamedRateWindow) -> Bool
    public typealias PrimaryCostHistoryResolver = @Sendable (
        _ snapshot: UsageSnapshot?,
        _ tokenSnapshot: CostUsageTokenSnapshot?) -> CostUsageTokenSnapshot?

    private let usageNotesResolver: UsageNotesResolver
    private let costVisibilityResolver: CostVisibilityResolver
    private let movePrimaryDetailToStatus: SnapshotPredicate
    private let extraRateWindowUsesResetDescriptionAsDetail: ExtraRateWindowPredicate
    private let primaryCostHistoryResolver: PrimaryCostHistoryResolver
    public let creditsVisibility: ProviderCreditsVisibility
    public let showsCreditsSection: Bool
    public let providerCostIsRequiredUsage: Bool
    /// Usage items hidden initially and when restoring provider defaults.
    public let defaultHiddenUsageItemIDs: [String]
    public let usesProviderCostHistoryAsPrimaryDashboard: Bool
    public let supportsInlineTokenCostDashboard: Bool
    /// Codex and Claude local cost dashboards split spend by live Weekly quota windows.
    public let showsQuotaWeekCost: Bool
    /// Appended under the quota-window rows when the window shown does not span the same scope as
    /// the spend bucketed into it — e.g. a per-model-family quota beside all-model spend.
    public let quotaWindowNote: String?
    /// Derives past quota-window boundaries from the live reset alone, ignoring previously observed
    /// resets. Antigravity reports a weekly bucket per model family and surfaces whichever family is
    /// most constrained, so stored observations name *different* quotas. Feeding them to the boundary
    /// builder manufactures windows minutes apart that no daily spend can be attributed to. Nominal
    /// 7-day strides from the live reset stay correct and are still used.
    public let ignoresObservedQuotaResetBoundaries: Bool
    public let primaryDescriptionPlacement: ProviderPrimaryDescriptionPlacement
    public let showsPrimaryBalanceDescription: Bool
    public let showsSecondaryBalanceDescription: Bool
    public let hidesPrimaryResetWithoutDate: Bool
    public let clearsPrimaryReset: Bool
    public let primaryDetailKind: ProviderPrimaryDetailKind
    public let usesAbacusPace: Bool
    public let usesSyntheticRollingRegen: Bool
    public let usesRawPrimaryResetDescription: Bool
    public let resetWindowUsesWeeklyPace: Bool
    public let blockingQuota: (windowID: String, message: String)?

    public init(
        usageNotesResolver: @escaping UsageNotesResolver = { _ in .unhandled },
        creditsVisibility: ProviderCreditsVisibility = .standard,
        showsCreditsSection: Bool = true,
        costVisibilityResolver: @escaping CostVisibilityResolver = { _ in true },
        providerCostIsRequiredUsage: Bool = false,
        defaultHiddenUsageItemIDs: [String] = [],
        usesProviderCostHistoryAsPrimaryDashboard: Bool = false,
        primaryCostHistoryResolver: @escaping PrimaryCostHistoryResolver = { _, tokenSnapshot in tokenSnapshot },
        supportsInlineTokenCostDashboard: Bool = false,
        showsQuotaWeekCost: Bool = false,
        quotaWindowNote: String? = nil,
        ignoresObservedQuotaResetBoundaries: Bool = false,
        primaryDescriptionPlacement: ProviderPrimaryDescriptionPlacement = .standard,
        showsPrimaryBalanceDescription: Bool = false,
        showsSecondaryBalanceDescription: Bool = false,
        hidesPrimaryResetWithoutDate: Bool = false,
        clearsPrimaryReset: Bool = false,
        movePrimaryDetailToStatus: @escaping SnapshotPredicate = { _ in false },
        extraRateWindowUsesResetDescriptionAsDetail: @escaping ExtraRateWindowPredicate = { _ in false },
        primaryDetailKind: ProviderPrimaryDetailKind = .none,
        usesAbacusPace: Bool = false,
        usesSyntheticRollingRegen: Bool = false,
        usesRawPrimaryResetDescription: Bool = false,
        resetWindowUsesWeeklyPace: Bool = false,
        blockingQuota: (windowID: String, message: String)? = nil)
    {
        self.usageNotesResolver = usageNotesResolver
        self.creditsVisibility = creditsVisibility
        self.showsCreditsSection = showsCreditsSection
        self.costVisibilityResolver = costVisibilityResolver
        self.providerCostIsRequiredUsage = providerCostIsRequiredUsage
        self.defaultHiddenUsageItemIDs = defaultHiddenUsageItemIDs
        self.usesProviderCostHistoryAsPrimaryDashboard = usesProviderCostHistoryAsPrimaryDashboard
        self.primaryCostHistoryResolver = primaryCostHistoryResolver
        self.supportsInlineTokenCostDashboard = supportsInlineTokenCostDashboard
        self.showsQuotaWeekCost = showsQuotaWeekCost
        self.quotaWindowNote = quotaWindowNote
        self.ignoresObservedQuotaResetBoundaries = ignoresObservedQuotaResetBoundaries
        self.primaryDescriptionPlacement = primaryDescriptionPlacement
        self.showsPrimaryBalanceDescription = showsPrimaryBalanceDescription
        self.showsSecondaryBalanceDescription = showsSecondaryBalanceDescription
        self.hidesPrimaryResetWithoutDate = hidesPrimaryResetWithoutDate
        self.clearsPrimaryReset = clearsPrimaryReset
        self.movePrimaryDetailToStatus = movePrimaryDetailToStatus
        self.extraRateWindowUsesResetDescriptionAsDetail = extraRateWindowUsesResetDescriptionAsDetail
        self.primaryDetailKind = primaryDetailKind
        self.usesAbacusPace = usesAbacusPace
        self.usesSyntheticRollingRegen = usesSyntheticRollingRegen
        self.usesRawPrimaryResetDescription = usesRawPrimaryResetDescription
        self.resetWindowUsesWeeklyPace = resetWindowUsesWeeklyPace
        self.blockingQuota = blockingQuota
    }

    public func usageNotes(context: ProviderUsageNotesContext) -> ProviderUsageNotesResolution {
        self.usageNotesResolver(context)
    }

    public func showsProviderCost(context: ProviderCostVisibilityContext) -> Bool {
        self.costVisibilityResolver(context)
    }

    public func movesPrimaryDetailToStatus(snapshot: UsageSnapshot?) -> Bool {
        self.movePrimaryDetailToStatus(snapshot)
    }

    /// Whether an extra rate window renders its `resetDescription` as the menu-card detail line.
    public func extraRateWindowShowsResetDescriptionAsDetail(_ namedWindow: NamedRateWindow) -> Bool {
        self.extraRateWindowUsesResetDescriptionAsDetail(namedWindow)
    }

    public func primaryCostHistory(
        snapshot: UsageSnapshot?,
        tokenSnapshot: CostUsageTokenSnapshot?) -> CostUsageTokenSnapshot?
    {
        self.primaryCostHistoryResolver(snapshot, tokenSnapshot)
    }
}

public enum ProviderSecondaryDescriptionMode: Sendable, Equatable {
    case standard
    case resetOverride
    case detailWhenResetDatePresent
}

public struct ProviderMenuDescriptorPresentation: Sendable {
    public typealias SnapshotPredicate = @Sendable (_ snapshot: UsageSnapshot) -> Bool

    private let primaryDescriptionIsDetail: SnapshotPredicate
    public let showsPrimaryWeeklyPace: Bool
    public let secondaryDescriptionMode: ProviderSecondaryDescriptionMode
    public let tertiaryDescriptionOverridesReset: Bool

    public init(
        primaryDescriptionIsDetail: @escaping SnapshotPredicate = { _ in false },
        showsPrimaryWeeklyPace: Bool = false,
        secondaryDescriptionMode: ProviderSecondaryDescriptionMode = .standard,
        tertiaryDescriptionOverridesReset: Bool = false)
    {
        self.primaryDescriptionIsDetail = primaryDescriptionIsDetail
        self.showsPrimaryWeeklyPace = showsPrimaryWeeklyPace
        self.secondaryDescriptionMode = secondaryDescriptionMode
        self.tertiaryDescriptionOverridesReset = tertiaryDescriptionOverridesReset
    }

    public func usesPrimaryDescriptionAsDetail(snapshot: UsageSnapshot) -> Bool {
        self.primaryDescriptionIsDetail(snapshot)
    }
}

public struct ProviderUsagePresentation: Sendable {
    public typealias RateWindowLabeler = @Sendable (
        _ metadata: ProviderMetadata,
        _ snapshot: UsageSnapshot,
        _ now: Date) -> ProviderRateWindowLabels
    public typealias IdentityPresenter = @Sendable (
        _ provider: UsageProvider,
        _ snapshot: UsageSnapshot) -> ProviderIdentityPresentation
    public typealias CostPresenter = @Sendable (_ snapshot: UsageSnapshot) -> ProviderCostPresentation
    public typealias ExtraRateWindowSelector = @Sendable (_ snapshot: UsageSnapshot) -> [NamedRateWindow]
    public typealias CreditResolver = @Sendable (_ credits: CreditsSnapshot) -> Double?
    public typealias IconWindowResolver = @Sendable (ProviderIconWindowContext) -> ProviderUsageWindowPair
    public typealias SemanticWindowResolver = @Sendable (_ snapshot: UsageSnapshot) -> ProviderSemanticWindows
    public typealias MenuBarWindowResolver = @Sendable (
        ProviderMenuBarWindowContext) -> ProviderMenuBarWindowResolution
    public typealias SwitcherUsedPercentFallback = @Sendable (_ snapshot: UsageSnapshot) -> Double?
    public typealias PlanUtilizationSeriesResolver = @Sendable (
        _ snapshot: UsageSnapshot) -> Set<ProviderPlanUtilizationSeries>?
    public typealias PlanUtilizationSeriesNormalizer = @Sendable (
        _ series: ProviderPlanUtilizationSeries,
        _ windowMinutes: Int) -> ProviderPlanUtilizationSeries
    public typealias WidgetRowResolver = @Sendable (
        _ rows: [WidgetSnapshot.WidgetUsageRowSnapshot],
        _ snapshot: UsageSnapshot,
        _ metric: ProviderMenuBarMetric) -> [WidgetSnapshot.WidgetUsageRowSnapshot]
    public typealias WidgetRowLimitResolver = @Sendable (
        _ rows: [WidgetSnapshot.WidgetUsageRowSnapshot]?,
        _ family: ProviderWidgetFamily) -> Int?

    private let rateWindowLabeler: RateWindowLabeler?
    private let identityPresenter: IdentityPresenter?
    private let costPresenter: CostPresenter
    private let extraRateWindowSelector: ExtraRateWindowSelector
    private let creditResolver: CreditResolver?
    private let iconWindowResolver: IconWindowResolver
    private let semanticWindowResolver: SemanticWindowResolver
    private let fallbackQuotaIDs: (primary: String, secondary: String, tertiary: String)?
    private let menuBarWindowResolver: MenuBarWindowResolver
    private let switcherUsedPercentFallback: SwitcherUsedPercentFallback?
    private let planUtilizationSeriesResolver: PlanUtilizationSeriesResolver
    private let planUtilizationSeriesNormalizer: PlanUtilizationSeriesNormalizer
    private let widgetRowLimitResolver: WidgetRowLimitResolver
    private let widgetRowResolver: WidgetRowResolver?
    public let iconDecorations: ProviderIconDecorations
    public let treatsExhaustedSecondaryIconWindowAsMissing: Bool
    public let reservesMissingSecondaryIconLane: Bool
    public let primarySemanticWindow: ProviderSemanticWindow
    public let secondarySemanticWindow: ProviderSemanticWindow
    public let menuBarLayoutPrimaryLabel: String?
    public let menuBarLayoutSecondaryLabel: String?
    public let menuBarBalanceDetailLabels: [String]?
    /// Menu bar Balance elements read `ProviderCostSnapshot.balance` as the remaining prepaid amount.
    public let menuBarBalanceUsesPrepaidCost: Bool
    /// Whether legacy display modes may replace their allowance metric with a balance.
    public let legacyMenuBarShowsBalance: Bool
    public let requestedMenuBarLaneOrders: [ProviderMenuBarMetric: [ProviderUsageLane]]
    public let automaticSelectionPrioritizesExhaustedWindow: Bool
    public let switcherUsesAutomaticMenuBarWindow: Bool
    public let secondaryGloballyCapsPrimary: Bool
    /// Longer quota lanes that must have room before the primary session lane is usable.
    /// Kept separate from widget policy until those surfaces adopt the same multi-lane projection.
    public let primaryBindingQuotaLanes: Set<ProviderUsageLane>
    public let menuCard: ProviderMenuCardPresentation
    public let menu: ProviderMenuDescriptorPresentation
    public let planRow: ProviderPlanRowPresentation
    public let optionalDetails: ProviderOptionalDetailsPresentation

    public init(
        rateWindowLabeler: RateWindowLabeler? = nil,
        identityPresenter: IdentityPresenter? = nil,
        costPresenter: @escaping CostPresenter = { _ in ProviderCostPresentation() },
        extraRateWindowSelector: @escaping ExtraRateWindowSelector = { _ in [] },
        creditResolver: CreditResolver? = nil,
        iconWindowResolver: @escaping IconWindowResolver = { context in
            ProviderUsageWindowPair(primary: context.snapshot.primary, secondary: context.snapshot.secondary)
        },
        iconDecorations: ProviderIconDecorations = [],
        treatsExhaustedSecondaryIconWindowAsMissing: Bool = false,
        reservesMissingSecondaryIconLane: Bool = false,
        semanticWindowResolver: @escaping SemanticWindowResolver = Self.standardSemanticWindows,
        primarySemanticWindow: ProviderSemanticWindow = .session,
        secondarySemanticWindow: ProviderSemanticWindow = .weekly,
        menuBarLayoutPrimaryLabel: String? = nil,
        menuBarLayoutSecondaryLabel: String? = nil,
        menuBarBalanceDetailLabels: [String]? = nil,
        menuBarBalanceUsesPrepaidCost: Bool = false,
        legacyMenuBarShowsBalance: Bool = true,
        requestedMenuBarLaneOrders: [ProviderMenuBarMetric: [ProviderUsageLane]] = [:],
        automaticSelectionPrioritizesExhaustedWindow: Bool = true,
        switcherUsesAutomaticMenuBarWindow: Bool = false,
        fallbackQuotaIDs: (primary: String, secondary: String, tertiary: String)? = nil,
        menuBarWindowResolver: @escaping MenuBarWindowResolver = { _ in .unhandled },
        switcherUsedPercentFallback: SwitcherUsedPercentFallback? = nil,
        planUtilizationSeriesResolver: @escaping PlanUtilizationSeriesResolver = Self.standardPlanUtilizationSeries,
        planUtilizationSeriesNormalizer: @escaping PlanUtilizationSeriesNormalizer = { series, _ in series },
        widgetRowLimitResolver: @escaping WidgetRowLimitResolver = { _, _ in nil },
        widgetRowResolver: WidgetRowResolver? = nil,
        secondaryGloballyCapsPrimary: Bool = false,
        primaryBindingQuotaLanes: Set<ProviderUsageLane> = [],
        menuCard: ProviderMenuCardPresentation = ProviderMenuCardPresentation(),
        menu: ProviderMenuDescriptorPresentation = ProviderMenuDescriptorPresentation(),
        planRow: ProviderPlanRowPresentation = ProviderPlanRowPresentation(),
        optionalDetails: ProviderOptionalDetailsPresentation = ProviderOptionalDetailsPresentation())
    {
        self.rateWindowLabeler = rateWindowLabeler
        self.identityPresenter = identityPresenter
        self.costPresenter = costPresenter
        self.extraRateWindowSelector = extraRateWindowSelector
        self.creditResolver = creditResolver
        self.iconWindowResolver = iconWindowResolver
        self.iconDecorations = iconDecorations
        self.treatsExhaustedSecondaryIconWindowAsMissing = treatsExhaustedSecondaryIconWindowAsMissing
        self.reservesMissingSecondaryIconLane = reservesMissingSecondaryIconLane
        self.semanticWindowResolver = semanticWindowResolver
        self.primarySemanticWindow = primarySemanticWindow
        self.secondarySemanticWindow = secondarySemanticWindow
        self.menuBarLayoutPrimaryLabel = menuBarLayoutPrimaryLabel
        self.menuBarLayoutSecondaryLabel = menuBarLayoutSecondaryLabel
        self.menuBarBalanceDetailLabels = menuBarBalanceDetailLabels
        self.menuBarBalanceUsesPrepaidCost = menuBarBalanceUsesPrepaidCost
        self.legacyMenuBarShowsBalance = legacyMenuBarShowsBalance
        self.requestedMenuBarLaneOrders = requestedMenuBarLaneOrders
        self.automaticSelectionPrioritizesExhaustedWindow = automaticSelectionPrioritizesExhaustedWindow
        self.switcherUsesAutomaticMenuBarWindow = switcherUsesAutomaticMenuBarWindow
        self.fallbackQuotaIDs = fallbackQuotaIDs
        self.menuBarWindowResolver = menuBarWindowResolver
        self.switcherUsedPercentFallback = switcherUsedPercentFallback
        self.planUtilizationSeriesResolver = planUtilizationSeriesResolver
        self.planUtilizationSeriesNormalizer = planUtilizationSeriesNormalizer
        self.widgetRowLimitResolver = widgetRowLimitResolver
        self.widgetRowResolver = widgetRowResolver
        self.secondaryGloballyCapsPrimary = secondaryGloballyCapsPrimary
        self.primaryBindingQuotaLanes = primaryBindingQuotaLanes
        self.menuCard = menuCard
        self.menu = menu
        self.planRow = planRow
        self.optionalDetails = optionalDetails
    }

    public func rateWindowLabels(
        metadata: ProviderMetadata,
        snapshot: UsageSnapshot,
        now: Date = .now) -> ProviderRateWindowLabels
    {
        self.rateWindowLabeler?(metadata, snapshot, now) ?? ProviderRateWindowLabels(
            primary: metadata.sessionLabel,
            secondary: metadata.weeklyLabel,
            tertiary: metadata.opusLabel ?? "Sonnet",
            showsTertiary: metadata.supportsOpus)
    }

    public func identity(provider: UsageProvider, snapshot: UsageSnapshot) -> ProviderIdentityPresentation {
        if let identityPresenter {
            return identityPresenter(provider, snapshot)
        }
        guard let plan = snapshot.loginMethod(for: provider), !plan.isEmpty else {
            return ProviderIdentityPresentation(badge: nil, plan: nil)
        }
        let display = plan.capitalized
        return ProviderIdentityPresentation(badge: display, plan: display)
    }

    public func cost(snapshot: UsageSnapshot) -> ProviderCostPresentation {
        self.costPresenter(snapshot)
    }

    public func extraRateWindows(snapshot: UsageSnapshot) -> [NamedRateWindow] {
        self.extraRateWindowSelector(snapshot)
    }

    public func creditRemaining(_ credits: CreditsSnapshot) -> Double? {
        self.creditResolver?(credits)
    }

    public func iconWindows(context: ProviderIconWindowContext) -> ProviderUsageWindowPair {
        self.iconWindowResolver(context)
    }

    public func semanticWindows(snapshot: UsageSnapshot) -> ProviderSemanticWindows {
        self.semanticWindowResolver(snapshot)
    }

    public func requestedMenuBarLaneOrder(for metric: ProviderMenuBarMetric) -> [ProviderUsageLane] {
        if let order = self.requestedMenuBarLaneOrders[metric] {
            return order
        }
        return switch metric {
        case .primary, .tertiary: [.primary, .secondary, .tertiary]
        case .secondary: [.secondary, .primary, .tertiary]
        default: []
        }
    }

    /// Display-only projection. Preserve the original plan identity in history, cards and CLI output.
    public func quotaSnapshot(_ snapshot: UsageSnapshot) -> UsageSnapshot {
        guard let ids = self.fallbackQuotaIDs,
              snapshot.primary == nil, snapshot.secondary == nil, snapshot.tertiary == nil,
              let extra = snapshot.extraRateWindows else { return snapshot }
        func window(_ id: String) -> RateWindow? {
            extra.first { $0.id == id && $0.usageKnown }?.window
        }
        return snapshot.replacing(
            primary: .value(window(ids.primary)),
            secondary: .value(window(ids.secondary)),
            tertiary: .value(window(ids.tertiary)))
    }

    public func menuBarWindow(context: ProviderMenuBarWindowContext) -> ProviderMenuBarWindowResolution {
        self.menuBarWindowResolver(context)
    }

    /// Automatic switcher progress without a rate window; this does not establish a quota cadence.
    public func fallbackSwitcherUsedPercent(snapshot: UsageSnapshot) -> Double? {
        self.switcherUsedPercentFallback?(snapshot)
    }

    public func planUtilizationSeries(snapshot: UsageSnapshot) -> Set<ProviderPlanUtilizationSeries>? {
        self.planUtilizationSeriesResolver(snapshot)
    }

    public func normalizePlanUtilizationSeries(
        _ series: ProviderPlanUtilizationSeries,
        windowMinutes: Int) -> ProviderPlanUtilizationSeries
    {
        self.planUtilizationSeriesNormalizer(series, windowMinutes)
    }

    public var widgetRowsFollowMenuBarMetric: Bool {
        self.widgetRowResolver != nil
    }

    public func widgetRows(
        _ rows: [WidgetSnapshot.WidgetUsageRowSnapshot],
        snapshot: UsageSnapshot,
        metric: ProviderMenuBarMetric) -> [WidgetSnapshot.WidgetUsageRowSnapshot]
    {
        if let ids = self.fallbackQuotaIDs, rows.allSatisfy({ $0.percentLeft == nil }),
           let extra = snapshot.extraRateWindows
        {
            return [ids.primary, ids.secondary, ids.tertiary].compactMap { id in
                guard let named = extra.first(where: { $0.id == id && $0.usageKnown }) else { return nil }
                return .init(
                    id: id,
                    title: named.title,
                    percentLeft: named.window.remainingPercent,
                    window: named.window)
            }
        }
        return self.widgetRowResolver?(rows, snapshot, metric) ?? rows
    }

    public func widgetRowLimit(
        rows: [WidgetSnapshot.WidgetUsageRowSnapshot]?,
        family: ProviderWidgetFamily) -> Int?
    {
        self.widgetRowLimitResolver(rows, family)
    }

    public static func window(in snapshot: UsageSnapshot, following lanes: [ProviderUsageLane]) -> RateWindow? {
        for lane in lanes {
            let window = switch lane {
            case .primary: snapshot.primary
            case .secondary: snapshot.secondary
            case .tertiary: snapshot.tertiary
            }
            if let window {
                return window
            }
        }
        return nil
    }

    public static func mostConstrained(_ windows: RateWindow?...) -> RateWindow? {
        windows.compactMap(\.self).max(by: { $0.usedPercent < $1.usedPercent })
    }

    public static func exhausted(_ windows: RateWindow?...) -> RateWindow? {
        windows.compactMap(\.self).first(where: { $0.remainingPercent <= 0 })
    }

    public static func standardSemanticWindows(snapshot: UsageSnapshot) -> ProviderSemanticWindows {
        let usable = snapshot.measuredRateWindows
        return ProviderSemanticWindows(
            session: usable.first { window in
                guard let minutes = window.windowMinutes else { return false }
                return (60...(12 * 60)).contains(minutes)
            },
            weekly: usable.first { $0.windowMinutes == 7 * 24 * 60 })
    }

    public static func standardPlanUtilizationSeries(
        snapshot: UsageSnapshot) -> Set<ProviderPlanUtilizationSeries>?
    {
        let windows = [snapshot.primary, snapshot.secondary, snapshot.tertiary].compactMap(\.self)
            + (snapshot.extraRateWindows?.filter(\.usageKnown).map(\.window) ?? [])
        guard windows.contains(where: { $0.windowMinutes == 7 * 24 * 60 }) else { return nil }
        return [.weekly]
    }
}
