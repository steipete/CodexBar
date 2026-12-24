import Foundation

extension ProviderMenuCardPresentation {
    static let oneConsoleQuota = ProviderMenuCardPresentation(
        showsPrimaryBalanceDescription: true,
        showsSecondaryBalanceDescription: true,
        hidesPrimaryResetWithoutDate: true,
        extraRateWindowUsesResetDescriptionAsDetail: { $0.id == "monthly" || $0.id == OneConsoleAddOn.windowID })
}

extension ProviderUsagePresentation {
    static func oneConsoleTokenPlan(rateWindowLabeler: RateWindowLabeler? = nil) -> Self {
        Self(
            rateWindowLabeler: rateWindowLabeler,
            extraRateWindowSelector: { $0.extraRateWindows ?? [] },
            iconWindowResolver: { context in
                let snapshot = context.snapshot
                return ProviderUsageWindowPair(
                    primary: snapshot.primary,
                    secondary: Self.exhaustedMonth(snapshot) ?? snapshot.secondary)
            },
            menuBarBalanceDetailLabels: [OneConsoleAddOn.balanceLabel],
            legacyMenuBarShowsBalance: false,
            menuBarWindowResolver: { context in
                guard context.metric == .automatic, let month = Self.exhaustedMonth(context.snapshot)
                else { return .unhandled }
                return .resolved(month)
            },
            primaryBindingQuotaLanes: [.secondary],
            menuCard: .oneConsoleQuota,
            optionalDetails: .init(
                hiddenTitlesWithoutOptionalUsage: [OneConsoleAddOn.detailTitle],
                hiddenWindowIDsWithoutOptionalUsage: [OneConsoleAddOn.windowID]))
    }

    /// Only the monthly plan can cap rolling windows. Purchased packs are independent.
    private static func exhaustedMonth(_ snapshot: UsageSnapshot) -> RateWindow? {
        snapshot.extraRateWindows?.first { $0.id == "monthly" && $0.usageKnown && $0.window.usedPercent >= 100 }?.window
    }
}

struct OneConsoleAddOn: Sendable {
    typealias Request = @Sendable () async throws -> Data

    static let api = "zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/addon/summary"
    static let windowID = "addon"
    static let detailTitle = "Add-on balance"
    static let balanceLabel = "Balance"

    static func commodityCode(mainland: Bool) -> String {
        mainland ? "sfm_tokenplansoloaddon_public_cn" : "sfm_tokenplansoloaddon_public_intl"
    }

    let total: Double
    let remaining: Double
    let count: Int
    let expiresAt: Date?

    init?(data: Data) {
        guard let payload = try? AlibabaTokenPlanUsageFetcher.validatedPayload(from: data),
              let summary = OneConsoleJSON.findObject(containingAnyOf: ["activeCount"], in: payload),
              let active = OneConsoleJSON.finiteNumber(summary["activeCount"]), let count = Int(exactly: active),
              count > 0,
              let total = OneConsoleJSON.finiteNumber(summary["totalCredits"]), total > 0,
              let remaining = OneConsoleJSON.finiteNumber(summary["remainingCredits"]), (0...total).contains(remaining)
        else { return nil }
        self.count = count
        self.total = total
        self.remaining = remaining
        self.expiresAt = OneConsoleJSON.epochMilliseconds(summary["nearestExpireTime"])
    }
}

protocol OneConsoleTokenPlanSnapshot {
    var planName: String? { get }
    var usedQuota: Double? { get }
    var totalQuota: Double? { get }
    var remainingQuota: Double? { get }
    var resetsAt: Date? { get }
    var fiveHourUsedPercent: Double? { get }
    var fiveHourTotalQuota: Double? { get }
    var fiveHourResetsAt: Date? { get }
    var weeklyUsedPercent: Double? { get }
    var weeklyTotalQuota: Double? { get }
    var weeklyResetsAt: Date? { get }
    var monthlyWindow: RateWindow? { get }
    var addOn: OneConsoleAddOn? { get set }
    var addOnRequest: OneConsoleAddOn.Request? { get set }
    var updatedAt: Date { get }

    init(
        planName: String?,
        usedQuota: Double?,
        totalQuota: Double?,
        remainingQuota: Double?,
        resetsAt: Date?,
        fiveHourUsedPercent: Double?,
        fiveHourTotalQuota: Double?,
        fiveHourResetsAt: Date?,
        weeklyUsedPercent: Double?,
        weeklyTotalQuota: Double?,
        weeklyResetsAt: Date?,
        monthlyWindow: RateWindow?,
        updatedAt: Date)
}

extension OneConsoleTokenPlanSnapshot {
    func offeringAddOn(_ request: @escaping OneConsoleAddOn.Request) -> Self {
        // Qwen's legacy Team response can also arrive through the Individual endpoint.
        guard self.fiveHourUsedPercent != nil || self.weeklyUsedPercent != nil || self.monthlyWindow != nil
        else { return self }
        var snapshot = self
        snapshot.addOnRequest = request
        return snapshot
    }

    func fetchingAddOn(for context: ProviderFetchContext) async throws -> Self {
        // Guard and diagnostic commands run against a deadline and judge the plan's own limits.
        guard context.includeOptionalUsage, context.runtime == .app || context.requiresOptionalUsageCompleteness
        else { return self }
        return try await self.fetchingAddOn()
    }

    func fetchingAddOn() async throws -> Self {
        guard let addOnRequest else { return self }
        try Task.checkCancellation()
        do {
            // Long enough for `bl`, a Node program, to start and reach the console.
            let data = try await RPCRequestTimeout.run(
                seconds: 5, timeoutError: URLError(.timedOut), onTimeout: {}, operation: addOnRequest)
            try Task.checkCancellation()
            var snapshot = self
            snapshot.addOn = OneConsoleAddOn(data: data)
            return snapshot
        } catch {
            try OneConsole.checkCancellation(error)
            return self
        }
    }

    func usageSnapshot(for provider: UsageProvider) -> UsageSnapshot {
        let primary = Self.personalWindow(
            percent: self.fiveHourUsedPercent,
            total: self.fiveHourTotalQuota,
            minutes: 5 * 60,
            reset: self.fiveHourResetsAt) ?? self.teamWindow
        let secondary = Self.personalWindow(
            percent: self.weeklyUsedPercent,
            total: self.weeklyTotalQuota,
            minutes: 7 * 24 * 60,
            reset: self.weeklyResetsAt)
        let monthlyIsPrimary = primary == nil && secondary == nil
        var extras: [NamedRateWindow] = []
        if !monthlyIsPrimary, let month = self.monthlyWindow {
            extras.append(NamedRateWindow(id: "monthly", title: "Monthly", window: month))
        }
        var details: [ProviderDetailSection] = []
        if let addOn {
            let used = addOn.total - addOn.remaining
            let window = RateWindow(
                usedPercent: used / addOn.total * 100,
                windowMinutes: nil,
                resetsAt: nil,
                resetDescription: Self.detail(used, total: addOn.total, label: "used"))
            extras.append(NamedRateWindow(id: OneConsoleAddOn.windowID, title: "Add-on credits", window: window))
            let expiry = addOn.expiresAt.map {
                // Stored with the snapshot, so it must not name a day relative to the refresh.
                let date = $0.formatted(
                    .dateTime.month(.abbreviated).day().hour().minute().locale(UsageFormatter.currentLocale()))
                return addOn.count > 1 ? "Next pack expires \(date)" : "Expires \(date)"
            }
            details.append(.makeSection(title: OneConsoleAddOn.detailTitle, rows: [
                .makeRow(
                    label: OneConsoleAddOn.balanceLabel,
                    value: "\(Self.format(addOn.remaining)) credits",
                    secondaryValue: expiry),
            ]))
        }
        return UsageSnapshot(
            primary: monthlyIsPrimary ? self.monthlyWindow : primary,
            secondary: secondary,
            extraRateWindows: extras.isEmpty ? nil : extras,
            details: details,
            updatedAt: self.updatedAt,
            identity: ProviderIdentitySnapshot(
                providerID: provider.instanceID,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: OneConsoleJSON.string(self.planName)))
    }

    private var teamWindow: RateWindow? {
        guard let total = self.totalQuota, total > 0, let amount = self.usedQuota ?? self.remainingQuota else {
            return nil
        }
        let used = self.usedQuota ?? (total - amount)
        let detail = Self.detail(amount, total: total, label: self.usedQuota == nil ? "left" : "used")
        return RateWindow(
            usedPercent: max(0, min(used, total)) / total * 100,
            windowMinutes: 30 * 24 * 60,
            resetsAt: self.resetsAt,
            resetDescription: detail)
    }

    private static func personalWindow(
        percent: Double?,
        total: Double?,
        minutes: Int,
        reset: @autoclosure () -> Date?) -> RateWindow?
    {
        guard let percent else { return nil }
        let detail = total.flatMap { $0 > 0 ? self.detail($0 * percent / 100, total: $0, label: "used") : nil }
        return RateWindow(usedPercent: percent, windowMinutes: minutes, resetsAt: reset(), resetDescription: detail)
    }

    private static func detail(_ amount: Double, total: Double, label: String) -> String {
        "\(self.format(amount)) / \(self.format(total)) credits \(label)"
    }

    private static func format(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.maximumFractionDigits = value.rounded() == value ? 0 : 2
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: NSNumber(value: value)) ?? String(format: "%.2f", value)
    }
}

extension OneConsoleTokenPlanSnapshot {
    static func personalUsage(
        in expanded: Any,
        subscriptionData: Data?,
        quotaConfigData: Data?,
        defaultPlanName: String? = nil,
        now: Date,
        ratio: (Any?) -> Double? = OneConsoleJSON.number,
        resetDate: (Any?) -> Date? = OneConsoleJSON.date,
        requiresUsageForReset: Bool = false) -> Self?
    {
        guard let usage = OneConsoleJSON.findObject(
            containingAnyOf: ["per5HourPercentage", "per1WeekPercentage", "per1MonthPercentage"],
            in: expanded)
        else {
            return nil
        }

        let fiveHourPercent = OneConsoleJSON.percentagePoints(
            fromRatio: ratio(usage["per5HourPercentage"]))
        let weeklyPercent = OneConsoleJSON.percentagePoints(
            fromRatio: ratio(usage["per1WeekPercentage"]))
        let monthlyPercent = OneConsoleJSON.percentagePoints(fromRatio: ratio(usage["per1MonthPercentage"]))
        guard fiveHourPercent != nil || weeklyPercent != nil || monthlyPercent != nil else {
            return nil
        }

        func reset(_ key: String, percent: Double?) -> Date? {
            requiresUsageForReset && percent == nil ? nil : resetDate(usage[key])
        }

        let planCode = subscriptionData.flatMap(self.planCode)
        let quota = quotaConfigData.flatMap {
            self.quotaTotals(from: $0, planCode: planCode)
        }
        return Self(
            planName: planCode.map(self.displayPlanName) ?? defaultPlanName,
            usedQuota: nil,
            totalQuota: nil,
            remainingQuota: nil,
            resetsAt: nil,
            fiveHourUsedPercent: fiveHourPercent,
            fiveHourTotalQuota: quota?.fiveHour,
            fiveHourResetsAt: reset("per5HourResetTime", percent: fiveHourPercent),
            weeklyUsedPercent: weeklyPercent,
            weeklyTotalQuota: quota?.weekly,
            weeklyResetsAt: reset("per1WeekResetTime", percent: weeklyPercent),
            monthlyWindow: self.personalWindow(
                percent: monthlyPercent,
                total: quota?.monthly,
                minutes: 30 * 24 * 60,
                reset: resetDate(usage["per1MonthResetTime"])),
            updatedAt: now)
    }

    private static func planCode(from data: Data) -> String? {
        guard let raw = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let expanded = OneConsoleJSON.expandEmbeddedJSON(raw)
        let keys = ["specCode", "spec_code", "planName", "plan_name"]
        guard let plan = OneConsoleJSON.findObject(containingAnyOf: Set(keys), in: expanded) else { return nil }
        return OneConsoleJSON.firstValue(forKeys: keys, in: plan, transform: OneConsoleJSON.string)?.lowercased()
    }

    private static func displayPlanName(_ planCode: String) -> String {
        ["lite", "standard", "pro", "max"].contains(planCode) ? planCode.capitalized : planCode
    }

    private static func quotaTotals(
        from data: Data,
        planCode: String?) -> (fiveHour: Double?, weekly: Double?, monthly: Double?)?
    {
        guard let planCode,
              let raw = try? JSONSerialization.jsonObject(with: data)
        else {
            return nil
        }
        let expanded = OneConsoleJSON.expandEmbeddedJSON(raw)
        guard let value = OneConsoleJSON.findFirstValue(forKeys: [planCode], in: expanded),
              let quota = value as? [String: Any]
        else {
            return nil
        }
        return (
            OneConsoleJSON.number(quota["five_hour"] ?? quota["fiveHour"]),
            OneConsoleJSON.number(quota["weekly"]),
            OneConsoleJSON.number(quota["monthly"]))
    }
}
