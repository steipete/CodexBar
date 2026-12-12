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

private enum AntigravityModelFamily {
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
    let selectionPriority: Int?
    let isImage: Bool
    let isLite: Bool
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
        accountPlan: String?,
        source: AntigravityModelQuotaSource = .local)
    {
        self.modelQuotas = []
        self.accountEmail = accountEmail
        self.accountPlan = accountPlan
        self.source = source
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
        let fallbackQuota: AntigravityModelQuota? = if primaryQuota == nil, secondaryQuota == nil {
            switch self.source {
            case .local:
                Self.fallbackRepresentative(in: normalized.filter {
                    $0.family == .unknown &&
                        Self.isSelectableTextModel($0) &&
                        $0.quota.remainingFraction != nil
                })
            case .remote:
                nil
            }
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
        let ordinaryIDs = Set(Self.sessionCadenceAliases.union(["weekly"]).map {
            Self.quotaSummaryWindowIDPrefix + "gemini-" + $0
        })
        let ordinary = known.filter { window in
            var id = window.id.lowercased().replacingOccurrences(of: "_", with: "-")
            if id.hasSuffix(" limit") {
                id.removeLast(" limit".count)
            }
            return ordinaryIDs.contains(id)
        }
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
            let sortedBuckets = group.buckets.sorted {
                Self.quotaBucketSortRank($0) < Self.quotaBucketSortRank($1)
            }

            return sortedBuckets.map { bucket in
                let bucketTitle = Self.displayTitle(forQuotaBucket: bucket)
                let remainingPercent = Self.remainingPercent(from: bucket.remainingFraction)
                let usedPercent = remainingPercent.map { 100 - $0 } ?? 0
                let window = RateWindow(
                    usedPercent: usedPercent,
                    windowMinutes: Self.windowMinutes(forQuotaBucket: bucket),
                    resetsAt: bucket.resetTime,
                    resetDescription: bucket.resetDescription)
                return NamedRateWindow(
                    id: Self.quotaSummaryWindowIDPrefix + bucket.bucketId,
                    title: "\(groupTitle) \(bucketTitle)",
                    window: window,
                    usageKnown: !bucket.disabled && bucket.remainingFraction != nil)
            }
        }
    }

    public static func isQuotaSummaryWindowID(_ id: String) -> Bool {
        id.hasPrefix(self.quotaSummaryWindowIDPrefix)
    }

    private static let quotaSummaryWindowIDPrefix = "antigravity-quota-summary-"

    private static func remainingPercent(from remainingFraction: Double?) -> Double? {
        guard let remainingFraction else { return nil }
        return max(0, min(100, remainingFraction * 100))
    }

    private static func displayTitle(forQuotaGroup group: AntigravityQuotaSummaryGroup) -> String {
        let title = group.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercasedTitle = title.lowercased()
        // A versioned group such as "Gemini 4 Argon" is a separate quota; keep its own name.
        if lowercasedTitle.contains("gemini"), !title.contains(where: \.isNumber) {
            return "Gemini"
        }
        if lowercasedTitle.contains("claude") || lowercasedTitle.contains("gpt") {
            return "Claude/GPT"
        }
        return title.isEmpty ? "Quota" : title
    }

    private static func displayTitle(forQuotaBucket bucket: AntigravityQuotaSummaryBucket) -> String {
        switch self.quotaBucketKind(for: bucket) {
        case .session:
            "5-hour"
        case .weekly:
            "weekly"
        case .other:
            bucket.displayName
        }
    }

    private static func windowMinutes(forQuotaBucket bucket: AntigravityQuotaSummaryBucket) -> Int? {
        switch self.quotaBucketKind(for: bucket) {
        case .session:
            300
        case .weekly:
            10080
        case .other:
            nil
        }
    }

    private enum QuotaBucketKind {
        case session
        case weekly
        case other
    }

    private static func quotaGroupSortRank(_ group: AntigravityQuotaSummaryGroup) -> Int {
        switch self.displayTitle(forQuotaGroup: group) {
        case "Gemini": 0
        case "Claude/GPT": 1
        default: 2
        }
    }

    private static func quotaBucketSortRank(_ bucket: AntigravityQuotaSummaryBucket) -> Int {
        switch self.quotaBucketKind(for: bucket) {
        case .session:
            0
        case .weekly:
            1
        case .other:
            2
        }
    }

    private static func quotaBucketKind(for bucket: AntigravityQuotaSummaryBucket) -> QuotaBucketKind {
        let candidates = Self.quotaCadenceCandidates(for: bucket)
        if !candidates.isDisjoint(with: Self.sessionCadenceAliases) {
            return .session
        }
        if candidates.contains("weekly") {
            return .weekly
        }
        return .other
    }

    private static let sessionCadenceAliases: Set<String> = [
        "session",
        "5h",
        "5-hour",
        "five hour",
        "five-hour",
    ]

    private static func quotaCadenceCandidates(for bucket: AntigravityQuotaSummaryBucket) -> Set<String> {
        let explicit = bucket.window?.trimmingCharacters(in: .whitespacesAndNewlines)
        let values = if let explicit, !explicit.isEmpty {
            [explicit]
        } else {
            [bucket.bucketId, bucket.displayName]
        }
        var candidates: Set<String> = []
        for rawValue in values {
            let normalized = rawValue
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: "_", with: "-")
            guard !normalized.isEmpty else { continue }

            var normalizedCandidates = [normalized]
            if normalized.hasSuffix(" limit") {
                normalizedCandidates.append(String(normalized.dropLast(" limit".count)))
            }
            for candidate in normalizedCandidates {
                candidates.insert(candidate)
                for alias in Self.sessionCadenceAliases.union(["weekly"])
                    where candidate.hasSuffix("-\(alias)")
                {
                    candidates.insert(alias)
                }
            }
        }
        return candidates
    }

    static func quotaDisplayLabel(_ quota: AntigravityModelQuota) -> String {
        let trimmed = quota.label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty || trimmed == quota.modelId else { return quota.label }
        return Self.humanizedModelID(Self.canonicalModelID(quota.modelId))
    }

    /// Retired Flash generations (opencodex lesson): Google removes previous Flash from CCA
    /// almost immediately after a successor ships. Keep old picker selections routable and
    /// prevent stale payloads from republishing dead wire ids as separate rows.
    private static let retiredFlashTiers: [String: String] = [
        "gemini-3.6-flash": "gemini-3.7-flash",
        "gemini-3.6-flash-low": "gemini-3.7-flash",
        "gemini-3.6-flash-medium": "gemini-3.7-flash",
        "gemini-3.6-flash-high": "gemini-3.7-flash",
        "gemini-3.5-flash-extra-low": "gemini-3.7-flash",
        "gemini-3.5-flash-low": "gemini-3.7-flash",
        "gemini-3.5-flash-mid": "gemini-3.7-flash",
        "gemini-3.5-flash-high": "gemini-3.7-flash",
        "gemini-3-flash-agent": "gemini-3.7-flash",
    ]

    static func canonicalModelID(_ modelId: String) -> String {
        let key = modelId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return Self.retiredFlashTiers[key] ?? modelId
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
        // 1. Family rank: claude=0, geminiPro=1, geminiFlash=2, unknown=3
        let lhsFamilyRank = Self.familyRank(lhs.family)
        let rhsFamilyRank = Self.familyRank(rhs.family)
        if lhsFamilyRank != rhsFamilyRank {
            return lhsFamilyRank < rhsFamilyRank
        }

        // 2. Version descending (newer first); nil version sorts after non-nil
        switch (lhs.version, rhs.version) {
        case let (.some(lv), .some(rv)):
            if lv != rv {
                return lv > rv
            }
        case (.some, .none):
            return true
        case (.none, .some):
            return false
        case (.none, .none):
            break
        }

        // 3. Tier ascending: High(0) < Medium(1) < Low(2)
        if lhs.tier != rhs.tier {
            return lhs.tier < rhs.tier
        }

        // 4. Label tiebreaker
        return lhs.quota.label.localizedCaseInsensitiveCompare(rhs.quota.label) == .orderedAscending
    }

    private static func familyRank(_ family: AntigravityModelFamily) -> Int {
        switch family {
        case .claudeModels: 0
        case .gpt: 1
        case .geminiPro: 2
        case .geminiFlash: 3
        case .unknown: 4
        }
    }

    private static func isSummaryCandidate(_ model: AntigravityNormalizedModel) -> Bool {
        self.usagePool(for: model) != nil && self.isSelectableTextModel(model)
    }

    private static func isSelectableTextModel(_ model: AntigravityNormalizedModel) -> Bool {
        !model.isLite && !model.isAutocomplete && !model.isImage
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
        let family = Self.family(forModelID: modelId, label: label)

        let isLite = modelId.contains("lite") || label.contains("lite")
        let isAutocomplete = modelId.contains("autocomplete") || label.contains("autocomplete") || modelId
            .hasPrefix("tab_")
        let isImage = modelId.contains("image") || label.contains("image")
        let isSelectableTextModel = !isLite && !isAutocomplete && !isImage
        let isLowPriorityGeminiPro = modelId.contains("pro-low")
            || (label.contains("pro") && label.contains("low"))

        let selectionPriority: Int? = switch family {
        case .claudeModels, .gpt:
            0
        case .geminiPro:
            if isLowPriorityGeminiPro, isSelectableTextModel {
                0
            } else if isSelectableTextModel {
                1
            } else {
                nil
            }
        case .geminiFlash:
            isSelectableTextModel ? 0 : nil
        case .unknown:
            nil
        }

        let version = Self.parseVersion(from: label)
        let tier = Self.parseTier(from: label, modelId: modelId)

        return AntigravityNormalizedModel(
            quota: canonicalQuota,
            family: family,
            selectionPriority: selectionPriority,
            isImage: isImage,
            isLite: isLite,
            isAutocomplete: isAutocomplete,
            version: version,
            tier: tier)
    }

    private static func parseVersion(from label: String) -> AntigravityModelVersion? {
        // Accept either "." or "-" between major and minor so a raw model id used as the
        // label when displayName is missing (e.g. "gemini-3-1-pro-low") still parses 3.1.
        guard let regex = try? NSRegularExpression(pattern: #"(\d+)(?:[.\-](\d+))?"#) else { return nil }
        let nsLabel = label as NSString
        let range = NSRange(location: 0, length: nsLabel.length)
        guard let match = regex.firstMatch(in: label, options: [], range: range) else { return nil }
        let majorRange = Range(match.range(at: 1), in: label)
        guard let majorRange, let major = Int(label[majorRange]) else { return nil }
        let minor: Int = if match.range(at: 2).location != NSNotFound,
                            let minorRange = Range(match.range(at: 2), in: label),
                            let parsed = Int(label[minorRange])
        {
            parsed
        } else {
            0
        }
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
        guard !candidates.isEmpty else { return nil }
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
        guard !models.contains(where: { Self.usagePool(for: $0) == .geminiAI && Self.isSummaryCandidate($0) }) else {
            return nil
        }
        let candidates = models.filter {
            $0.family == .unknown &&
                Self.isSelectableTextModel($0) &&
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
            guard representedQuotas[pool] == nil else { return nil }
            let candidates = summaryCandidates.filter { Self.usagePool(for: $0) == pool }
            guard let resetOnly = candidates.first(where: { model in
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
                let pool = Self.usagePool(for: model) ?? (model.isAutocomplete ? .geminiAI : nil)
                let matchingPoolQuotas: [AntigravityModelQuota] = if model.family == .unknown,
                                                                     Self.isSelectableTextModel(model)
                {
                    Self.isUnclassifiedGeminiModel(model)
                        ? representedQuotas[.geminiAI].map { [$0] } ?? []
                        : Array(representedQuotas.values)
                } else if source == .remote {
                    pool.flatMap { representedQuotas[$0] }.map { [$0] } ?? []
                } else {
                    []
                }
                return model.quota.modelId == compactFallbackModelID || Self.shouldShowDistinctExtraWindow(
                    model,
                    matchingPoolQuotas: matchingPoolQuotas)
            }
            .sorted(by: Self.modelOrderPrecedes)
            .map { m in
                NamedRateWindow(
                    id: m.quota.modelId == compactFallbackModelID
                        ? Self.compactFallbackWindowID(modelID: m.quota.modelId)
                        : m.quota.modelId,
                    title: Self.quotaDisplayLabel(m.quota),
                    window: Self.rateWindow(for: m.quota),
                    usageKnown: m.quota.remainingFraction != nil)
            }

        return resetOnlyPoolWindows + distinctWindows
    }

    private static func compactFallbackWindowID(modelID: String) -> String {
        "antigravity-compact-fallback-\(modelID)"
    }

    private static func shouldShowDistinctExtraWindow(
        _ model: AntigravityNormalizedModel,
        matchingPoolQuotas: [AntigravityModelQuota]) -> Bool
    {
        guard !self.isSummaryCandidate(model) else { return false }
        if let reset = model.quota.resetTime,
           let fraction = model.quota.remainingFraction,
           matchingPoolQuotas.contains(where: { poolQuota in
               reset == poolQuota.resetTime && fraction == poolQuota.remainingFraction
           })
        {
            return false
        }
        if model.quota.remainingFraction == nil {
            return model.quota.resetTime != nil || model.quota.resetDescription != nil
        }
        return model.quota.remainingPercent < 99.9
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

    private static func family(forModelID modelId: String, label: String) -> AntigravityModelFamily {
        let modelIDFamily = Self.family(from: modelId)
        if modelIDFamily != .unknown {
            return modelIDFamily
        }
        return Self.family(from: label)
    }

    /// Provider-specific by design: model family classification via string matching.
    private static func family(from text: String) -> AntigravityModelFamily {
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
        return .unknown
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
            "Antigravity CLI is signed out. Run agy in a terminal to sign in, then retry."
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
        if let invalid = Self.invalidCode(response.code) {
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

    static func invalidCode(_ code: CodeValue?) -> String? {
        guard let code else { return nil }
        if code.isOK { return nil }
        return "\(code.rawValue)"
    }

    static func parseDate(_ value: String) -> Date? {
        if let date = ISO8601DateFormatter().date(from: value) {
            return date
        }
        if let seconds = Double(value) {
            return Date(timeIntervalSince1970: seconds)
        }
        return nil
    }
}
