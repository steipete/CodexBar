import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct KiloUsageSnapshot: Sendable {
    public let creditsUsed: Double?
    public let creditsTotal: Double?
    public let creditsRemaining: Double?
    public let passUsed: Double?
    public let passTotal: Double?
    public let passRemaining: Double?
    public let passBonus: Double?
    public let passResetsAt: Date?
    public let planName: String?
    public let autoTopUpEnabled: Bool?
    public let autoTopUpMethod: String?
    public let updatedAt: Date

    public init(
        creditsUsed: Double?,
        creditsTotal: Double?,
        creditsRemaining: Double?,
        passUsed: Double? = nil,
        passTotal: Double? = nil,
        passRemaining: Double? = nil,
        passBonus: Double? = nil,
        passResetsAt: Date? = nil,
        planName: String?,
        autoTopUpEnabled: Bool?,
        autoTopUpMethod: String?,
        updatedAt: Date)
    {
        self.creditsUsed = creditsUsed
        self.creditsTotal = creditsTotal
        self.creditsRemaining = creditsRemaining
        self.passUsed = passUsed
        self.passTotal = passTotal
        self.passRemaining = passRemaining
        self.passBonus = passBonus
        self.passResetsAt = passResetsAt
        self.planName = planName
        self.autoTopUpEnabled = autoTopUpEnabled
        self.autoTopUpMethod = autoTopUpMethod
        self.updatedAt = updatedAt
    }

    public func toUsageSnapshot() -> UsageSnapshot {
        self.toUsageSnapshot(scope: nil)
    }

    package func toUsageSnapshot(scope: KiloUsageScope?) -> UsageSnapshot {
        let credits = CreditUsage(used: self.creditsUsed, total: self.creditsTotal, remaining: self.creditsRemaining)
        let primary = credits.total.flatMap { total -> RateWindow? in
            guard total.isFinite, credits.used.isFinite else { return nil }
            return RateWindow(
                usedPercent: Self.usedPercent(credits.used, total: total),
                windowMinutes: nil,
                resetsAt: nil,
                resetDescription: "\(Self.compactNumber(credits.used))/\(Self.compactNumber(total)) credits")
        }

        return UsageSnapshot(
            primary: primary,
            secondary: self.passWindow,
            updatedAt: self.updatedAt,
            identity: ProviderIdentitySnapshot(
                providerID: .kilo,
                accountEmail: nil,
                accountOrganization: scope?.displayName,
                loginMethod: self.loginMethod))
    }

    private var passWindow: RateWindow? {
        let credits = CreditUsage(used: self.passUsed, total: self.passTotal, remaining: self.passRemaining)
        guard let total = credits.total else {
            return nil
        }

        let used = credits.used
        let bonus = max(0, self.passBonus ?? 0)
        let baseCredits = max(0, total - bonus)
        var detail = "$\(Self.currencyNumber(used)) / $\(Self.currencyNumber(baseCredits))"
        if bonus > 0 {
            detail += " (+ $\(Self.currencyNumber(bonus)) bonus)"
        }

        return RateWindow(
            usedPercent: Self.usedPercent(used, total: total),
            windowMinutes: nil,
            resetsAt: self.passResetsAt,
            resetDescription: detail)
    }

    private static func usedPercent(_ used: Double, total: Double) -> Double {
        // A zero-total window is exhausted.
        total > 0 ? min(100, max(0, (used / total) * 100)) : 100
    }

    fileprivate static func compactNumber(_ value: Double) -> String {
        String(format: value.rounded(.towardZero) == value ? "%.0f" : "%.2f", value)
    }

    private static func currencyNumber(_ value: Double) -> String {
        String(format: "%.2f", max(0, value))
    }

    private var loginMethod: String? {
        let plan = Self.trimmed(self.planName)
        guard let enabled = self.autoTopUpEnabled else { return plan }
        let method = enabled ? Self.trimmed(self.autoTopUpMethod) ?? "enabled" : "off"
        return [plan, "Auto top-up: \(method)"].compactMap(\.self).joined(separator: " · ")
    }

    fileprivate static func trimmed(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

public enum KiloUsageError: LocalizedError, Sendable, Equatable {
    case missingCredentials
    case cliSessionMissing(String)
    case cliSessionUnreadable(String)
    case cliSessionInvalid(String)
    case unauthorized
    case endpointNotFound
    case serviceUnavailable(Int)
    case networkError(String)
    case parseFailed(String)
    case apiError(Int)

    public var errorDescription: String? {
        switch self {
        case .missingCredentials:
            "Kilo API credentials missing. Set KILO_API_KEY."
        case let .cliSessionMissing(path):
            "Kilo CLI session not found at \(path). Run `kilo auth login` to create ~/.local/share/kilo/auth.json."
        case let .cliSessionUnreadable(path):
            "Kilo CLI session file is unreadable at \(path). Fix permissions or run `kilo auth login` again."
        case let .cliSessionInvalid(path):
            "Kilo CLI session file is invalid at \(path). Run `kilo auth login` to refresh auth.json."
        case .unauthorized:
            "Kilo authentication failed (401/403). Refresh KILO_API_KEY or run `kilo auth login`."
        case .endpointNotFound:
            "Kilo API endpoint not found (404). Verify the tRPC batch path and procedure names."
        case let .serviceUnavailable(statusCode):
            "Kilo API is currently unavailable (HTTP \(statusCode)). Try again later."
        case let .networkError(message):
            "Kilo network error: \(message)"
        case .parseFailed:
            "Failed to parse Kilo API response. Response format may have changed."
        case let .apiError(statusCode):
            "Kilo API request failed (HTTP \(statusCode))."
        }
    }
}

public struct KiloUsageFetcher: Sendable {
    private struct KiloPassFields {
        let planName: String?
        let used: Double?
        let total: Double?
        let remaining: Double?
        let bonus: Double?
        let resetsAt: Date?
    }

    private static let procedures = [
        "user.getCreditBlocks",
        "kiloPass.getState",
        "user.getAutoTopUpPaymentMethod",
    ]

    public static func fetchUsage(
        apiKey: String,
        scope: KiloUsageScope = .personal,
        environment: [String: String] = ProcessInfo.processInfo.environment) async throws -> KiloUsageSnapshot
    {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw KiloUsageError.missingCredentials
        }

        let baseURL = KiloSettingsReader.apiURL(environment: environment)
        let request = try self.makeRequest(baseURL: baseURL, apiKey: apiKey, scope: scope)

        let response: ProviderHTTPResponse
        do {
            response = try await ProviderHTTPClient.shared.response(for: request)
        } catch {
            throw KiloUsageError.networkError(error.localizedDescription)
        }

        try self.validate(response.statusCode)
        return try self.parseSnapshot(response.data)
    }

    static func makeRequest(baseURL: URL, apiKey: String, scope: KiloUsageScope) throws -> URLRequest {
        let url = try self.makeBatchURL(baseURL: baseURL)
        var request = self.authorizedRequest(url: url, apiKey: apiKey)
        if let orgId = scope.organizationID {
            request.setValue(orgId, forHTTPHeaderField: "X-KILOCODE-ORGANIZATIONID")
        }
        return request
    }

    private static func authorizedRequest(url: URL, apiKey: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    public static func fetchOrganizations(
        apiKey: String,
        environment: [String: String] = ProcessInfo.processInfo.environment) async throws -> [KiloOrganization]
    {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw KiloUsageError.missingCredentials
        }

        let baseURL = KiloSettingsReader.apiURL(environment: environment)
        let url = try self.makeBatchURL(baseURL: baseURL, procedures: ["user.getOrganizations"])
        do {
            var response = try await ProviderHTTPClient.shared.response(for: self.authorizedRequest(
                url: url, apiKey: apiKey))
            if response.statusCode == 404 {
                let profile = URL(string: "https://api.kilo.ai/api/profile")!
                response = try await ProviderHTTPClient.shared.response(for: self.authorizedRequest(
                    url: profile, apiKey: apiKey))
                try self.validate(response.statusCode)
            } else if let error = self.statusError(for: response.statusCode) {
                throw error
            }
            return try self.parseOrganizations(response.data)
        } catch let error as KiloUsageError {
            throw error
        } catch {
            throw KiloUsageError.networkError(error.localizedDescription)
        }
    }

    static func parseOrganizations(_ data: Data) throws -> [KiloOrganization] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            throw KiloUsageError.parseFailed("Invalid JSON")
        }

        let batch = root as? [[String: Any]]
        let profile = root as? [String: Any]
        let result = (batch?.first ?? profile)?["result"] as? [String: Any]
        let json = (result?["data"] as? [String: Any])?["json"]
        let organizations: [[String: Any]]? = if batch != nil {
            json as? [[String: Any]] ?? result?["data"] as? [[String: Any]]
        } else {
            profile?["organizations"] as? [[String: Any]]
                ?? json as? [[String: Any]]
                ?? (json as? [String: Any])?["organizations"] as? [[String: Any]]
        }

        return (organizations ?? []).compactMap { item in
            guard let id = item["id"] as? String, !id.isEmpty else { return nil }
            return KiloOrganization(
                id: id,
                name: KiloUsageSnapshot.trimmed(item["name"] as? String) ?? id,
                role: KiloUsageSnapshot.trimmed(item["role"] as? String))
        }
    }

    private static func validate(_ statusCode: Int) throws {
        guard statusCode == 200 else {
            throw self.statusError(for: statusCode) ?? KiloUsageError.apiError(statusCode)
        }
    }

    static func statusError(for statusCode: Int) -> KiloUsageError? {
        switch statusCode {
        case 401, 403:
            .unauthorized
        case 404:
            .endpointNotFound
        case 500...599:
            .serviceUnavailable(statusCode)
        default:
            nil
        }
    }

    private static func makeBatchURL(baseURL: URL, procedures: [String] = Self.procedures) throws -> URL {
        let endpoint = baseURL.appendingPathComponent(procedures.joined(separator: ","))
        let inputMap = Dictionary(uniqueKeysWithValues: procedures.indices.map { (String($0), ["json": NSNull()]) })
        let inputData = try JSONSerialization.data(withJSONObject: inputMap)
        guard let inputString = String(data: inputData, encoding: .utf8) else {
            throw KiloUsageError.parseFailed("Invalid batch input")
        }

        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw KiloUsageError.parseFailed("Invalid batch endpoint")
        }
        components.queryItems = [
            URLQueryItem(name: "batch", value: "1"),
            URLQueryItem(name: "input", value: inputString),
        ]

        guard let url = components.url else {
            throw KiloUsageError.parseFailed("Invalid batch endpoint")
        }
        return url
    }

    static func parseSnapshot(_ data: Data) throws -> KiloUsageSnapshot {
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            throw KiloUsageError.parseFailed("Invalid JSON")
        }

        let entriesByIndex = try self.responseEntriesByIndex(from: root)
        func payload(_ index: Int) throws -> Any? {
            guard let entry = entriesByIndex[index] else { return nil }
            if let error = self.trpcError(from: entry) { throw error }
            return self.resultPayload(from: entry)
        }

        let creditContexts = try self.dictionaryContexts(from: payload(0))
        let passFields = try self.passFields(from: payload(1))
        let creditFields = self.creditFields(in: creditContexts)
        // Only the payment method procedure is optional.
        let autoTopUp = self.autoTopUpState(creditContexts: creditContexts, autoTopUpPayload: try? payload(2))

        return KiloUsageSnapshot(
            creditsUsed: creditFields.used,
            creditsTotal: creditFields.total,
            creditsRemaining: creditFields.remaining,
            passUsed: passFields.used,
            passTotal: passFields.total,
            passRemaining: passFields.remaining,
            passBonus: passFields.bonus,
            passResetsAt: passFields.resetsAt,
            planName: passFields.planName,
            autoTopUpEnabled: autoTopUp.enabled,
            autoTopUpMethod: autoTopUp.method,
            updatedAt: Date())
    }

    private static func responseEntriesByIndex(from root: Any) throws -> [Int: [String: Any]] {
        if let entries = root as? [[String: Any]] {
            let limited = entries.prefix(self.procedures.count)
            return Dictionary(uniqueKeysWithValues: zip(limited.indices, limited))
        }

        if let dictionary = root as? [String: Any] {
            if dictionary["result"] != nil || dictionary["error"] != nil {
                return [0: dictionary]
            }

            let indexedEntries = dictionary
                .compactMap { key, value -> (Int, [String: Any])? in
                    guard let index = Int(key),
                          let entry = value as? [String: Any]
                    else {
                        return nil
                    }
                    return (index, entry)
                }
            if !indexedEntries.isEmpty {
                let limitedEntries = indexedEntries.filter { $0.0 >= 0 && $0.0 < self.procedures.count }
                return Dictionary(uniqueKeysWithValues: limitedEntries)
            }
        }

        throw KiloUsageError.parseFailed("Unexpected tRPC batch shape")
    }

    private static func trpcError(from entry: [String: Any]) -> KiloUsageError? {
        guard let errorObject = entry["error"] as? [String: Any] else { return nil }

        let code = self.stringValue(for: ["json", "data", "code"], in: errorObject)
            ?? self.stringValue(for: ["data", "code"], in: errorObject)
            ?? self.stringValue(for: ["code"], in: errorObject)
        let message = self.stringValue(for: ["json", "message"], in: errorObject)
            ?? self.stringValue(for: ["message"], in: errorObject)

        let combined = [code, message]
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")

        if combined.contains("unauthorized") || combined.contains("forbidden") {
            return .unauthorized
        }

        if combined.contains("not_found") || combined.contains("not found") {
            return .endpointNotFound
        }

        return .parseFailed("tRPC error payload")
    }

    private static func resultPayload(from entry: [String: Any]) -> Any? {
        guard let resultObject = entry["result"] as? [String: Any] else { return nil }

        if let data = resultObject["data"] as? [String: Any] {
            return data["json"] ?? data
        }
        return resultObject["json"]
    }

    private static func creditFields(
        in contexts: [[String: Any]]) -> (used: Double?, total: Double?, remaining: Double?)
    {
        if let blocks = self.firstValue(["creditBlocks"], in: contexts, parse: { $0 as? [Any] }) {
            var total: Double?
            var remaining: Double?
            for case let block as [String: Any] in blocks {
                if let amount = self.double(from: block["amount_mUsd"]) {
                    total = (total ?? 0) + amount / 1_000_000
                }
                if let balance = self.double(from: block["balance_mUsd"]) {
                    remaining = (remaining ?? 0) + balance / 1_000_000
                }
            }
            if total != nil || remaining != nil {
                total = total.map { max(0, $0) }
                remaining = remaining.map { max(0, $0) }
                let used = total.flatMap { total in remaining.map { max(0, total - $0) } }
                return (used, total, remaining)
            }
        }

        let blocks = self.firstValue(["blocks"], in: contexts, parse: { $0 as? [Any] }) ?? []
        let blockContexts = blocks.compactMap { $0 as? [String: Any] }
        // Blocks prefer consumed/spent over creditsUsed. The outer payload reverses that priority.
        let used = self.firstValue(
            ["used", "usedCredits", "consumed", "spent", "creditsUsed"], in: blockContexts, parse: self.double)
            ?? self.firstValue(
                ["used", "usedCredits", "creditsUsed", "consumed", "spent"], in: contexts, parse: self.double)
        let ordered = blockContexts.isEmpty ? contexts : blockContexts + contexts
        var total = self.firstValue(["total", "totalCredits", "creditsTotal", "limit"], in: ordered, parse: self.double)
        let remaining = self.firstValue(
            ["remaining", "remainingCredits", "creditsRemaining"], in: ordered, parse: self.double)
        if total == nil, let used, let remaining {
            total = used + remaining
        }
        if used == nil, total == nil, remaining == nil,
           let amount = self.firstValue(["totalBalance_mUsd"], in: contexts, parse: self.double)
        {
            // Empty blocks with a zero balance still produce a visible exhausted window.
            let balance = amount > 0 ? amount / 1_000_000 : 0
            return (0, balance, balance)
        }
        return (used, total, remaining)
    }

    private static func passFields(from payload: Any?) -> KiloPassFields {
        if let subscription = self.subscriptionData(from: payload) {
            let used = self.double(from: subscription["currentPeriodUsageUsd"]).map { max(0, $0) }
            let baseCredits = self.double(from: subscription["currentPeriodBaseCreditsUsd"]).map { max(0, $0) }
            let bonusCredits = max(0, self.double(from: subscription["currentPeriodBonusCreditsUsd"]) ?? 0)
            let total = baseCredits.map { $0 + bonusCredits }
            let remaining: Double? = if let total, let used {
                max(0, total - used)
            } else {
                nil
            }
            let resetsAt = self.date(from: subscription["nextBillingAt"])
                ?? self.date(from: subscription["nextRenewalAt"])
                ?? self.date(from: subscription["renewsAt"])
                ?? self.date(from: subscription["renewAt"])

            let tier = KiloUsageSnapshot.trimmed(subscription["tier"] as? String)
            return KiloPassFields(
                planName: tier.map(self.planNameForTier) ?? "Kilo Pass",
                used: used,
                total: total,
                remaining: remaining,
                bonus: bonusCredits > 0 ? bonusCredits : nil,
                resetsAt: resetsAt)
        }

        return self.fallbackPassFields(from: payload)
    }

    private static func fallbackPassFields(from payload: Any?) -> KiloPassFields {
        let contexts = self.dictionaryContexts(from: payload)
        var total = self.moneyAmount(
            centsKeys: [
                "amountCents",
                "totalCents",
                "planAmountCents",
                "monthlyAmountCents",
                "limitCents",
                "includedCents",
                "valueCents",
            ],
            milliUSDKeys: [
                "amount_mUsd",
                "total_mUsd",
                "planAmount_mUsd",
                "limit_mUsd",
                "included_mUsd",
                "value_mUsd",
            ],
            plainKeys: [
                "amount",
                "total",
                "limit",
                "included",
                "value",
                "creditsTotal",
                "totalCredits",
                "planAmount",
            ],
            in: contexts)
        var used = self.moneyAmount(
            centsKeys: [
                "usedCents",
                "spentCents",
                "consumedCents",
                "usedAmountCents",
                "consumedAmountCents",
            ],
            milliUSDKeys: [
                "used_mUsd",
                "spent_mUsd",
                "consumed_mUsd",
                "usedAmount_mUsd",
            ],
            plainKeys: [
                "used",
                "spent",
                "consumed",
                "usage",
                "creditsUsed",
                "usedAmount",
                "consumedAmount",
            ],
            in: contexts)
        var remaining = self.moneyAmount(
            centsKeys: [
                "remainingCents",
                "remainingAmountCents",
                "availableCents",
                "leftCents",
                "balanceCents",
            ],
            milliUSDKeys: [
                "remaining_mUsd",
                "available_mUsd",
                "left_mUsd",
                "balance_mUsd",
            ],
            plainKeys: [
                "remaining",
                "available",
                "left",
                "balance",
                "creditsRemaining",
                "remainingAmount",
                "availableAmount",
            ],
            in: contexts)
        let bonus = self.moneyAmount(
            centsKeys: [
                "bonusCents",
                "bonusAmountCents",
                "includedBonusCents",
                "bonusRemainingCents",
            ],
            milliUSDKeys: [
                "bonus_mUsd",
                "bonusAmount_mUsd",
            ],
            plainKeys: [
                "bonus",
                "bonusAmount",
                "bonusCredits",
                "includedBonus",
            ],
            in: contexts)
        let resetsAt = self.firstValue(
            [
                "resetAt",
                "resetsAt",
                "nextResetAt",
                "renewAt",
                "renewsAt",
                "nextRenewalAt",
                "currentPeriodEnd",
                "periodEndsAt",
                "expiresAt",
                "expiryAt",
            ],
            in: contexts,
            parse: self.date)

        if total == nil, let used, let remaining {
            total = used + remaining
        }
        if used == nil, let total, let remaining {
            used = max(0, total - remaining)
        }
        if remaining == nil, let total, let used {
            remaining = max(0, total - used)
        }

        return KiloPassFields(
            planName: self.planName(in: contexts),
            used: used,
            total: total,
            remaining: remaining,
            bonus: bonus,
            resetsAt: resetsAt)
    }

    private static func planName(in contexts: [[String: Any]]) -> String? {
        let name = self.firstString(
            forKeys: ["planName", "tier", "tierName", "passName", "subscriptionName"], in: contexts)
        if let name = KiloUsageSnapshot.trimmed(name) { return name }
        for path in [
            ["plan", "name"], ["subscription", "plan", "name"], ["subscription", "name"],
            ["pass", "name"], ["state", "name"], ["state"],
        ] {
            let candidate = contexts.lazy.compactMap { self.stringValue(for: path, in: $0) }.first
            if let name = KiloUsageSnapshot.trimmed(candidate) { return name }
        }
        if let fallback = self.firstString(forKeys: ["name"], in: contexts),
           fallback.lowercased().contains("pass")
        {
            return fallback
        }
        return nil
    }

    private static func autoTopUpState(
        creditContexts: [[String: Any]],
        autoTopUpPayload: Any?) -> (enabled: Bool?, method: String?)
    {
        let autoTopUpContexts = self.dictionaryContexts(from: autoTopUpPayload)
        let enabled = self.firstValue(["enabled", "isEnabled", "active"], in: autoTopUpContexts, parse: self.bool)
            ?? self.boolFromStatusString(self.firstString(forKeys: ["status"], in: autoTopUpContexts))
            ?? self.firstValue(["autoTopUpEnabled"], in: creditContexts, parse: self.bool)

        let rawMethod = self.firstString(
            forKeys: ["paymentMethod", "paymentMethodType", "method", "cardBrand"],
            in: autoTopUpContexts)
        if let method = KiloUsageSnapshot.trimmed(rawMethod) { return (enabled, method) }
        let amount = self.moneyAmount(
            centsKeys: ["amountCents"],
            milliUSDKeys: [],
            plainKeys: ["amount", "topUpAmount", "amountUsd"],
            in: autoTopUpContexts)

        guard let amount, amount > 0 else { return (enabled, nil) }
        return (enabled, "$\(KiloUsageSnapshot.compactNumber(amount))")
    }

    private static func subscriptionData(from payload: Any?) -> [String: Any]? {
        guard let payloadDictionary = payload as? [String: Any] else {
            return nil
        }

        if let subscription = payloadDictionary["subscription"] as? [String: Any] {
            return subscription
        }

        if payloadDictionary["subscription"] is NSNull {
            return nil
        }

        let keys = ["currentPeriodUsageUsd", "currentPeriodBaseCreditsUsd", "currentPeriodBonusCreditsUsd", "tier"]
        let hasSubscriptionShape = keys.contains { payloadDictionary[$0] != nil }
        return hasSubscriptionShape ? payloadDictionary : nil
    }

    private static func planNameForTier(_ tier: String) -> String {
        switch tier {
        case "tier_19":
            "Starter"
        case "tier_49":
            "Pro"
        case "tier_199":
            "Expert"
        default:
            tier
        }
    }

    private static func dictionaryContexts(from payload: Any?) -> [[String: Any]] {
        guard let dictionary = payload as? [String: Any] else { return [] }
        // Search breadth-first through two nested levels, retaining the payload's lookup order.
        var contexts = [dictionary]
        var start = 0
        for _ in 0..<2 {
            let end = contexts.count
            for index in start..<end {
                for value in contexts[index].values {
                    if let nested = value as? [String: Any] {
                        contexts.append(nested)
                    } else if let array = value as? [Any] {
                        for case let nested as [String: Any] in array {
                            contexts.append(nested)
                        }
                    }
                }
            }
            start = end
        }
        return contexts
    }

    private static func firstValue<T>(
        _ keys: [String],
        in contexts: [[String: Any]],
        parse: (Any) -> T?) -> T?
    {
        for context in contexts {
            for key in keys {
                if let raw = context[key], let value = parse(raw) { return value }
            }
        }
        return nil
    }

    private static func firstString(forKeys keys: [String], in contexts: [[String: Any]]) -> String? {
        self.firstValue(keys, in: contexts) { $0 as? String }
    }

    private static func moneyAmount(
        centsKeys: [String],
        milliUSDKeys: [String],
        plainKeys: [String],
        in contexts: [[String: Any]]) -> Double?
    {
        if let cents = self.firstValue(centsKeys, in: contexts, parse: self.double) {
            return cents / 100
        }
        if let milliUSD = self.firstValue(milliUSDKeys, in: contexts, parse: self.double) {
            return milliUSD / 1_000_000
        }
        return self.firstValue(plainKeys, in: contexts, parse: self.double)
    }

    private static func stringValue(for path: [String], in dictionary: [String: Any]) -> String? {
        var cursor: Any = dictionary
        for key in path {
            guard let next = (cursor as? [String: Any])?[key] else {
                return nil
            }
            cursor = next
        }
        return cursor as? String
    }

    private static func boolFromStatusString(_ status: String?) -> Bool? {
        switch status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "enabled", "active", "on":
            true
        case "disabled", "inactive", "off", "none":
            false
        default:
            nil
        }
    }

    private static func double(from raw: Any?) -> Double? {
        switch raw {
        case let value as Double:
            value
        case let value as Int:
            Double(value)
        case let value as NSNumber:
            value.doubleValue
        case let value as String:
            Double(value.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            nil
        }
    }

    private static func date(from raw: Any?) -> Date? {
        if let value = self.double(from: raw) {
            let seconds = abs(value) > 10_000_000_000 ? value / 1000 : value
            return Date(timeIntervalSince1970: seconds)
        }
        guard let text = KiloUsageSnapshot.trimmed(raw as? String) else { return nil }
        return ISO8601DateParser.parse(text)
    }

    private static func bool(from raw: Any?) -> Bool? {
        switch raw {
        case let value as Bool:
            return value
        case let value as NSNumber:
            return value.boolValue
        case let value as String:
            let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ["true", "1", "yes", "enabled", "on"].contains(normalized) {
                return true
            }
            if ["false", "0", "no", "disabled", "off"].contains(normalized) {
                return false
            }
            return nil
        default:
            return nil
        }
    }
}
