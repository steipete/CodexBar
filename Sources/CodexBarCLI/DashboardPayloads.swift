import CodexBarCore
import Foundation

/// How much account identity a dashboard snapshot exposes. Dashboard commands
/// retain ordinary snapshot defaults; live account expansion defaults to `.none`.
enum DashboardIdentityMode: String, Equatable, Sendable {
    case none
    case redacted
    case full
}

enum DashboardSnapshotDetail: String, Equatable, Sendable {
    case full
    case shell
}

struct DashboardSnapshotPayload: Encodable {
    let schemaVersion: Int
    let generatedAt: Date
    let staleAfterSeconds: Int
    let host: DashboardHostPayload
    let providers: [DashboardProviderPayload]

    func appendingPlugins(_ rows: [DashboardProviderPayload]) -> Self {
        guard !rows.isEmpty else { return self }
        return Self(
            schemaVersion: self.schemaVersion,
            generatedAt: self.generatedAt,
            staleAfterSeconds: self.staleAfterSeconds,
            host: self.host,
            providers: (self.providers + rows).sorted { $0.display.sortKey < $1.display.sortKey })
    }
}

struct DashboardHostPayload: Encodable {
    let codexBarVersion: String?
    let refreshIntervalSeconds: Int
    let usageBarsShowUsed: Bool

    private enum CodingKeys: String, CodingKey {
        case codexBarVersion
        case refreshIntervalSeconds
        case usageBarsShowUsed
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.codexBarVersion, forKey: .codexBarVersion)
        try container.encode(self.refreshIntervalSeconds, forKey: .refreshIntervalSeconds)
        try container.encode(self.usageBarsShowUsed, forKey: .usageBarsShowUsed)
    }
}

struct DashboardProviderPayload: Encodable {
    let id: String
    let name: String
    let enabled: Bool
    let source: String
    let status: DashboardStatusPayload?
    let identity: DashboardIdentityPayload?
    let windows: [DashboardWindowPayload]
    let credits: DashboardCreditsPayload?
    let cost: DashboardCostPayload?
    let display: DashboardDisplayPayload
    let error: ProviderErrorPayload?
    let updatedAt: Date?
    /// Saved managed Codex and Claude-swap entries; additional live accounts are opt-in.
    /// Additive schema-v1 data; absent for providers without such a source.
    let accounts: [DashboardAccountPayload]?
    /// Row-local failure of the multi-account source; the ambient provider row stays intact.
    let accountsError: String?
    /// Additive schema-v1 data; absent unless the provider reported a partial-data condition.
    let warnings: [DashboardWarningCode]?
    let pluginDetails: [DashboardPluginDetail]?
    private let detail: DashboardSnapshotDetail

    init(
        id: String,
        name: String,
        enabled: Bool,
        source: String,
        status: DashboardStatusPayload?,
        identity: DashboardIdentityPayload?,
        windows: [DashboardWindowPayload],
        credits: DashboardCreditsPayload?,
        cost: DashboardCostPayload?,
        display: DashboardDisplayPayload,
        error: ProviderErrorPayload?,
        updatedAt: Date?,
        accounts: [DashboardAccountPayload]?,
        accountsError: String?,
        warnings: [DashboardWarningCode]? = nil,
        pluginDetails: [DashboardPluginDetail]? = nil,
        detail: DashboardSnapshotDetail = .full)
    {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.source = source
        self.status = status
        self.identity = identity
        self.windows = windows
        self.credits = credits
        self.cost = cost
        self.display = display
        self.error = error
        self.updatedAt = updatedAt
        self.accounts = accounts
        self.accountsError = accountsError
        self.warnings = warnings?.isEmpty == false ? warnings : nil
        self.pluginDetails = pluginDetails?.isEmpty == false ? pluginDetails : nil
        self.detail = detail
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case enabled
        case source
        case status
        case identity
        case windows
        case credits
        case cost
        case display
        case error
        case updatedAt
        case accounts
        case accountsError
        case warnings
        case pluginDetails
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.id, forKey: .id)
        try container.encode(self.name, forKey: .name)
        try container.encode(self.enabled, forKey: .enabled)
        try container.encode(self.display, forKey: .display)
        guard self.detail == .full else { return }
        try container.encode(self.source, forKey: .source)
        try container.encode(self.status, forKey: .status)
        try container.encode(self.identity, forKey: .identity)
        try container.encode(self.windows, forKey: .windows)
        try container.encode(self.credits, forKey: .credits)
        try container.encode(self.cost, forKey: .cost)
        try container.encode(self.error, forKey: .error)
        try container.encode(self.updatedAt, forKey: .updatedAt)
        try container.encodeIfPresent(self.accounts, forKey: .accounts)
        try container.encodeIfPresent(self.accountsError, forKey: .accountsError)
        try container.encodeIfPresent(self.warnings, forKey: .warnings)
        try container.encodeIfPresent(self.pluginDetails, forKey: .pluginDetails)
    }
}

struct DashboardPluginDetail: Encodable {
    struct Row: Encodable {
        let label: String
        let value: String?
        let amount: Double?
    }

    let title: String
    let rows: [Row]
}

/// Fixed partial-data codes; provider notice text never crosses the dashboard identity boundary.
enum DashboardWarningCode: String, Encodable, Equatable {
    case modelBreakdownUnavailable = "model-breakdown-unavailable"
}

struct DashboardAccountPayload: Encodable {
    let id: String
    let label: String
    let active: Bool
    let identity: DashboardIdentityPayload?
    let windows: [DashboardWindowPayload]
    let pace: ProviderPacePayload?
    let error: String?
    let updatedAt: Date?

    private enum CodingKeys: String, CodingKey {
        case id
        case label
        case active
        case identity
        case windows
        case pace
        case error
        case updatedAt
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.id, forKey: .id)
        try container.encode(self.label, forKey: .label)
        try container.encode(self.active, forKey: .active)
        try container.encode(self.identity, forKey: .identity)
        try container.encode(self.windows, forKey: .windows)
        try container.encode(self.pace, forKey: .pace)
        try container.encode(self.error, forKey: .error)
        try container.encode(self.updatedAt, forKey: .updatedAt)
    }
}

struct DashboardStatusPayload: Encodable {
    let level: String
    let label: String
    let updatedAt: Date?

    private enum CodingKeys: String, CodingKey {
        case level
        case label
        case updatedAt
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.level, forKey: .level)
        try container.encode(self.label, forKey: .label)
        try container.encode(self.updatedAt, forKey: .updatedAt)
    }
}

struct DashboardIdentityPayload: Encodable {
    let accountEmail: String?
    let plan: String?

    private enum CodingKeys: String, CodingKey {
        case accountEmail
        case plan
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.accountEmail, forKey: .accountEmail)
        try container.encode(self.plan, forKey: .plan)
    }
}

struct DashboardWindowPayload: Encodable {
    let kind: String
    let label: String
    let usedPercent: Double?
    let remainingPercent: Double?
    let resetAt: Date?
    /// Whether a display client should skip this window. The producer sets it when the window belongs
    /// to a model family that reports no usage at all, which a client cannot work out on its own
    /// because a zero `usedPercent` also stands for a lane whose usage the provider never reported.
    /// Additive schema-v1 extension: the key appears only when it is `true`, so every payload that
    /// carries no idle window is byte-identical to the previous shape.
    let idle: Bool

    init(
        kind: String,
        label: String,
        usedPercent: Double?,
        remainingPercent: Double?,
        resetAt: Date?,
        idle: Bool = false)
    {
        self.kind = kind
        self.label = label
        self.usedPercent = usedPercent
        self.remainingPercent = remainingPercent
        self.resetAt = resetAt
        self.idle = idle
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case label
        case usedPercent
        case remainingPercent
        case resetAt
        case idle
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.kind, forKey: .kind)
        try container.encode(self.label, forKey: .label)
        try container.encode(self.usedPercent, forKey: .usedPercent)
        try container.encode(self.remainingPercent, forKey: .remainingPercent)
        try container.encode(self.resetAt, forKey: .resetAt)
        if self.idle {
            try container.encode(true, forKey: .idle)
        }
    }
}

struct DashboardCreditsPayload: Encodable {
    let remaining: Double
    let unit: String
}

struct DashboardCostPayload: Encodable {
    let todayUSD: Double?
    let last30DaysUSD: Double?

    let todayIncompleteRequestCount: Int?
    let last30DaysIncompleteRequestCount: Int?

    init(
        todayUSD: Double?,
        last30DaysUSD: Double?,
        todayIncompleteRequestCount: Int? = nil,
        last30DaysIncompleteRequestCount: Int? = nil)
    {
        self.todayUSD = todayUSD
        self.last30DaysUSD = last30DaysUSD
        self.todayIncompleteRequestCount = todayIncompleteRequestCount.flatMap { $0 > 0 ? $0 : nil }
        self.last30DaysIncompleteRequestCount = last30DaysIncompleteRequestCount.flatMap { $0 > 0 ? $0 : nil }
    }

    private enum CodingKeys: String, CodingKey {
        case todayIncompleteRequestCount
        case last30DaysIncompleteRequestCount
        case todayUSD
        case last30DaysUSD
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(self.todayIncompleteRequestCount, forKey: .todayIncompleteRequestCount)
        try container.encodeIfPresent(self.last30DaysIncompleteRequestCount, forKey: .last30DaysIncompleteRequestCount)
        try container.encode(self.todayUSD, forKey: .todayUSD)
        try container.encode(self.last30DaysUSD, forKey: .last30DaysUSD)
    }
}

struct DashboardDisplayPayload: Encodable {
    let accentColor: String
    let sortKey: Int
    let priority: String
}
