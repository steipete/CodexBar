import Foundation

public struct CodexSpendControlsMonthlyUsageResponse: Decodable, Sendable {
    private static let inactiveEnforcementModes: Set<String> = ["none", "off", "disabled", "no_limit"]

    public let currentMonthUsage: Double?
    public let effectiveMonthlyLimit: EffectiveMonthlyLimit?
    private let currentMonthUsageWasUnmappable: Bool
    private let usesCredits: Bool

    enum CodingKeys: String, CodingKey {
        case balanceUnit = "balance_unit"
        case currentMonthUsage = "current_month_usage"
        case effectiveMonthlyLimit = "effective_monthly_limit"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.usesCredits = !container.hasNonNilValue(.balanceUnit)
            || (try? container.decode(String.self, forKey: .balanceUnit))?.lowercased() == "credit"
        let decodedUsage = Self.decodeFlexibleDoubleResult(container, forKey: .currentMonthUsage)
        self.currentMonthUsage = decodedUsage.value
        self.currentMonthUsageWasUnmappable = decodedUsage.unmappable
        self.effectiveMonthlyLimit = try container.decodeIfPresent(
            EffectiveMonthlyLimit.self,
            forKey: .effectiveMonthlyLimit)
    }

    public var monthlyLimitMappingFailed: Bool {
        guard let monthly = self.effectiveMonthlyLimit,
              monthly.limitWasUnmappable || (monthly.limit ?? 0) > 0 else { return false }
        if monthly.enforcementModeWasUnmappable { return true }
        return !self.hasInactiveEnforcement && (monthly.limitWasUnmappable || self.currentMonthUsageWasUnmappable)
    }

    private var hasInactiveEnforcement: Bool {
        guard let mode = self.effectiveMonthlyLimit?.enforcementMode?.lowercased() else { return false }
        return Self.inactiveEnforcementModes.contains(mode)
    }

    var uncappedCreditsUsed: Double? {
        guard self.usesCredits, let used = self.currentMonthUsage, used >= 0 else { return nil }
        if let monthly = self.effectiveMonthlyLimit, !self.hasInactiveEnforcement {
            guard monthly.limit == nil, !monthly.limitWasUnmappable, !monthly.enforcementModeWasUnmappable
            else { return nil }
        }
        return used
    }

    public func codexCreditLimitSnapshot(updatedAt: Date) -> CodexCreditLimitSnapshot? {
        guard let limit = self.effectiveMonthlyLimit?.limit, limit > 0 else { return nil }
        if self.hasInactiveEnforcement {
            return nil
        }

        let used = max(0, self.currentMonthUsage ?? 0)
        let remainingPercent = max(0, min(100, 100 - (used / limit * 100)))
        return CodexCreditLimitSnapshot(
            used: used,
            limit: limit,
            remainingPercent: remainingPercent,
            resetsAt: nil,
            updatedAt: updatedAt)
    }

    public struct EffectiveMonthlyLimit: Decodable, Sendable {
        public let limit: Double?
        public let limitWasUnmappable: Bool
        public let enforcementMode: String?
        public let enforcementModeWasUnmappable: Bool
        public let limitMode: String?

        enum CodingKeys: String, CodingKey {
            case limit
            case enforcementMode = "enforcement_mode"
            case limitMode = "limit_mode"
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let decodedLimit = CodexSpendControlsMonthlyUsageResponse.decodeFlexibleDoubleResult(
                container,
                forKey: .limit)
            self.limit = decodedLimit.value
            self.limitWasUnmappable = decodedLimit.unmappable
            self.enforcementMode = try? container.decodeIfPresent(String.self, forKey: .enforcementMode)
            self.enforcementModeWasUnmappable = self.enforcementMode == nil && container
                .hasNonNilValue(.enforcementMode)
            self.limitMode = try? container.decodeIfPresent(String.self, forKey: .limitMode)
        }
    }

    fileprivate static func decodeFlexibleDoubleResult<Key: CodingKey>(
        _ container: KeyedDecodingContainer<Key>,
        forKey key: Key) -> (value: Double?, unmappable: Bool)
    {
        guard container.hasNonNilValue(key) else { return (nil, false) }
        guard let value = CodexSpendControlNumber.double(container, forKey: key), value.isFinite else {
            return (nil, true)
        }
        return (value, false)
    }
}

enum CodexSpendControlsMonthlyUsageGate {
    static func shouldFetch(response: CodexUsageResponse) -> Bool {
        guard response.resolvedIndividualLimit?.codexCreditLimitSnapshot(updatedAt: Date()) == nil,
              response.spendControlPresent
        else { return false }

        return switch response.planType {
        case .guest, .free, .go, .plus, .pro:
            false
        case .team, .business, .education, .quorum, .k12, .enterprise, .edu, .freeWorkspace, .unknown, nil:
            true
        }
    }
}
