import Foundation

extension ProviderMenuCardPresentation {
    static let oneConsoleQuota = ProviderMenuCardPresentation(
        showsPrimaryBalanceDescription: true,
        showsSecondaryBalanceDescription: true,
        hidesPrimaryResetWithoutDate: true,
        extraRateWindowUsesResetDescriptionAsDetail: { $0.id == "monthly" })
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
        return UsageSnapshot(
            primary: monthlyIsPrimary ? self.monthlyWindow : primary,
            secondary: secondary,
            extraRateWindows: monthlyIsPrimary ? nil : self.monthlyWindow.map {
                [NamedRateWindow(id: "monthly", title: "Monthly", window: $0)]
            },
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
