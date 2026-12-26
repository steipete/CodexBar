import CodexBarCore
import Foundation

struct ProviderPayload: Encodable {
    let provider: String
    let account: String?
    let cacheAccountKey: String?
    /// Transport-private metadata; never encoded in the usage contract.
    var dashboardAccount: DashboardUsageAccount?
    var dashboardAccountsIncomplete = false
    let version: String?
    let source: String
    let status: ProviderStatusPayload?
    let usage: UsageSnapshot?
    let rateWindowLabels: ProviderWindowLabelsPayload?
    let credits: CreditsSnapshot?
    let resetCredits: ProviderResetCreditsPayload?
    let antigravityPlanInfo: AntigravityPlanInfoSummary?
    let openaiDashboard: OpenAIDashboardSnapshot?
    let diagnostic: String?
    let error: ProviderErrorPayload?
    let pace: ProviderPacePayload?
    /// Seconds since an app cache or last-known adapter reading was measured.
    var ageSeconds: Int?

    private enum CodingKeys: String, CodingKey {
        case provider
        case account
        case version
        case source
        case status
        case usage
        case rateWindowLabels
        case credits
        case resetCredits
        case antigravityPlanInfo
        case openaiDashboard
        case diagnostic
        case error
        case pace
        case ageSeconds
    }

    init(
        provider: UsageProvider,
        account: String?,
        cacheAccountKey: String? = nil,
        version: String?,
        source: String,
        status: ProviderStatusPayload?,
        usage: UsageSnapshot?,
        credits: CreditsSnapshot?,
        antigravityPlanInfo: AntigravityPlanInfoSummary?,
        openaiDashboard: OpenAIDashboardSnapshot?,
        error: ProviderErrorPayload?,
        diagnostic: String? = nil,
        pace: ProviderPacePayload? = nil)
    {
        self.init(
            providerID: provider.rawValue,
            account: account,
            cacheAccountKey: cacheAccountKey,
            version: version,
            source: source,
            status: status,
            usage: usage,
            credits: credits,
            antigravityPlanInfo: antigravityPlanInfo,
            openaiDashboard: openaiDashboard,
            error: error,
            diagnostic: diagnostic,
            pace: pace)
    }

    init(
        providerID: String,
        account: String?,
        cacheAccountKey: String? = nil,
        version: String?,
        source: String,
        status: ProviderStatusPayload?,
        usage: UsageSnapshot?,
        credits: CreditsSnapshot?,
        antigravityPlanInfo: AntigravityPlanInfoSummary?,
        openaiDashboard: OpenAIDashboardSnapshot?,
        error: ProviderErrorPayload?,
        diagnostic: String? = nil,
        pace: ProviderPacePayload? = nil)
    {
        self.provider = providerID
        self.account = account
        self.cacheAccountKey = cacheAccountKey
        self.version = version
        self.source = source
        self.status = status
        self.usage = usage
        self.rateWindowLabels = Self.makeRateWindowLabels(providerID: providerID, usage: usage)
        self.credits = credits
        self.resetCredits = usage?.codexResetCredits.map { ProviderResetCreditsPayload($0) }
        self.antigravityPlanInfo = antigravityPlanInfo
        self.openaiDashboard = openaiDashboard
        self.diagnostic = diagnostic
        self.error = error
        self.pace = pace
    }

    private static func makeRateWindowLabels(
        providerID: String,
        usage: UsageSnapshot?) -> ProviderWindowLabelsPayload?
    {
        guard let usage, let provider = UsageProvider(rawValue: providerID),
              usage.primary != nil || usage.secondary != nil || usage.tertiary != nil else { return nil }
        let labels = ProviderDescriptorRegistry.descriptor(for: provider).cliWindowLabels(for: usage)
        return ProviderWindowLabelsPayload(
            primary: usage.primary == nil ? nil : labels.primary,
            secondary: usage.secondary == nil ? nil : labels.secondary,
            tertiary: usage.tertiary == nil ? nil : labels.tertiary)
    }
}

struct ProviderResetCreditsPayload: Encodable {
    let available: Int
    let nextExpiresAt: Date?

    init(_ snapshot: CodexRateLimitResetCreditsSnapshot, now: Date = Date()) {
        let inventory = snapshot.availableInventory(at: now)
        self.available = inventory.count
        self.nextExpiresAt = inventory.nextExpiringCredit?.expiresAt
    }
}

extension ProviderDescriptor {
    func cliWindowLabels(for snapshot: UsageSnapshot) -> ProviderRateWindowLabels {
        self.presentation.rateWindowLabels(metadata: self.metadata, snapshot: snapshot)
    }
}

struct ProviderWindowLabelsPayload: Encodable, Equatable {
    let primary: String?
    let secondary: String?
    let tertiary: String?
}

struct ProviderPacePayload: Encodable {
    let primary: PacePayload?
    let secondary: PacePayload?
    let tertiary: PacePayload?
    let extraWindows: [String: PacePayload]?
}

struct PacePayload: Encodable {
    let stage: String
    /// Rounded (used − expected); positive = deficit, negative = reserve.
    let deltaPercent: Double
    let expectedUsedPercent: Double
    let willLastToReset: Bool
    let etaSeconds: TimeInterval?
    /// Always absent in CLI output; kept for schema parity.
    let runOutProbability: Double?
    let summary: String
}

struct ProviderStatusPayload: Encodable {
    let indicator: ProviderStatusIndicator
    let description: String?
    let updatedAt: Date?
    let url: String

    var descriptionSuffix: String {
        guard let description, !description.isEmpty else { return "" }
        return " – \(description)"
    }
}

extension ProviderStatusIndicator {
    var cliLabel: String {
        switch self {
        case .none: "Operational"
        case .minor: "Partial outage"
        case .major: "Major outage"
        case .critical: "Critical issue"
        case .maintenance: "Maintenance"
        case .unknown: "Status unknown"
        }
    }
}
