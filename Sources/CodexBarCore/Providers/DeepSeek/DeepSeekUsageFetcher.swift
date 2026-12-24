import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - API response types

public struct DeepSeekBalanceResponse: Decodable, Sendable {
    public let isAvailable: Bool
    public let balanceInfos: [DeepSeekBalanceInfo]

    enum CodingKeys: String, CodingKey {
        case isAvailable = "is_available"
        case balanceInfos = "balance_infos"
    }
}

public struct DeepSeekBalanceInfo: Decodable, Sendable {
    public let currency: String
    public let totalBalance: String
    public let grantedBalance: String
    public let toppedUpBalance: String

    enum CodingKeys: String, CodingKey {
        case currency
        case totalBalance = "total_balance"
        case grantedBalance = "granted_balance"
        case toppedUpBalance = "topped_up_balance"
    }
}

private struct DeepSeekPlatformUserSummaryResponse: Decodable {
    let code: Int?
    let data: DeepSeekPlatformUserSummaryData?

    private enum CodingKeys: String, CodingKey {
        case code, data
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.code = try container.decodeIfPresent(Int.self, forKey: .code)
        if let code, code != 0 {
            // Error envelopes are not schema-stable. Preserve their code before inspecting `data`.
            self.data = nil
        } else {
            self.data = try container.decodeIfPresent(DeepSeekPlatformUserSummaryData.self, forKey: .data)
        }
    }
}

private struct DeepSeekPlatformUserSummaryData: Decodable {
    let bizCode: Int?
    let bizData: DeepSeekPlatformUserSummary?

    enum CodingKeys: String, CodingKey {
        case bizCode = "biz_code"
        case bizData = "biz_data"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.bizCode = try container.decodeIfPresent(Int.self, forKey: .bizCode)
        if let bizCode, bizCode != 0 {
            self.bizData = nil
        } else {
            self.bizData = try container.decodeIfPresent(DeepSeekPlatformUserSummary.self, forKey: .bizData)
        }
    }
}

private struct DeepSeekPlatformUserSummary: Decodable {
    let normalWallets: [DeepSeekPlatformWallet]
    let bonusWallets: [DeepSeekPlatformWallet]

    enum CodingKeys: String, CodingKey {
        case normalWallets = "normal_wallets"
        case bonusWallets = "bonus_wallets"
    }
}

private struct DeepSeekPlatformWallet: Decodable {
    let balance: Double
    let currency: String

    enum CodingKeys: String, CodingKey {
        case balance, currency
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.currency = try container.decode(String.self, forKey: .currency)
        if let number = try? container.decode(Double.self, forKey: .balance) {
            self.balance = number
            return
        }
        let value = try container.decode(String.self, forKey: .balance)
        guard let number = Double(value) else {
            throw DecodingError.dataCorruptedError(
                forKey: .balance,
                in: container,
                debugDescription: "Expected a numeric wallet balance")
        }
        self.balance = number
    }
}

// MARK: - Domain snapshot

public enum DeepSeekDetailedUsageState: Sendable, Equatable {
    case notRequested
    case available
    case webSessionRequired
    case profileSelectionRequired
    case unavailable
}

public struct DeepSeekPlatformProfile: Sendable, Equatable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct DeepSeekUsageSnapshot: Sendable {
    public let hasBalance: Bool
    public let isAvailable: Bool
    public let currency: String
    public let totalBalance: Double
    public let grantedBalance: Double
    public let toppedUpBalance: Double
    public let usageSummary: DeepSeekUsageSummary?
    public let detailedUsageState: DeepSeekDetailedUsageState
    public let platformProfiles: [DeepSeekPlatformProfile]
    public private(set) var platformBalanceOwner: DeepSeekPlatformBalanceOwner?
    public let updatedAt: Date

    public init(
        hasBalance: Bool = true,
        isAvailable: Bool,
        currency: String,
        totalBalance: Double,
        grantedBalance: Double,
        toppedUpBalance: Double,
        usageSummary: DeepSeekUsageSummary? = nil,
        detailedUsageState: DeepSeekDetailedUsageState? = nil,
        platformProfiles: [DeepSeekPlatformProfile] = [],
        platformBalanceOwner: DeepSeekPlatformBalanceOwner? = nil,
        updatedAt: Date)
    {
        self.hasBalance = hasBalance
        self.isAvailable = isAvailable
        self.currency = currency
        self.totalBalance = totalBalance
        self.grantedBalance = grantedBalance
        self.toppedUpBalance = toppedUpBalance
        self.usageSummary = usageSummary
        self.detailedUsageState = detailedUsageState ?? (usageSummary == nil ? .notRequested : .available)
        self.platformProfiles = platformProfiles
        self.platformBalanceOwner = platformBalanceOwner
        self.updatedAt = updatedAt
    }

    public func toUsageSnapshot() -> UsageSnapshot {
        let symbol = self.currency == "CNY" ? "¥" : "$"

        let balanceDetail: String
        let usedPercent: Double
        if self.totalBalance <= 0 {
            balanceDetail = "\(symbol)0.00 — add credits at platform.deepseek.com"
            usedPercent = 100
        } else if !self.isAvailable {
            balanceDetail = "Balance unavailable for API calls"
            usedPercent = 100
        } else {
            let total = String(format: "\(symbol)%.2f", self.totalBalance)
            let paid = String(format: "\(symbol)%.2f", self.toppedUpBalance)
            let granted = String(format: "\(symbol)%.2f", self.grantedBalance)
            balanceDetail = "\(total) (Paid: \(paid) / Granted: \(granted))"
            usedPercent = 0
        }

        let identity = ProviderIdentitySnapshot(
            providerID: .deepseek,
            accountEmail: nil,
            accountOrganization: nil,
            loginMethod: nil)
        let balanceWindow: RateWindow? = if self.hasBalance {
            RateWindow(
                usedPercent: usedPercent,
                windowMinutes: nil,
                resetsAt: nil,
                resetDescription: balanceDetail)
        } else {
            nil
        }

        let details = self.usageSummary.map(Self.detailSections) ?? []
        return UsageSnapshot(
            primary: balanceWindow,
            secondary: nil,
            tertiary: nil,
            providerCost: nil,
            costUsage: self.usageSummary?.toCostUsageTokenSnapshot(),
            details: details,
            deepseekDetailedUsageState: self.detailedUsageState,
            deepseekPlatformProfiles: self.platformProfiles,
            deepseekPlatformBalanceOwner: self.platformBalanceOwner,
            updatedAt: self.updatedAt,
            identity: identity)
    }

    func withPlatformBalanceOwner(_ owner: DeepSeekPlatformBalanceOwner?) -> DeepSeekUsageSnapshot {
        var snapshot = self
        snapshot.platformBalanceOwner = self.hasBalance ? owner : nil
        return snapshot
    }

    private static func detailSections(_ usage: DeepSeekUsageSummary) -> [ProviderDetailSection] {
        let symbol = usage.currency == "CNY" ? "¥" : "$"
        let cost: (Double?) -> String = { value in
            value.map { "\(symbol)\(String(format: "%.4f", max(0, $0)))" } ?? "—"
        }
        var rows: [ProviderDetailSection.Row] = [
            .makeRow(
                label: "Today",
                value: "\(cost(usage.todayCost)) · \(usage.todayTokens.formatted()) tokens"),
            .makeRow(
                label: usage.period == .last30Days ? "Last 30 days" : "This month",
                value: "\(cost(usage.currentMonthCost)) · \(usage.currentMonthTokens.formatted()) tokens"),
            .makeRow(label: "Requests", value: "\(usage.currentMonthRequestCount)"),
        ]
        if usage.apiKeyCount > 0 {
            rows.append(.makeRow(label: "API keys", value: "\(usage.apiKeyCount)"))
        }
        if let topModel = usage.topModel {
            rows.append(.makeRow(label: "Top model", value: topModel))
        }
        let tokenChart: ProviderDetailSection.Chart? = usage.daily.isEmpty ? nil : .makeChart(
            title: "Daily tokens",
            unit: "tokens",
            points: usage.daily.map { ($0.date, Double($0.totalTokens)) })
        var sections = [ProviderDetailSection.makeSection(title: "Usage", rows: rows, chart: tokenChart)]
        let costPoints = usage.daily.map { day -> (label: String, value: Double) in
            guard let value = day.cost, value > 0 else { return (day.date, 0) }
            return (day.date, value)
        }
        let modelRows = usage.modelCosts.map { ProviderDetailSection.makeRow(label: $0.model, value: cost($0.cost)) }
        let hasCostChart = costPoints.contains { $0.value > 0 }
        if hasCostChart || !modelRows.isEmpty {
            sections.append(.makeSection(
                title: "Spend",
                rows: modelRows,
                chart: hasCostChart ? .makeChart(title: "Daily cost", unit: usage.currency, points: costPoints) : nil))
        }
        return sections
    }
}

// MARK: - Errors

public enum DeepSeekUsageError: LocalizedError, Sendable, Equatable {
    case missingCredentials
    case invalidPlatformToken
    case profileSelectionRequired
    case networkError(String)
    case apiError(String)
    case parseFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingCredentials:
            "Missing DeepSeek API key."
        case .invalidPlatformToken:
            "DeepSeek Platform session is missing or expired."
        case .profileSelectionRequired:
            "Multiple DeepSeek browser profiles found. Select a DeepSeek browser profile in Settings " +
                "or set DEEPSEEK_API_KEY."
        case let .networkError(message):
            "DeepSeek network error: \(message)"
        case let .apiError(message):
            "DeepSeek API error: \(message)"
        case let .parseFailed(message):
            "Failed to parse DeepSeek response: \(message)"
        }
    }
}

// MARK: - Fetcher

public struct DeepSeekUsageFetcher: Sendable {
    private enum UsageSummaryPayload: Sendable {
        case amount(Data)
        case cost(Data)
    }

    private static let log = CodexBarLog.logger(LogCategories.provider(.deepseek, scope: "usage"))
    private static let balanceURL = URL(string: "https://api.deepseek.com/user/balance")!
    private static let usageAmountURL = URL(string: "https://platform.deepseek.com/api/v0/usage/amount")!
    private static let usageCostURL = URL(string: "https://platform.deepseek.com/api/v0/usage/cost")!
    private static let usageAmountByAPIKeyURL = URL(
        string: "https://platform.deepseek.com/api/v0/usage/by_api_key/amount")!
    private static let usageCostByAPIKeyURL = URL(
        string: "https://platform.deepseek.com/api/v0/usage/by_api_key/cost")!
    private static let platformUserSummaryURL = URL(
        string: "https://platform.deepseek.com/api/v0/users/get_user_summary")!
    private static let timeoutSeconds: TimeInterval = 15
    private static let optionalSummaryJoinGrace: Duration = .seconds(5)
    private static var apiCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }

    private static var localGregorianCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = .current
        return calendar
    }

    public static func fetchUsage(
        apiKey: String,
        platformToken: String? = nil,
        includeOptionalUsage: Bool = true) async throws -> DeepSeekUsageSnapshot
    {
        try await self.fetchUsage(
            apiKey: apiKey,
            platformToken: platformToken,
            includeOptionalUsage: includeOptionalUsage,
            optionalSummaryJoinGrace: self.optionalSummaryJoinGrace,
            fetchBalanceData: self.fetchBalanceData,
            fetchSummary: { try await self.fetchUsageSummary(platformToken: $0) })
    }

    static func fetchUsage(
        apiKey: String,
        platformToken: String? = nil,
        includeOptionalUsage: Bool,
        optionalSummaryJoinGrace: Duration = .zero,
        fetchBalanceData: @Sendable (String) async throws -> Data,
        fetchSummary: @escaping @Sendable (String) async throws -> DeepSeekUsageSummary)
        async throws -> DeepSeekUsageSnapshot
    {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DeepSeekUsageError.missingCredentials
        }

        let token = platformToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary: (@Sendable () async throws -> DeepSeekUsageSummary)? = if let token, !token.isEmpty {
            { try await fetchSummary(token) }
        } else {
            nil
        }
        return try await self.fetchWithSummary(
            includeOptionalUsage: includeOptionalUsage,
            optionalSummaryJoinGrace: optionalSummaryJoinGrace,
            fetchBalance: { try await self.parseSnapshot(data: fetchBalanceData(apiKey)) },
            fetchSummary: summary)
    }

    private static func fetchBalanceData(apiKey: String) async throws -> Data {
        var request = URLRequest(url: self.balanceURL)
        request.httpMethod = "GET"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = Self.timeoutSeconds

        let response = try await ProviderHTTPClient.shared.response(for: request)
        let data = response.data
        guard response.statusCode == 200 else {
            Self.log.error("DeepSeek balance endpoint returned HTTP \(response.statusCode)")
            throw DeepSeekUsageError.apiError("HTTP \(response.statusCode)")
        }

        return data
    }

    private static func completedOptionalUsageSummary(
        from task: Task<DeepSeekUsageSummary, Error>,
        joinGrace: Duration) async throws
        -> (summary: DeepSeekUsageSummary?, state: DeepSeekDetailedUsageState)
    {
        let race = BoundedTaskJoin(sourceTask: task)
        switch await race.value(joinGrace: joinGrace) {
        case let .value(summary):
            try Task.checkCancellation()
            return (summary, .available)
        case .timedOut:
            try Task.checkCancellation()
            Self.log.warning("DeepSeek detailed usage unavailable", metadata: ["reason": "timeout"])
            return (nil, .unavailable)
        case let .failure(error):
            task.cancel()
            if Task.isCancelled {
                throw error
            }
            Self.log.warning(
                "DeepSeek detailed usage unavailable",
                metadata: ["reason": self.optionalSummaryFailureReason(error)])
            return (nil, (error as? DeepSeekUsageError) == .invalidPlatformToken ? .webSessionRequired : .unavailable)
        }
    }

    private static func optionalSummaryFailureReason(_ error: any Error) -> String {
        guard let error = error as? DeepSeekUsageError else {
            return error is CancellationError ? "cancelled" : "unknown"
        }

        switch error {
        case .missingCredentials: return "missing_credentials"
        case .invalidPlatformToken: return "platform_auth"
        case .profileSelectionRequired: return "profile_selection_required"
        case .networkError: return "network"
        case .apiError: return "api"
        case .parseFailed: return "parse"
        }
    }

    public static func fetchUsageSummary(
        platformToken: String,
        now: Date = Date(),
        calendar: Calendar? = nil) async throws -> DeepSeekUsageSummary
    {
        try await self.fetchUsageSummary(
            platformToken: platformToken,
            now: now,
            calendar: calendar,
            transport: ProviderHTTPClient.shared)
    }

    static func fetchUsageSummary(
        platformToken: String,
        now: Date,
        calendar: Calendar? = nil,
        localCalendar: Calendar? = nil,
        transport: any ProviderHTTPTransport) async throws -> DeepSeekUsageSummary
    {
        var dailyCalendar = calendar ?? localCalendar ?? self.localGregorianCalendar
        // The endpoint accepts one offset for the entire range, rather than a named time zone.
        dailyCalendar.timeZone = TimeZone(secondsFromGMT: dailyCalendar.timeZone.secondsFromGMT(for: now))!
        let monthlyCalendar = calendar ?? self.apiCalendar
        let window = self.usageWindow(now: now, calendar: dailyCalendar)
        do {
            let payloads = try await self.fetchUsagePayloads(
                amountURL: self.usageAmountByAPIKeyURL,
                costURL: self.usageCostByAPIKeyURL,
                query: [
                    URLQueryItem(name: "start", value: String(Int(window.start.timeIntervalSince1970))),
                    URLQueryItem(name: "end", value: String(Int(window.end.timeIntervalSince1970))),
                    URLQueryItem(name: "tz", value: String(window.timeZoneSeconds)),
                ],
                platformToken: platformToken,
                transport: transport)
            return try DeepSeekUsageCostParser.parseByAPIKey(
                amountData: payloads.amount,
                costData: payloads.cost,
                now: now,
                calendar: dailyCalendar,
                rangeStart: window.start,
                rangeEnd: window.end)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw error
            }
            if case DeepSeekUsageError.invalidPlatformToken = error {
                throw error
            }
            try Task.checkCancellation()
            Self.log.warning(
                "DeepSeek by-key usage unavailable, falling back to monthly totals",
                metadata: ["reason": self.optionalSummaryFailureReason(error)])
            let period = try self.usagePeriod(now: now, calendar: monthlyCalendar)
            let payloads = try await self.fetchUsagePayloads(
                amountURL: self.usageAmountURL,
                costURL: self.usageCostURL,
                query: [
                    URLQueryItem(name: "month", value: String(period.month)),
                    URLQueryItem(name: "year", value: String(period.year)),
                ],
                platformToken: platformToken,
                transport: transport)
            return try DeepSeekUsageCostParser.parse(
                amountData: payloads.amount,
                costData: payloads.cost,
                now: now,
                calendar: monthlyCalendar)
        }
    }

    public static func fetchPlatformUsage(
        platformToken: String,
        includeOptionalUsage: Bool = true) async throws -> DeepSeekUsageSnapshot
    {
        let token = platformToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw DeepSeekUsageError.invalidPlatformToken }

        return try await self.fetchWithSummary(
            includeOptionalUsage: includeOptionalUsage,
            optionalSummaryJoinGrace: self.optionalSummaryJoinGrace,
            fetchBalance: { try await self.fetchPlatformBalance(platformToken: token) },
            fetchSummary: { try await self.fetchUsageSummary(platformToken: token) })
    }

    static func fetchWithSummary(
        includeOptionalUsage: Bool,
        optionalSummaryJoinGrace: Duration = .zero,
        fetchBalance: @Sendable () async throws -> DeepSeekUsageSnapshot,
        fetchSummary: (@Sendable () async throws -> DeepSeekUsageSummary)?) async throws -> DeepSeekUsageSnapshot
    {
        let summaryTask = includeOptionalUsage ? fetchSummary.map { Task(operation: $0) } : nil
        let balance: DeepSeekUsageSnapshot
        do {
            balance = try await withTaskCancellationHandler {
                try await fetchBalance()
            } onCancel: {
                summaryTask?.cancel()
            }
        } catch {
            summaryTask?.cancel()
            throw error
        }

        let summary: DeepSeekUsageSummary?
        let state: DeepSeekDetailedUsageState
        if let summaryTask {
            (summary, state) = try await self.completedOptionalUsageSummary(
                from: summaryTask,
                joinGrace: optionalSummaryJoinGrace)
        } else {
            summary = nil
            state = includeOptionalUsage ? .webSessionRequired : .notRequested
        }
        return DeepSeekUsageSnapshot(
            isAvailable: balance.isAvailable,
            currency: balance.currency,
            totalBalance: balance.totalBalance,
            grantedBalance: balance.grantedBalance,
            toppedUpBalance: balance.toppedUpBalance,
            usageSummary: summary,
            detailedUsageState: state,
            updatedAt: balance.updatedAt)
    }

    static func fetchUsagePayloads(
        fetchAmount: @escaping @Sendable () async throws -> Data,
        fetchCost: @escaping @Sendable () async throws -> Data) async throws -> (amount: Data, cost: Data)
    {
        try await withThrowingTaskGroup(of: UsageSummaryPayload.self) { group in
            group.addTask {
                try await .amount(fetchAmount())
            }
            group.addTask {
                try await .cost(fetchCost())
            }

            var amountData: Data?
            var costData: Data?
            for try await payload in group {
                switch payload {
                case let .amount(data): amountData = data
                case let .cost(data): costData = data
                }
            }

            guard let amountData, let costData else {
                throw DeepSeekUsageError.parseFailed("Missing usage response")
            }
            return (amount: amountData, cost: costData)
        }
    }

    private static func usageWindow(now: Date, calendar: Calendar) -> (start: Date, end: Date, timeZoneSeconds: Int) {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -29, to: today) ?? today
        let end = calendar.date(byAdding: .day, value: 1, to: today) ?? now
        return (start: start, end: end, timeZoneSeconds: calendar.timeZone.secondsFromGMT(for: now))
    }

    private static func fetchUsagePayloads(
        amountURL: URL,
        costURL: URL,
        query: [URLQueryItem],
        platformToken: String,
        transport: any ProviderHTTPTransport) async throws -> (amount: Data, cost: Data)
    {
        @Sendable func fetch(_ url: URL) async throws -> Data {
            guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                throw DeepSeekUsageError.networkError("Invalid URL")
            }
            components.queryItems = query
            guard let requestURL = components.url else {
                throw DeepSeekUsageError.networkError("Could not construct URL")
            }
            return try await self.fetchPlatformData(url: requestURL, platformToken: platformToken, transport: transport)
        }
        return try await self.fetchUsagePayloads(
            fetchAmount: { try await fetch(amountURL) },
            fetchCost: { try await fetch(costURL) })
    }

    static func usagePeriod(
        now: Date,
        calendar: Calendar = DeepSeekUsageFetcher.apiCalendar) throws -> (month: Int, year: Int)
    {
        let monthComponents = calendar.dateComponents([.month, .year], from: now)
        guard let month = monthComponents.month, let year = monthComponents.year else {
            throw DeepSeekUsageError.parseFailed("Could not determine current month/year")
        }
        return (month: month, year: year)
    }

    private static func fetchPlatformBalance(platformToken: String) async throws -> DeepSeekUsageSnapshot {
        let data = try await self.fetchPlatformData(
            url: self.platformUserSummaryURL,
            platformToken: platformToken,
            transport: ProviderHTTPClient.shared)
        return try self.parsePlatformBalance(data: data)
    }

    private static func fetchPlatformData(
        url: URL,
        platformToken: String,
        transport: any ProviderHTTPTransport) async throws -> Data
    {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(platformToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("web", forHTTPHeaderField: "x-client-platform")
        request.timeoutInterval = self.timeoutSeconds
        let response = try await transport.response(for: request)
        guard response.statusCode == 200 else {
            if response.statusCode == 401 || response.statusCode == 403 {
                throw DeepSeekUsageError.invalidPlatformToken
            }
            throw DeepSeekUsageError.apiError("HTTP \(response.statusCode)")
        }
        return response.data
    }

    static func parsePlatformBalance(data: Data) throws -> DeepSeekUsageSnapshot {
        let payload: DeepSeekPlatformUserSummaryResponse
        do {
            payload = try JSONDecoder().decode(DeepSeekPlatformUserSummaryResponse.self, from: data)
        } catch {
            throw DeepSeekUsageError.parseFailed(error.localizedDescription)
        }
        try DeepSeekUsageCostParser.validateResponseCode(payload.code, field: "user summary code")
        try DeepSeekUsageCostParser.validateResponseCode(payload.data?.bizCode, field: "user summary biz_code")
        guard let summary = payload.data?.bizData else {
            throw DeepSeekUsageError.parseFailed("Missing user summary biz_data")
        }

        let toppedUp = Dictionary(grouping: summary.normalWallets, by: \.currency)
            .mapValues { $0.reduce(0) { $0 + $1.balance } }
        let granted = Dictionary(grouping: summary.bonusWallets, by: \.currency)
            .mapValues { $0.reduce(0) { $0 + $1.balance } }
        let currencies = Set(toppedUp.keys).union(granted.keys).sorted()
        let balances = currencies.map { currency in
            let paid = toppedUp[currency, default: 0]
            let bonus = granted[currency, default: 0]
            return ParsedBalanceInfo(
                currency: currency,
                totalBalance: paid + bonus,
                grantedBalance: bonus,
                toppedUpBalance: paid)
        }
        return self.balanceSnapshot(balances, isAvailable: nil)
    }

    static func parseSnapshot(data: Data) throws -> DeepSeekUsageSnapshot {
        let decoded: DeepSeekBalanceResponse
        do {
            decoded = try JSONDecoder().decode(DeepSeekBalanceResponse.self, from: data)
        } catch {
            throw DeepSeekUsageError.parseFailed(error.localizedDescription)
        }

        return try self.balanceSnapshot(
            decoded.balanceInfos.map(Self.parseBalanceInfo),
            isAvailable: decoded.isAvailable)
    }

    private static func balanceSnapshot(_ balances: [ParsedBalanceInfo], isAvailable: Bool?) -> DeepSeekUsageSnapshot {
        guard !balances.isEmpty else {
            return DeepSeekUsageSnapshot(
                isAvailable: false,
                currency: "USD",
                totalBalance: 0,
                grantedBalance: 0,
                toppedUpBalance: 0,
                updatedAt: Date())
        }

        // Prefer USD when it is funded, but do not hide a positive CNY balance behind
        // an empty USD row returned by the API.
        let selected = balances.first { $0.currency == "USD" && $0.totalBalance > 0 }
            ?? balances.first { $0.totalBalance > 0 }
            ?? balances.first { $0.currency == "USD" }
            ?? balances[0]

        return DeepSeekUsageSnapshot(
            isAvailable: isAvailable ?? (selected.totalBalance > 0),
            currency: selected.currency,
            totalBalance: selected.totalBalance,
            grantedBalance: selected.grantedBalance,
            toppedUpBalance: selected.toppedUpBalance,
            updatedAt: Date())
    }

    private struct ParsedBalanceInfo {
        let currency: String
        let totalBalance: Double
        let grantedBalance: Double
        let toppedUpBalance: Double
    }

    private static func parseBalanceInfo(_ info: DeepSeekBalanceInfo) throws -> ParsedBalanceInfo {
        guard
            let total = Double(info.totalBalance),
            let granted = Double(info.grantedBalance),
            let toppedUp = Double(info.toppedUpBalance)
        else {
            throw DeepSeekUsageError.parseFailed("Non-numeric balance value in response.")
        }

        return ParsedBalanceInfo(
            currency: info.currency,
            totalBalance: total,
            grantedBalance: granted,
            toppedUpBalance: toppedUp)
    }
}
