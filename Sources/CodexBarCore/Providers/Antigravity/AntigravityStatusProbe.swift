import Foundation

public struct AntigravityStatusSnapshot: Sendable {
    let groups: [AntigravityQuotaSummaryGroup]

    var hasKnownQuotaSummary: Bool {
        self.groups.contains { group in
            group.buckets.contains { !$0.disabled && $0.remainingFraction != nil }
        }
    }

    public func toUsageSnapshot(updatedAt: Date = Date()) throws -> UsageSnapshot {
        let namedWindows = self.quotaSummaryWindows()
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
            accountEmail: nil,
            accountOrganization: nil,
            loginMethod: nil)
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

    private func quotaSummaryWindows() -> [NamedRateWindow] {
        let sortedGroups = self.groups.sorted {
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
