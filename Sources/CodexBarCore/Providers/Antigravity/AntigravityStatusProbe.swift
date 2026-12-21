import Foundation

public struct AntigravityModelQuota: Sendable {
    public let label: String
    public let modelId: String
    public let remainingFraction: Double?
    public let resetTime: Date?
    public let resetDescription: String?

    public init(
        label: String,
        modelId: String,
        remainingFraction: Double?,
        resetTime: Date?,
        resetDescription: String?)
    {
        self.label = label
        self.modelId = modelId
        self.remainingFraction = remainingFraction
        self.resetTime = resetTime
        self.resetDescription = resetDescription
    }

    public var remainingPercent: Double {
        guard let remainingFraction else { return 0 }
        return max(0, min(100, remainingFraction * 100))
    }
}

private enum AntigravityModelFamily: Int {
    case claudeModels
    case gpt
    case geminiPro
    case geminiFlash
    case unknown
}

private enum AntigravityUsagePool: Hashable {
    case geminiAI
    case claudeGPT

    var id: String {
        switch self {
        case .geminiAI: "antigravity-gemini"
        case .claudeGPT: "antigravity-claude-gpt"
        }
    }

    var title: String {
        switch self {
        case .geminiAI: "Gemini Models"
        case .claudeGPT: "Claude and GPT models"
        }
    }
}

private struct AntigravityModelVersion: Comparable {
    let major: Int
    let minor: Int

    static func < (lhs: AntigravityModelVersion, rhs: AntigravityModelVersion) -> Bool {
        (lhs.major, lhs.minor) < (rhs.major, rhs.minor)
    }
}

private struct AntigravityNormalizedModel {
    let quota: AntigravityModelQuota
    let family: AntigravityModelFamily
    let isSelectableTextModel: Bool
    let isAutocomplete: Bool
    let version: AntigravityModelVersion?
    let tier: Int
}

public enum AntigravityModelQuotaSource: Sendable {
    case local
    case remote
}

public struct AntigravityStatusSnapshot: Sendable {
    public let modelQuotas: [AntigravityModelQuota]
    public let accountEmail: String?
    public let accountPlan: String?
    public let source: AntigravityModelQuotaSource
    let quotaSummary: AntigravityQuotaSummary?

    var hasKnownQuotaSummary: Bool {
        self.quotaSummary?.groups.contains { group in
            group.buckets.contains { !$0.disabled && $0.remainingFraction != nil }
        } == true
    }

    public init(
        modelQuotas: [AntigravityModelQuota],
        accountEmail: String?,
        accountPlan: String?,
        source: AntigravityModelQuotaSource = .remote)
    {
        self.modelQuotas = modelQuotas
        self.accountEmail = accountEmail
        self.accountPlan = accountPlan
        self.source = source
        self.quotaSummary = nil
    }

    init(
        quotaSummary: AntigravityQuotaSummary,
        accountEmail: String?,
        accountPlan: String?)
    {
        self.modelQuotas = []
        self.accountEmail = accountEmail
        self.accountPlan = accountPlan
        self.source = .local
        self.quotaSummary = quotaSummary
    }

    public func toUsageSnapshot() throws -> UsageSnapshot {
        if let quotaSummary {
            return try Self.usageSnapshot(
                from: quotaSummary,
                accountEmail: self.accountEmail,
                accountPlan: self.accountPlan)
        }

        guard !self.modelQuotas.isEmpty else {
            throw AntigravityStatusProbeError.parseFailed("No quota models available")
        }

        let normalized = self.modelQuotas.map(Self.normalizeModel)
        let summaryCandidates = normalized.filter(Self.isSummaryCandidate)
        let primaryQuota = Self.representative(for: .geminiAI, in: summaryCandidates)
            ?? Self.sharedUnclassifiedGeminiRepresentative(in: normalized)
        let secondaryQuota = Self.representative(for: .claudeGPT, in: summaryCandidates)
        let fallbackQuota: AntigravityModelQuota? = if self.source == .local, primaryQuota == nil,
                                                       secondaryQuota == nil
        {
            Self.fallbackRepresentative(in: normalized.filter {
                $0.family == .unknown && $0.isSelectableTextModel && $0.quota.remainingFraction != nil
            })
        } else {
            nil
        }

        let primary = primaryQuota.map(Self.rateWindow(for:))
        let secondary = secondaryQuota.map(Self.rateWindow(for:))
        let extraWindows = Self.extraRateWindows(
            from: normalized,
            summaryCandidates: summaryCandidates,
            compactFallbackModelID: fallbackQuota?.modelId,
            representedQuotas: [.geminiAI: primaryQuota, .claudeGPT: secondaryQuota].compactMapValues(\.self),
            source: self.source)

        let identity = ProviderIdentitySnapshot(
            providerID: .antigravity,
            accountEmail: self.accountEmail,
            accountOrganization: nil,
            loginMethod: self.accountPlan)
        return UsageSnapshot(
            primary: primary,
            secondary: secondary,
            tertiary: nil,
            extraRateWindows: extraWindows.isEmpty ? nil : extraWindows,
            updatedAt: Date(),
            identity: identity)
    }

    static func usageSnapshot(
        from quotaSummary: AntigravityQuotaSummary,
        accountEmail: String?,
        accountPlan: String?,
        updatedAt: Date = Date()) throws -> UsageSnapshot
    {
        let namedWindows = Self.quotaSummaryWindows(from: quotaSummary)
        guard !namedWindows.isEmpty else {
            throw AntigravityStatusProbeError.parseFailed("No quota buckets available")
        }

        let primary = Self.quotaSummaryRepresentative(
            matching: .gemini,
            in: namedWindows)
        let secondary = Self.quotaSummaryRepresentative(
            matching: .claudeGPT,
            in: namedWindows)

        let identity = ProviderIdentitySnapshot(
            providerID: .antigravity,
            accountEmail: accountEmail,
            accountOrganization: nil,
            loginMethod: accountPlan)
        return UsageSnapshot(
            primary: primary,
            secondary: secondary,
            tertiary: nil,
            extraRateWindows: namedWindows,
            updatedAt: updatedAt,
            identity: identity)
    }

    private static func quotaSummaryRepresentative(
        matching family: AntigravityQuotaFamilyVisibility.KnownFamily,
        in windows: [NamedRateWindow]) -> RateWindow?
    {
        let known = windows.filter {
            $0.usageKnown && AntigravityQuotaFamilyVisibility.knownFamily(windowID: $0.id, title: $0.title) == family
        }
        let ordinary = known.filter { Self.ordinaryGeminiIDs.contains(Self.normalizedCadence($0.id)) }
        return (ordinary.isEmpty ? known : ordinary)
            .max { lhs, rhs in
                if lhs.window.usedPercent != rhs.window.usedPercent {
                    return lhs.window.usedPercent < rhs.window.usedPercent
                }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedDescending
            }?
            .window
    }

    private static func quotaSummaryWindows(from quotaSummary: AntigravityQuotaSummary) -> [NamedRateWindow] {
        let sortedGroups = quotaSummary.groups.sorted {
            Self.quotaGroupSortRank($0) < Self.quotaGroupSortRank($1)
        }

        return sortedGroups.flatMap { group in
            let groupTitle = Self.displayTitle(forQuotaGroup: group)
            let buckets = group.buckets.map { ($0, Self.cadence(for: $0)) }
            let weeklyLimitReached = buckets.contains { bucket, cadence in
                cadence.minutes == 10080 && !bucket.disabled && bucket.remainingFraction == 0
            }
            return buckets.sorted { $0.1.rank < $1.1.rank }.map { bucket, cadence in
                let window = RateWindow(
                    usedPercent: bucket.remainingFraction.map { 100 - max(0, min(100, $0 * 100)) } ?? 0,
                    windowMinutes: cadence.minutes,
                    resetsAt: bucket.resetTime,
                    resetDescription: bucket.resetDescription)
                return NamedRateWindow(
                    id: Self.quotaSummaryWindowIDPrefix + bucket.bucketId,
                    title: "\(groupTitle) \(cadence.title)",
                    window: window,
                    usageKnown: !bucket.disabled && bucket.remainingFraction != nil,
                    isBlockedByWeeklyLimit: weeklyLimitReached && cadence.minutes == 300 && bucket.disabled &&
                        bucket.remainingFraction.map { (0...1).contains($0) } == true)
            }
        }
    }

    public static func isQuotaSummaryWindowID(_ id: String) -> Bool {
        id.hasPrefix(self.quotaSummaryWindowIDPrefix)
    }

    private static let quotaSummaryWindowIDPrefix = "antigravity-quota-summary-"

    private static func displayTitle(forQuotaGroup group: AntigravityQuotaSummaryGroup) -> String {
        let title = group.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercasedTitle = title.lowercased()
        // A versioned group such as "Gemini 4 Argon" is a separate quota; keep its own name.
        if lowercasedTitle.contains("gemini"), !title.contains(where: \.isNumber) {
            return "Gemini"
        }
        // agy can retain an older group name. Only an explicit roster overrides it, never incidental prose.
        let prefix = "models within this group:"
        if let description = group.description?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           description.hasPrefix(prefix)
        {
            let roster = description.dropFirst(prefix.count)
            if roster.split(separator: ",").allSatisfy({ Self.thirdPartyFamilyLabel(in: String($0)) != nil }),
               let family = Self.thirdPartyFamilyLabel(in: String(roster))
            {
                return family
            }
        }
        return Self.thirdPartyFamilyLabel(in: lowercasedTitle) ?? (title.isEmpty ? "Quota" : title)
    }

    private static func thirdPartyFamilyLabel(in lowercased: String) -> String? {
        // Provider-specific by design: Antigravity quota groups name model families, not CodexBar providers.
        let hasClaude = lowercased.contains("claude")
        let hasGPT = lowercased.contains("gpt") || lowercased.contains("openai")
        switch (hasClaude, hasGPT) {
        case (true, true):
            return "Claude/GPT"
        case (true, false):
            return "Claude"
        case (false, true):
            return "GPT"
        case (false, false):
            return nil
        }
    }

    package static func singleThirdPartyLabel(in snapshot: UsageSnapshot) -> String? {
        var label: String?
        for row in snapshot.extraRateWindows ?? [] where AntigravityQuotaFamilyVisibility.knownFamily(
            windowID: row.id, title: row.title) == .claudeGPT
        {
            guard let family = self.thirdPartyFamilyLabel(in: row.title.lowercased()), family != "Claude/GPT",
                  label == nil || label == family else { return nil }
            label = family
        }
        return label
    }

    private static func quotaGroupSortRank(_ group: AntigravityQuotaSummaryGroup) -> Int {
        switch self.displayTitle(forQuotaGroup: group) {
        case "Gemini": 0
        case "Claude/GPT", "Claude", "GPT": 1
        default: 2
        }
    }

    private static let sessionCadenceAliases = ["session", "5h", "5-hour", "five hour", "five-hour"]
    private static let ordinaryGeminiIDs = Set((sessionCadenceAliases + ["weekly"]).map {
        quotaSummaryWindowIDPrefix + "gemini-" + $0
    })

    private static func normalizedCadence(_ value: String) -> String {
        var normalized = value.lowercased().replacingOccurrences(of: "_", with: "-")
        if normalized.hasSuffix(" limit") {
            normalized.removeLast(" limit".count)
        }
        return normalized
    }

    private static func cadence(for bucket: AntigravityQuotaSummaryBucket)
    -> (rank: Int, title: String, minutes: Int?) {
        let explicit = bucket.window?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let values = explicit.isEmpty ? [bucket.bucketId, bucket.displayName] : [explicit]
        let candidates = values.map { Self.normalizedCadence($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        func matches(_ alias: String) -> Bool {
            candidates.contains { $0 == alias || $0.hasSuffix("-\(alias)") }
        }
        if Self.sessionCadenceAliases.contains(where: matches) { return (0, "5-hour", 300) }
        if matches("weekly") { return (1, "weekly", 10080) }
        return (2, bucket.displayName, nil)
    }

    static func quotaDisplayLabel(_ quota: AntigravityModelQuota) -> String {
        let trimmed = quota.label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty || trimmed == quota.modelId else { return quota.label }
        return Self.humanizedModelID(quota.modelId)
    }

    /// Collapse retired Flash wire IDs before selecting representatives and building rows.
    private static let retiredFlashTiers: Set<String> = [
        "gemini-3.6-flash",
        "gemini-3.6-flash-low",
        "gemini-3.6-flash-medium",
        "gemini-3.6-flash-high",
        "gemini-3.5-flash-extra-low",
        "gemini-3.5-flash-low",
        "gemini-3.5-flash-mid",
        "gemini-3.5-flash-high",
        "gemini-3-flash-agent",
    ]

    static func canonicalModelID(_ modelId: String) -> String {
        let key = modelId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return Self.retiredFlashTiers.contains(key) ? "gemini-3.7-flash" : modelId
    }

    static func humanizedModelID(_ modelId: String) -> String {
        let canonical = Self.canonicalModelID(modelId)
        let parts = canonical.split(separator: "-").map(String.init)
        var words: [String] = []
        var index = 0

        while index < parts.count {
            let part = parts[index]
            if Self.isSingleDigit(part), index + 1 < parts.count, Self.isSingleDigit(parts[index + 1]) {
                var versionParts = [part]
                index += 1
                while index < parts.count, Self.isSingleDigit(parts[index]) {
                    versionParts.append(parts[index])
                    index += 1
                }
                words.append(versionParts.joined(separator: "."))
                continue
            }

            if part.allSatisfy({ $0.isNumber || $0 == "." }) {
                words.append(part)
            } else if Self.modelLabelAcronyms.contains(part.lowercased()) {
                words.append(part.uppercased())
            } else {
                words.append(part.prefix(1).uppercased() + part.dropFirst())
            }
            index += 1
        }

        return words.joined(separator: " ")
    }

    private static let modelLabelAcronyms: Set<String> = ["ai", "api", "gpt", "oss"]

    private static func isSingleDigit(_ value: String) -> Bool {
        value.count == 1 && value.allSatisfy(\.isNumber)
    }

    private static func rateWindow(for quota: AntigravityModelQuota) -> RateWindow {
        RateWindow(
            usedPercent: 100 - quota.remainingPercent,
            windowMinutes: nil,
            resetsAt: quota.resetTime,
            resetDescription: quota.resetDescription)
    }

    private static func modelOrderPrecedes(
        _ lhs: AntigravityNormalizedModel,
        _ rhs: AntigravityNormalizedModel) -> Bool
    {
        if lhs.family != rhs.family {
            return lhs.family.rawValue < rhs.family.rawValue
        }
        if lhs.version != rhs.version {
            guard let left = lhs.version else { return false }
            guard let right = rhs.version else { return true }
            return left > right
        }
        if lhs.tier != rhs.tier {
            return lhs.tier < rhs.tier
        }

        return lhs.quota.label.localizedCaseInsensitiveCompare(rhs.quota.label) == .orderedAscending
    }

    private static func isSummaryCandidate(_ model: AntigravityNormalizedModel) -> Bool {
        model.family != .unknown && model.isSelectableTextModel
    }

    private static func normalizeModel(_ quota: AntigravityModelQuota) -> AntigravityNormalizedModel {
        let canonicalQuota: AntigravityModelQuota = {
            let canonicalId = Self.canonicalModelID(quota.modelId)
            guard canonicalId != quota.modelId else { return quota }
            return AntigravityModelQuota(
                label: quota.label,
                modelId: canonicalId,
                remainingFraction: quota.remainingFraction,
                resetTime: quota.resetTime,
                resetDescription: quota.resetDescription)
        }()
        let modelId = canonicalQuota.modelId.lowercased()
        let label = canonicalQuota.label.lowercased()
        let family = Self.family(from: modelId) ?? Self.family(from: label) ?? .unknown

        let isLite = modelId.contains("lite") || label.contains("lite")
        let isAutocomplete = modelId.contains("autocomplete") || label.contains("autocomplete") || modelId
            .hasPrefix("tab_")
        let isImage = modelId.contains("image") || label.contains("image")
        let version = Self.parseVersion(from: label)
        let tier = Self.parseTier(from: label, modelId: modelId)

        return AntigravityNormalizedModel(
            quota: canonicalQuota,
            family: family,
            isSelectableTextModel: !isLite && !isAutocomplete && !isImage,
            isAutocomplete: isAutocomplete,
            version: version,
            tier: tier)
    }

    /// Raw model IDs may separate the major and minor version with a dash.
    private static let versionPattern = try? NSRegularExpression(pattern: #"(\d+)(?:[.\-](\d+))?"#)

    private static func parseVersion(from label: String) -> AntigravityModelVersion? {
        let range = NSRange(label.startIndex..., in: label)
        guard let match = self.versionPattern?.firstMatch(in: label, range: range),
              let majorRange = Range(match.range(at: 1), in: label),
              let major = Int(label[majorRange]) else { return nil }
        let minor = Range(match.range(at: 2), in: label).flatMap { Int(label[$0]) } ?? 0
        return AntigravityModelVersion(major: major, minor: minor)
    }

    private static func parseTier(from label: String, modelId: String) -> Int {
        let combined = label + " " + modelId
        if combined.contains("high") { return 0 }
        if combined.contains("medium") { return 1 }
        if combined.contains("low") { return 2 }
        return 1
    }

    private static func representative(
        for pool: AntigravityUsagePool,
        in models: [AntigravityNormalizedModel]) -> AntigravityModelQuota?
    {
        let candidates = models.filter {
            Self.usagePool(for: $0) == pool && $0.quota.remainingFraction != nil
        }
        return candidates.min { lhs, rhs in
            if lhs.quota.remainingPercent != rhs.quota.remainingPercent {
                return lhs.quota.remainingPercent < rhs.quota.remainingPercent
            }
            switch (lhs.quota.resetTime, rhs.quota.resetTime) {
            case let (.some(left), .some(right)) where left != right:
                return left < right
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                return lhs.quota.label.localizedCaseInsensitiveCompare(rhs.quota.label) == .orderedAscending
            }
        }?.quota
    }

    private static func fallbackRepresentative(in models: [AntigravityNormalizedModel]) -> AntigravityModelQuota? {
        models.min { lhs, rhs in
            if lhs.quota.remainingPercent != rhs.quota.remainingPercent {
                return lhs.quota.remainingPercent < rhs.quota.remainingPercent
            }
            return lhs.quota.label.localizedCaseInsensitiveCompare(rhs.quota.label) == .orderedAscending
        }?.quota
    }

    /// Fallback Gemini representative only when no ordinary Pro/Flash models exist and every
    /// known unclassified selectable Gemini text model shares one exact fraction and concrete reset.
    private static func sharedUnclassifiedGeminiRepresentative(
        in models: [AntigravityNormalizedModel]) -> AntigravityModelQuota?
    {
        guard !models.contains(where: { Self.usagePool(for: $0) == .geminiAI && $0.isSelectableTextModel }) else {
            return nil
        }
        let candidates = models.filter {
            $0.family == .unknown &&
                $0.isSelectableTextModel &&
                Self.isUnclassifiedGeminiModel($0) &&
                $0.quota.remainingFraction != nil
        }
        guard let first = candidates.first,
              let expectedFraction = first.quota.remainingFraction,
              let expectedReset = first.quota.resetTime,
              candidates.allSatisfy({
                  $0.quota.remainingFraction == expectedFraction && $0.quota.resetTime == expectedReset
              })
        else {
            return nil
        }
        return candidates.min(by: Self.modelOrderPrecedes)?.quota
    }

    /// Provider-specific by design: fallback Gemini pool detection when Pro/Flash models are absent.
    private static func isUnclassifiedGeminiModel(_ model: AntigravityNormalizedModel) -> Bool {
        model.quota.modelId.lowercased().contains("gemini")
            || model.quota.label.lowercased().contains("gemini")
    }

    private static func extraRateWindows(
        from models: [AntigravityNormalizedModel],
        summaryCandidates: [AntigravityNormalizedModel],
        compactFallbackModelID: String?,
        representedQuotas: [AntigravityUsagePool: AntigravityModelQuota],
        source: AntigravityModelQuotaSource) -> [NamedRateWindow]
    {
        let resetOnlyPoolWindows = [AntigravityUsagePool.geminiAI, .claudeGPT].compactMap { pool -> NamedRateWindow? in
            guard representedQuotas[pool] == nil, let resetOnly = summaryCandidates.first(where: { model in
                Self.usagePool(for: model) == pool &&
                    model.quota.remainingFraction == nil &&
                    (model.quota.resetTime != nil || model.quota.resetDescription != nil)
            }) else {
                return nil
            }
            return NamedRateWindow(
                id: pool.id,
                title: pool.title,
                window: Self.rateWindow(for: resetOnly.quota),
                usageKnown: false)
        }

        let distinctWindows = Dictionary(grouping: models, by: { $0.quota.modelId.lowercased() })
            .values
            .compactMap { group -> AntigravityNormalizedModel? in
                // Retired Flash mapping can collapse multiple wire ids to one canonical id;
                // keep the most constrained (lowest remaining) to avoid duplicate windows.
                group.min { lhs, rhs in
                    if (lhs.quota.remainingFraction != nil) != (rhs.quota.remainingFraction != nil) {
                        return lhs.quota.remainingFraction != nil
                    }
                    if lhs.quota.remainingPercent != rhs.quota.remainingPercent {
                        return lhs.quota.remainingPercent < rhs.quota.remainingPercent
                    }
                    return lhs.quota.label < rhs.quota.label
                }
            }
            .filter { model in
                if model.quota.modelId == compactFallbackModelID { return true }
                guard !Self.isSummaryCandidate(model) else { return false }
                guard let fraction = model.quota.remainingFraction else {
                    return model.quota.resetTime != nil || model.quota.resetDescription != nil
                }
                guard model.quota.remainingPercent < 99.9 else { return false }
                guard let reset = model.quota.resetTime else { return true }

                func mirrors(_ quota: AntigravityModelQuota?) -> Bool {
                    quota?.resetTime == reset && quota?.remainingFraction == fraction
                }
                if model.family == .unknown, model.isSelectableTextModel {
                    return Self.isUnclassifiedGeminiModel(model)
                        ? !mirrors(representedQuotas[.geminiAI])
                        : !representedQuotas.values.contains(where: mirrors)
                }
                let pool = Self.usagePool(for: model) ?? (model.isAutocomplete ? .geminiAI : nil)
                return source != .remote || !mirrors(pool.flatMap { representedQuotas[$0] })
            }
            .sorted(by: Self.modelOrderPrecedes)
            .map { m in
                NamedRateWindow(
                    id: m.quota.modelId == compactFallbackModelID
                        ? "antigravity-compact-fallback-\(m.quota.modelId)"
                        : m.quota.modelId,
                    title: Self.quotaDisplayLabel(m.quota),
                    window: Self.rateWindow(for: m.quota),
                    usageKnown: m.quota.remainingFraction != nil)
            }

        return resetOnlyPoolWindows + distinctWindows
    }

    private static func usagePool(for model: AntigravityNormalizedModel) -> AntigravityUsagePool? {
        switch model.family {
        case .geminiPro, .geminiFlash:
            .geminiAI
        case .claudeModels, .gpt:
            .claudeGPT
        case .unknown:
            nil
        }
    }

    /// Provider-specific by design: model family classification via string matching.
    private static func family(from text: String) -> AntigravityModelFamily? {
        if text.contains("claude") {
            return .claudeModels
        }
        if text.contains("gpt") || text.contains("openai") {
            return .gpt
        }
        if text.contains("gemini"), text.contains("pro") {
            return .geminiPro
        }
        if text.contains("gemini"), text.contains("flash") {
            return .geminiFlash
        }
        return nil
    }
}

/// Retained for the optional CLI JSON field; no live plan-debug probe remains.
public struct AntigravityPlanInfoSummary: Sendable, Codable, Equatable {
    public let planName: String?
    public let planDisplayName: String?
    public let displayName: String?
    public let productName: String?
    public let planShortName: String?
}

public enum AntigravityStatusProbeError: LocalizedError, Sendable, Equatable {
    case notRunning
    case apiError(String)
    case parseFailed(String)
    /// A failed `agy usage --json` invocation, without raw subprocess output.
    case cliReportFailed(AntigravityCLIPrintFailure)
    case timedOut
    case authenticationRequired
    case requiresUpdate

    public var errorDescription: String? {
        switch self {
        case .notRunning:
            "Antigravity CLI not found. Install agy v1.5.22 or later and sign in with agy in a terminal."
        case let .apiError(message):
            Self.apiErrorDescription(message)
        case let .parseFailed(message):
            "Could not parse Antigravity quota: \(message)"
        case let .cliReportFailed(failure):
            "Antigravity CLI usage report failed: \(failure.message)"
        case .timedOut:
            "Antigravity quota request timed out."
        case .authenticationRequired:
            "Antigravity CLI is signed out. Run agy login in a terminal, then refresh."
        case .requiresUpdate:
            "Update agy to v1.5.22 or later to read Antigravity quota."
        }
    }

    private static func apiErrorDescription(_ message: String) -> String {
        if message.contains("HTTP 401") || message.contains("HTTP 403") {
            return AntigravityStatusProbeError.authenticationRequired.localizedDescription
        }
        return "Antigravity API error: \(message)"
    }
}

public enum AntigravityStatusProbe {
    public static func parseUserStatusResponse(_ data: Data) throws -> AntigravityStatusSnapshot {
        let decoder = JSONDecoder()
        let response = try decoder.decode(UserStatusResponse.self, from: data)
        if let invalid = response.code?.failure {
            throw AntigravityStatusProbeError.apiError(invalid)
        }
        guard let userStatus = response.userStatus else {
            throw AntigravityStatusProbeError.parseFailed("Missing userStatus")
        }

        let modelConfigs = userStatus.cascadeModelConfigData?.clientModelConfigs ?? []
        let models = modelConfigs.compactMap(Self.quotaFromConfig(_:))
        let email = userStatus.email
        // Prefer userTier.name (actual subscription tier) over planInfo (shows "Pro" for Ultra users)
        let planName = userStatus.userTier?.preferredName ?? userStatus.planStatus?.planInfo?.preferredName

        return AntigravityStatusSnapshot(
            modelQuotas: models,
            accountEmail: email,
            accountPlan: planName,
            source: .local)
    }

    private static func quotaFromConfig(_ config: ModelConfig) -> AntigravityModelQuota? {
        guard let quota = config.quotaInfo else { return nil }
        let reset = quota.resetTime.flatMap { Self.parseDate($0) }
        return AntigravityModelQuota(
            label: config.label,
            modelId: config.modelOrAlias.model,
            remainingFraction: quota.remainingFraction,
            resetTime: reset,
            resetDescription: nil)
    }

    /// agy uses the Unix epoch (or zero time) for an untouched quota with no reset scheduled.
    static func knownReset(_ date: Date) -> Date? {
        let timestamp = date.timeIntervalSince1970
        return timestamp.isFinite && timestamp > 0 ? date : nil
    }

    static func parseDate(_ value: String) -> Date? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let date = ISO8601DateParser.parse(trimmed) {
            return Self.knownReset(date)
        }
        if let seconds = Double(trimmed), seconds.isFinite {
            return Self.knownReset(Date(timeIntervalSince1970: seconds))
        }
        return nil
    }
}
