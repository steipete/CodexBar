import Foundation

public struct MiniMaxUsageSnapshot: Sendable {
    public private(set) var planName: String?
    public let availablePrompts: Int?
    public let currentPrompts: Int?
    public let remainingPrompts: Int?
    public let windowMinutes: Int?
    public let usedPercent: Double?
    public let resetsAt: Date?
    public let updatedAt: Date
    public let services: [MiniMaxServiceUsage]?
    public private(set) var billingSummary: MiniMaxBillingSummary?
    public let pointsBalance: Double?
    public private(set) var subscriptionExpiresAt: Date?
    public private(set) var subscriptionRenewsAt: Date?

    public var primaryService: MiniMaxServiceUsage? {
        self.orderedQuotaServices.first
    }

    public var secondaryService: MiniMaxServiceUsage? {
        self.orderedQuotaServices.dropFirst().first
    }

    public var tertiaryService: MiniMaxServiceUsage? {
        self.orderedQuotaServices.dropFirst(2).first
    }

    public var orderedQuotaServices: [MiniMaxServiceUsage] {
        /// Swift's stable sort keeps equal-ranked services in response order.
        func rank(_ service: MiniMaxServiceUsage) -> (Int, Int) {
            let window = service.windowType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return (service.isPrimaryTextQuotaLane ? 0 : 1, window == "weekly" ? 1 : 0)
        }
        return self.services?.sorted { rank($0) < rank($1) } ?? []
    }

    public init(
        planName: String?,
        availablePrompts: Int?,
        currentPrompts: Int?,
        remainingPrompts: Int?,
        windowMinutes: Int?,
        usedPercent: Double?,
        resetsAt: Date?,
        updatedAt: Date,
        services: [MiniMaxServiceUsage]? = nil,
        billingSummary: MiniMaxBillingSummary? = nil,
        pointsBalance: Double? = nil,
        subscriptionExpiresAt: Date? = nil,
        subscriptionRenewsAt: Date? = nil)
    {
        self.planName = planName
        self.availablePrompts = availablePrompts
        self.currentPrompts = currentPrompts
        self.remainingPrompts = remainingPrompts
        self.windowMinutes = windowMinutes
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.updatedAt = updatedAt
        self.services = services
        self.billingSummary = billingSummary
        self.pointsBalance = pointsBalance
        self.subscriptionExpiresAt = subscriptionExpiresAt
        self.subscriptionRenewsAt = subscriptionRenewsAt
    }

    public func withBillingSummary(_ billingSummary: MiniMaxBillingSummary?) -> MiniMaxUsageSnapshot {
        var copy = self
        copy.billingSummary = billingSummary
        return copy
    }

    func withPlanNameIfMissing(_ planName: String?) -> MiniMaxUsageSnapshot {
        guard self.planName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false,
              let name = planName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return self }
        var copy = self
        copy.planName = name
        return copy
    }

    func withSubscriptionMetadata(_ metadata: MiniMaxSubscriptionMetadata) -> MiniMaxUsageSnapshot {
        var copy = self
        if let name = metadata.planName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            copy.planName = name
        }
        copy.subscriptionExpiresAt = metadata.subscriptionExpiresAt ?? self.subscriptionExpiresAt
        copy.subscriptionRenewsAt = metadata.subscriptionRenewsAt ?? self.subscriptionRenewsAt
        return copy
    }
}

extension MiniMaxUsageSnapshot {
    public func toUsageSnapshot() -> UsageSnapshot {
        let services = self.orderedQuotaServices
        let windows = services.prefix(3).map(self.rateWindow(for:))
        let primary = windows.first ?? RateWindow(
            usedPercent: max(0, min(100, self.usedPercent ?? 0)),
            windowMinutes: self.windowMinutes,
            resetsAt: self.resetsAt,
            resetDescription: self.limitDescription())

        let planName = self.planName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let loginMethod = (planName?.isEmpty ?? true) ? nil : planName
        let identity = ProviderIdentitySnapshot(
            providerID: .minimax,
            accountEmail: nil,
            accountOrganization: nil,
            loginMethod: loginMethod)

        return UsageSnapshot(
            primary: primary,
            secondary: windows.dropFirst().first,
            tertiary: windows.dropFirst(2).first,
            providerCost: self.pointsBalanceSnapshot(),
            details: self.detailSections(services: services),
            subscriptionExpiresAt: self.subscriptionExpiresAt,
            subscriptionRenewsAt: self.subscriptionRenewsAt,
            updatedAt: self.updatedAt,
            identity: identity)
    }

    private func detailSections(services: [MiniMaxServiceUsage]) -> [ProviderDetailSection] {
        var sections: [ProviderDetailSection] = []
        if !services.isEmpty {
            let nameCounts = services.reduce(into: [String: Int]()) { $0[$1.displayName, default: 0] += 1 }
            sections.append(.makeSection(title: "Quota services", rows: services.map { service in
                let label = (nameCounts[service.displayName] ?? 0) > 1
                    ? "\(service.displayName) · \(service.windowType)"
                    : service.displayName
                let value = service.isUnlimited
                    ? "Unlimited"
                    : "\(service.usage.formatted()) / \(service.limit.formatted())"
                return .makeRow(
                    label: label,
                    value: value,
                    secondaryValue: "\(Self.percentString(service.percent)) · \(service.resetDescription)")
            }))
        }
        if let billing = self.billingSummary {
            var rows: [ProviderDetailSection.Row] = [
                .makeRow(label: "Today tokens", value: billing.todayTokens.formatted()),
                .makeRow(label: "30d tokens", value: billing.last30DaysTokens.formatted()),
                .makeRow(label: "Today cash", value: billing.todayCash.map(Self.cashString) ?? "—"),
                .makeRow(label: "Models", value: "\(billing.topModels.count)"),
            ]
            if let topModel = billing.topModels.first {
                rows.append(.makeRow(label: "Top model", value: topModel.name))
            }
            if let topMethod = billing.topMethods.first {
                rows.append(.makeRow(label: "Top method", value: topMethod.name))
            }
            if let cash = billing.last30DaysCash {
                rows.append(.makeRow(label: "30d cash", value: Self.cashString(cash)))
            }
            sections.append(.makeSection(
                title: "Billing history",
                rows: rows,
                chart: billing.daily.isEmpty ? nil : .makeChart(
                    title: "Daily tokens",
                    unit: "tokens",
                    points: billing.daily.map { ($0.day, Double($0.tokens)) })))
        }
        return sections
    }

    private static func percentString(_ value: Double) -> String {
        value == value.rounded() ? String(format: "%.0f%% used", value) : String(format: "%.1f%% used", value)
    }

    private static func cashString(_ value: Double) -> String {
        String(format: "%.2f", max(0, value))
    }

    private func rateWindow(for service: MiniMaxServiceUsage) -> RateWindow {
        let windowMinutes = self.windowMinutes(for: service)
        return RateWindow(
            usedPercent: max(0, min(100, service.percent)),
            windowMinutes: windowMinutes,
            resetsAt: service.resetsAt,
            resetDescription: service.resetDescription)
    }

    private func limitDescription() -> String? {
        guard let availablePrompts, availablePrompts > 0 else {
            return self.windowDescription()
        }

        if let windowDescription = self.windowDescription() {
            return "\(availablePrompts) prompts / \(windowDescription)"
        }
        return "\(availablePrompts) prompts"
    }

    private func windowDescription() -> String? {
        guard let windowMinutes, windowMinutes > 0 else { return nil }
        if windowMinutes % (24 * 60) == 0 {
            let days = windowMinutes / (24 * 60)
            return "\(days) \(days == 1 ? "day" : "days")"
        }
        if windowMinutes % 60 == 0 {
            let hours = windowMinutes / 60
            return "\(hours) \(hours == 1 ? "hour" : "hours")"
        }
        return "\(windowMinutes) \(windowMinutes == 1 ? "minute" : "minutes")"
    }

    private func windowMinutes(for service: MiniMaxServiceUsage) -> Int? {
        let windowType = service.windowType.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)

        // Handle "Today" case - 24 hours = 1440 minutes
        if windowType == "today" {
            return 24 * 60
        }
        if windowType == "weekly" {
            return 7 * 24 * 60
        }

        // Handle time duration formats like "5 hours", "30 minutes", etc.
        let components = windowType.split(separator: " ")
        guard components.count >= 2, let value = Int(components[0]) else { return nil }
        switch components[1] {
        case "hour", "hours", "h", "hr", "hrs":
            return value * 60
        case "minute", "minutes", "min", "mins", "m":
            return value
        case "day", "days", "d":
            return value * 24 * 60
        default:
            return nil
        }
    }

    private func pointsBalanceSnapshot() -> ProviderCostSnapshot? {
        guard let pointsBalance, pointsBalance >= 0 else { return nil }
        return ProviderCostSnapshot(
            used: pointsBalance,
            limit: 0,
            currencyCode: "Points",
            period: "MiniMax points balance",
            updatedAt: self.updatedAt)
    }
}
