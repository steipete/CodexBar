import Foundation

public struct CodexLocalProjectUsageIndexProgress: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case scanningLogs
        case indexingProjects
        case saving
    }

    public let phase: Phase
    public let processedFileCount: Int?
    public let totalFileCount: Int?
    public let indexedFileCount: Int
    public let skippedFileCount: Int

    public init(
        phase: Phase,
        processedFileCount: Int? = nil,
        totalFileCount: Int? = nil,
        indexedFileCount: Int = 0,
        skippedFileCount: Int = 0)
    {
        self.phase = phase
        self.processedFileCount = processedFileCount
        self.totalFileCount = totalFileCount
        self.indexedFileCount = indexedFileCount
        self.skippedFileCount = skippedFileCount
    }
}

public struct CodexLocalProjectUsageSnapshot: Sendable, Codable, Equatable {
    public let updatedAt: Date
    public let historyDays: Int
    public let scopeSignature: String
    public private(set) var rootsFingerprint: [String: Int64]
    public let indexedFileCount: Int
    public let skippedFileCount: Int
    public let total: CodexLocalUsageTotals
    public private(set) var projects: [CodexLocalProjectUsage]
    public private(set) var sessions: [CodexLocalSessionUsage]
    public let modelBreakdowns: [CodexLocalUsageModelBreakdown]
    public let daily: [CodexLocalUsageDailyPoint]
    public internal(set) var sourceStatus: CodexLocalProjectUsageSourceStatus
    public let modelsAnalytics: CodexModelsAnalyticsPayload?
    /// Set when a saved snapshot is read: it was built with other prices or an older parser. Never saved with it.
    public internal(set) var isOutdated = false

    private enum CodingKeys: String, CodingKey {
        case updatedAt, historyDays, scopeSignature, rootsFingerprint, indexedFileCount, skippedFileCount
        case total, projects, sessions, modelBreakdowns, daily, sourceStatus, modelsAnalytics
    }

    public init(
        updatedAt: Date,
        historyDays: Int,
        scopeSignature: String,
        rootsFingerprint: [String: Int64],
        indexedFileCount: Int,
        skippedFileCount: Int,
        total: CodexLocalUsageTotals,
        projects: [CodexLocalProjectUsage],
        sessions: [CodexLocalSessionUsage] = [],
        modelBreakdowns: [CodexLocalUsageModelBreakdown] = [],
        daily: [CodexLocalUsageDailyPoint],
        sourceStatus: CodexLocalProjectUsageSourceStatus = .complete,
        modelsAnalytics: CodexModelsAnalyticsPayload? = nil)
    {
        self.updatedAt = updatedAt
        self.historyDays = historyDays
        self.scopeSignature = scopeSignature
        self.rootsFingerprint = rootsFingerprint
        self.indexedFileCount = indexedFileCount
        self.skippedFileCount = skippedFileCount
        self.total = total
        self.projects = projects
        self.sessions = sessions
        self.modelBreakdowns = modelBreakdowns
        self.daily = daily
        self.sourceStatus = sourceStatus
        self.modelsAnalytics = modelsAnalytics
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Self.CodingKeys.self)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        self.historyDays = try container.decode(Int.self, forKey: .historyDays)
        self.scopeSignature = try container.decode(String.self, forKey: .scopeSignature)
        self.rootsFingerprint = try container.decode([String: Int64].self, forKey: .rootsFingerprint)
        self.indexedFileCount = try container.decode(Int.self, forKey: .indexedFileCount)
        self.skippedFileCount = try container.decode(Int.self, forKey: .skippedFileCount)
        self.total = try container.decode(CodexLocalUsageTotals.self, forKey: .total)
        self.projects = try container.decode([CodexLocalProjectUsage].self, forKey: .projects)
        self.sessions = try container.decodeIfPresent([CodexLocalSessionUsage].self, forKey: .sessions) ?? []
        self.modelBreakdowns = try container.decodeIfPresent(
            [CodexLocalUsageModelBreakdown].self,
            forKey: .modelBreakdowns) ?? []
        self.daily = try container.decode([CodexLocalUsageDailyPoint].self, forKey: .daily)
        self.sourceStatus = try container.decodeIfPresent(
            CodexLocalProjectUsageSourceStatus.self,
            forKey: .sourceStatus) ?? .complete
        self.modelsAnalytics = try container.decodeIfPresent(
            CodexModelsAnalyticsPayload.self,
            forKey: .modelsAnalytics)
    }

    /// An aggregate without per-project detail cannot render the inspector
    /// truthfully. It should trigger a sidecar-backed refresh instead of
    /// publishing empty charts and session lists beside valid totals.
    public var hasInspectorDetail: Bool {
        let projectsAreComplete = self.projects.allSatisfy { project in
            guard (project.totals.totalTokens ?? 0) > 0 else { return true }
            return !project.daily.isEmpty && (project.sessionCount == 0 || !project.topSessions.isEmpty)
        }
        let sessionsAreComplete = self.sessions.allSatisfy { session in
            guard (session.totals.totalTokens ?? 0) > 0 else { return true }
            return !session.daily.isEmpty
        }
        return projectsAreComplete && sessionsAreComplete
    }
}

extension CodexLocalProjectUsageSnapshot {
    func hidingPersonalInformation(_ isEnabled: Bool) -> Self {
        guard isEnabled else { return self }
        var hidden = self
        hidden.rootsFingerprint = [:]
        hidden.projects = self.projects.map { $0.hidingPersonalInformation() }
        hidden.sessions = self.sessions.map { $0.hidingPersonalInformation() }
        return hidden
    }
}

public enum CodexLocalProjectUsageSourceStatus: String, Sendable, Codable, Equatable {
    case complete
    case catalogMissing
    case catalogLocked
    case catalogCorrupt
    case catalogIncompatible
    case catalogUnreadable

    public var isPartial: Bool {
        self != .complete
    }

    init(catalog: CodexThreadCatalogCompleteness) {
        switch catalog {
        case .complete:
            self = .complete
        case let .unavailable(failure):
            switch failure {
            case .missing: self = .catalogMissing
            case .locked: self = .catalogLocked
            case .corrupt: self = .catalogCorrupt
            case .incompatible: self = .catalogIncompatible
            case .unreadable: self = .catalogUnreadable
            }
        }
    }
}

public enum CodexLocalUsageSeverity: String, Sendable, Codable, Equatable {
    case normal
    case elevated
    case high
}

public enum CodexLocalCostCoverage: String, Sendable, Codable, Equatable {
    case known
    case partial
    case unavailable
}

public struct CodexLocalCostEstimate: Sendable, Codable, Equatable {
    public let knownUSD: Double
    public let unknownTokens: Int

    public init(knownUSD: Double = 0, unknownTokens: Int = 0) {
        self.knownUSD = max(0, knownUSD)
        self.unknownTokens = max(0, unknownTokens)
    }

    private enum LegacyKeys: String, CodingKey {
        case estimatedCostUSD
        case hasUnknownCost
    }

    fileprivate init(legacy decoder: Decoder, totals: CodexLocalUsageTotals) throws {
        let values = try decoder.container(keyedBy: LegacyKeys.self)
        try self.init(
            estimatedCostUSD: values.decodeIfPresent(Double.self, forKey: .estimatedCostUSD),
            hasUnknownCost: values.decodeIfPresent(Bool.self, forKey: .hasUnknownCost) ?? false,
            totals: totals)
    }

    fileprivate init(estimatedCostUSD: Double?, hasUnknownCost: Bool, totals: CodexLocalUsageTotals) {
        self.init(knownUSD: estimatedCostUSD ?? 0, unknownTokens: hasUnknownCost ? totals.totalTokens ?? 0 : 0)
    }

    public var coverage: CodexLocalCostCoverage {
        if self.unknownTokens == 0 {
            return .known
        }
        return self.knownUSD > 0 ? .partial : .unavailable
    }

    public var knownUSDOrNil: Double? {
        self.knownUSD > 0 || self.unknownTokens == 0 ? self.knownUSD : nil
    }
}

public struct CodexLocalProjectUsage: Sendable, Codable, Identifiable, Equatable {
    public let id: String
    public private(set) var displayName: String
    public private(set) var path: String?
    public let totals: CodexLocalUsageTotals
    public let costEstimate: CodexLocalCostEstimate
    public let usageSeverity: CodexLocalUsageSeverity?
    public let sessionCount: Int
    public let latestActivity: Date?
    public let topModel: String?
    public private(set) var topSessions: [CodexLocalSessionUsage]
    public let modelBreakdowns: [CodexLocalUsageModelBreakdown]
    /// Raw daily totals belonging to this project. The presentation layer
    /// applies cache inclusion and cost visibility without re-indexing.
    public let daily: [CodexLocalUsageDailyPoint]

    public var severity: CodexLocalUsageSeverity {
        self.usageSeverity ?? .normal
    }

    public var estimatedCostUSD: Double? {
        self.costEstimate.knownUSDOrNil
    }

    public var hasUnknownCost: Bool {
        self.costEstimate.unknownTokens > 0
    }

    public init(
        id: String,
        displayName: String,
        path: String?,
        totals: CodexLocalUsageTotals,
        estimatedCostUSD: Double?,
        hasUnknownCost: Bool,
        sessionCount: Int,
        latestActivity: Date?,
        topModel: String?,
        topSessions: [CodexLocalSessionUsage],
        modelBreakdowns: [CodexLocalUsageModelBreakdown],
        daily: [CodexLocalUsageDailyPoint] = [],
        usageSeverity: CodexLocalUsageSeverity = .normal)
    {
        self.id = id
        self.displayName = displayName
        self.path = path
        self.totals = totals
        self.costEstimate = CodexLocalCostEstimate(
            estimatedCostUSD: estimatedCostUSD, hasUnknownCost: hasUnknownCost, totals: totals)
        self.usageSeverity = usageSeverity
        self.sessionCount = sessionCount
        self.latestActivity = latestActivity
        self.topModel = topModel
        self.topSessions = topSessions
        self.modelBreakdowns = modelBreakdowns
        self.daily = daily
    }

    public init(
        id: String,
        displayName: String,
        path: String?,
        totals: CodexLocalUsageTotals,
        costEstimate: CodexLocalCostEstimate,
        sessionCount: Int,
        latestActivity: Date?,
        topModel: String?,
        topSessions: [CodexLocalSessionUsage],
        modelBreakdowns: [CodexLocalUsageModelBreakdown],
        daily: [CodexLocalUsageDailyPoint] = [],
        usageSeverity: CodexLocalUsageSeverity? = nil)
    {
        self.id = id
        self.displayName = displayName
        self.path = path
        self.totals = totals
        self.costEstimate = costEstimate
        self.usageSeverity = usageSeverity
        self.sessionCount = sessionCount
        self.latestActivity = latestActivity
        self.topModel = topModel
        self.topSessions = topSessions
        self.modelBreakdowns = modelBreakdowns
        self.daily = daily
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case displayName
        case path
        case totals
        case costEstimate
        case sessionCount
        case latestActivity
        case topModel
        case topSessions
        case modelBreakdowns
        case daily
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.displayName = try container.decode(String.self, forKey: .displayName)
        self.path = try container.decodeIfPresent(String.self, forKey: .path)
        self.totals = try container.decode(CodexLocalUsageTotals.self, forKey: .totals)
        self.costEstimate = try container.decodeIfPresent(CodexLocalCostEstimate.self, forKey: .costEstimate)
            ?? CodexLocalCostEstimate(legacy: decoder, totals: self.totals)
        // Severity is a display projection and intentionally is not persisted.
        self.usageSeverity = nil
        self.sessionCount = try container.decode(Int.self, forKey: .sessionCount)
        self.latestActivity = try container.decodeIfPresent(Date.self, forKey: .latestActivity)
        self.topModel = try container.decodeIfPresent(String.self, forKey: .topModel)
        self.topSessions = try container.decodeIfPresent([CodexLocalSessionUsage].self, forKey: .topSessions) ?? []
        self.modelBreakdowns = try container.decodeIfPresent(
            [CodexLocalUsageModelBreakdown].self,
            forKey: .modelBreakdowns) ?? []
        self.daily = try container.decodeIfPresent([CodexLocalUsageDailyPoint].self, forKey: .daily) ?? []
    }
}

extension CodexLocalProjectUsage {
    fileprivate func hidingPersonalInformation() -> Self {
        var hidden = self
        hidden.displayName = self.id == CodexLocalProjectRootResolver.chatsProjectId
            ? CodexLocalProjectRootResolver.chatsDisplayName
            : "Workspace"
        hidden.path = nil
        hidden.topSessions = self.topSessions.map { $0.hidingPersonalInformation() }
        return hidden
    }
}

public struct CodexLocalSessionUsage: Sendable, Codable, Identifiable, Equatable {
    /// Semantic fallback used when Codex did not persist a title. UI layers
    /// localize this value instead of storing a localization key in Core.
    public static let localChatFallbackTitle = "Local Codex chat"

    public let id: String
    public let projectId: String
    public private(set) var displayTitle: String
    public private(set) var cwd: String?
    public let startedAt: Date?
    public let latestActivity: Date?
    public let totals: CodexLocalUsageTotals
    public let costEstimate: CodexLocalCostEstimate
    public let topModel: String?
    public let daily: [CodexLocalUsageDailyPoint]

    public init(
        id: String,
        projectId: String,
        displayTitle: String,
        cwd: String?,
        startedAt: Date?,
        latestActivity: Date?,
        totals: CodexLocalUsageTotals,
        estimatedCostUSD: Double?,
        hasUnknownCost: Bool,
        topModel: String?,
        daily: [CodexLocalUsageDailyPoint] = [])
    {
        self.id = id
        self.projectId = projectId
        self.displayTitle = displayTitle
        self.cwd = cwd
        self.startedAt = startedAt
        self.latestActivity = latestActivity
        self.totals = totals
        self.costEstimate = CodexLocalCostEstimate(
            estimatedCostUSD: estimatedCostUSD, hasUnknownCost: hasUnknownCost, totals: totals)
        self.topModel = topModel
        self.daily = daily
    }

    public var estimatedCostUSD: Double? {
        self.costEstimate.knownUSDOrNil
    }

    public var hasUnknownCost: Bool {
        self.costEstimate.unknownTokens > 0
    }

    public init(
        id: String,
        projectId: String,
        displayTitle: String,
        cwd: String?,
        startedAt: Date?,
        latestActivity: Date?,
        totals: CodexLocalUsageTotals,
        costEstimate: CodexLocalCostEstimate,
        topModel: String?,
        daily: [CodexLocalUsageDailyPoint] = [])
    {
        self.id = id
        self.projectId = projectId
        self.displayTitle = displayTitle
        self.cwd = cwd
        self.startedAt = startedAt
        self.latestActivity = latestActivity
        self.totals = totals
        self.costEstimate = costEstimate
        self.topModel = topModel
        self.daily = daily
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.projectId = try container.decode(String.self, forKey: .projectId)
        self.displayTitle = try container.decode(String.self, forKey: .displayTitle)
        self.cwd = try container.decodeIfPresent(String.self, forKey: .cwd)
        self.startedAt = try container.decodeIfPresent(Date.self, forKey: .startedAt)
        self.latestActivity = try container.decodeIfPresent(Date.self, forKey: .latestActivity)
        self.totals = try container.decode(CodexLocalUsageTotals.self, forKey: .totals)
        self.costEstimate = try container.decodeIfPresent(CodexLocalCostEstimate.self, forKey: .costEstimate)
            ?? CodexLocalCostEstimate(legacy: decoder, totals: self.totals)
        self.topModel = try container.decodeIfPresent(String.self, forKey: .topModel)
        self.daily = try container.decodeIfPresent([CodexLocalUsageDailyPoint].self, forKey: .daily) ?? []
    }
}

extension CodexLocalSessionUsage {
    fileprivate func hidingPersonalInformation() -> Self {
        var hidden = self
        hidden.displayTitle = Self.localChatFallbackTitle
        hidden.cwd = nil
        return hidden
    }
}

public struct CodexLocalUsageTotals: Sendable, Codable, Equatable {
    public let inputTokens: Int?
    public let cachedInputTokens: Int?
    public let outputTokens: Int?
    public let reasoningOutputTokens: Int?
    public let totalTokens: Int?

    public init(
        inputTokens: Int?,
        cachedInputTokens: Int?,
        outputTokens: Int?,
        reasoningOutputTokens: Int? = nil,
        totalTokens: Int?)
    {
        self.inputTokens = inputTokens
        self.cachedInputTokens = cachedInputTokens
        self.outputTokens = outputTokens
        self.reasoningOutputTokens = reasoningOutputTokens
        self.totalTokens = totalTokens
    }

    public static let unknown = CodexLocalUsageTotals(
        inputTokens: nil,
        cachedInputTokens: nil,
        outputTokens: nil,
        totalTokens: nil)

    public static let empty = CodexLocalUsageTotals(
        inputTokens: 0,
        cachedInputTokens: 0,
        outputTokens: 0,
        totalTokens: 0)

    public func adding(_ other: CodexLocalUsageTotals) -> CodexLocalUsageTotals {
        CodexLocalUsageTotals(
            inputTokens: Self.add(self.inputTokens, other.inputTokens),
            cachedInputTokens: Self.add(self.cachedInputTokens, other.cachedInputTokens),
            outputTokens: Self.add(self.outputTokens, other.outputTokens),
            reasoningOutputTokens: Self.add(self.reasoningOutputTokens, other.reasoningOutputTokens),
            totalTokens: Self.add(self.totalTokens, other.totalTokens))
    }

    private static func add(_ lhs: Int?, _ rhs: Int?) -> Int? {
        guard let lhs else { return rhs }
        guard let rhs else { return lhs }
        return lhs + rhs
    }
}

public struct CodexLocalUsageModelBreakdown: Sendable, Codable, Identifiable, Equatable {
    public var id: String {
        self.model
    }

    public let model: String
    public let totals: CodexLocalUsageTotals
    public let costEstimate: CodexLocalCostEstimate

    public init(
        model: String,
        totals: CodexLocalUsageTotals,
        estimatedCostUSD: Double?,
        hasUnknownCost: Bool)
    {
        self.model = model
        self.totals = totals
        self.costEstimate = CodexLocalCostEstimate(
            estimatedCostUSD: estimatedCostUSD, hasUnknownCost: hasUnknownCost, totals: totals)
    }

    public var estimatedCostUSD: Double? {
        self.costEstimate.knownUSDOrNil
    }

    public var hasUnknownCost: Bool {
        self.costEstimate.unknownTokens > 0
    }

    public init(model: String, totals: CodexLocalUsageTotals, costEstimate: CodexLocalCostEstimate) {
        self.model = model
        self.totals = totals
        self.costEstimate = costEstimate
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.model = try container.decode(String.self, forKey: .model)
        self.totals = try container.decode(CodexLocalUsageTotals.self, forKey: .totals)
        self.costEstimate = try container.decodeIfPresent(CodexLocalCostEstimate.self, forKey: .costEstimate)
            ?? CodexLocalCostEstimate(legacy: decoder, totals: self.totals)
    }
}

public struct CodexLocalUsageDailyPoint: Sendable, Codable, Identifiable, Equatable {
    public var id: String {
        self.day
    }

    public let day: String
    public let totalTokens: Int
    public let cachedInputTokens: Int?
    public let estimatedCostUSD: Double?

    public init(
        day: String,
        totalTokens: Int,
        cachedInputTokens: Int? = nil,
        estimatedCostUSD: Double?)
    {
        self.day = day
        self.totalTokens = totalTokens
        self.cachedInputTokens = cachedInputTokens
        self.estimatedCostUSD = estimatedCostUSD
    }
}
