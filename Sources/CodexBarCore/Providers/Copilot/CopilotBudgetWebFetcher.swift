import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if os(macOS)
import SweetCookieKit
#endif

public struct CopilotBudgetWebFetcher: Sendable {
    public enum Error: Swift.Error, LocalizedError, Equatable {
        case noSessionCookie
        case notLoggedIn
        case accountMismatch(expected: String, actual: String?)
        case badStatus(Int)
        case invalidResponse

        public var errorDescription: String? {
            switch self {
            case .noSessionCookie:
                "No GitHub browser session cookie found."
            case .notLoggedIn:
                "GitHub browser session is not logged in."
            case let .accountMismatch(expected, actual):
                "GitHub browser session belongs to \(actual ?? "an unknown account"), expected \(expected)."
            case let .badStatus(status):
                "GitHub budgets request failed with HTTP \(status)."
            case .invalidResponse:
                "GitHub budgets response could not be decoded."
            }
        }
    }

    struct BudgetResponse: Decodable {
        let budgets: [Budget]
        let hasNextPage: Bool?

        private enum CodingKeys: String, CodingKey {
            case budgets
            case payload
            case hasNextPage
            case hasNextPageSnake = "has_next_page"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let payload = try container.decodeIfPresent(BudgetResponse.self, forKey: .payload) {
                self = payload
                return
            }
            self.budgets = try container.decodeIfPresent([Budget].self, forKey: .budgets) ?? []
            self.hasNextPage = try container.decodeIfPresent(Bool.self, forKey: .hasNextPage)
                ?? container.decodeIfPresent(Bool.self, forKey: .hasNextPageSnake)
        }
    }

    struct Budget: Decodable {
        let id: String?
        let name: String?
        let budgetType: String?
        let budgetProductSkus: [String]
        let budgetEntityName: String?
        let budgetAmount: Double
        let currentAmount: Double

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: DynamicCodingKey.self)
            self.id = Self.decodeString(container: container, keys: ["id", "uuid", "budget_id", "budgetId"])
            self.name = Self.decodeString(container: container, keys: ["name", "display_name", "displayName", "title"])
            self.budgetType = Self.decodeString(
                container: container,
                keys: ["budget_type", "budgetType", "type", "pricing_target_type", "pricingTargetType"])
            self.budgetProductSkus = Self.decodeStringArray(
                container: container,
                keys: [
                    "budget_product_skus",
                    "budgetProductSkus",
                    "budget_product_sku",
                    "budgetProductSku",
                    "product_skus",
                    "productSkus",
                    "skus",
                    "sku",
                    "product",
                    "product_name",
                    "productName",
                    "pricing_target_id",
                    "pricingTargetId",
                ])
            self.budgetEntityName = Self.decodeString(
                container: container,
                keys: [
                    "budget_entity_name",
                    "budgetEntityName",
                    "entity_name",
                    "entityName",
                    "target_name",
                    "targetName",
                ])
            self.budgetAmount = Self.decodeDouble(
                container: container,
                keys: [
                    "budget_amount",
                    "budgetAmount",
                    "target_amount",
                    "targetAmount",
                    "spending_limit",
                    "spendingLimit",
                    "limit",
                    "amount",
                    "max",
                ]) ?? 0
            self.currentAmount = Self.decodeDouble(
                container: container,
                keys: [
                    "current_usage",
                    "currentUsage",
                    "current_amount",
                    "currentAmount",
                    "usage_amount",
                    "usageAmount",
                    "usage",
                    "spent",
                    "amount_used",
                    "amountUsed",
                ]) ?? 0
        }

        var normalizedSelectors: Set<String> {
            let values = self.budgetProductSkus + [
                self.budgetType,
                self.budgetEntityName,
                self.name,
            ].compactMap(\.self)
            return Set(values.compactMap(CopilotBudgetWebFetcher.normalizedBillingIdentifier))
        }

        private static func decodeString(
            container: KeyedDecodingContainer<DynamicCodingKey>,
            keys: [String]) -> String?
        {
            for key in keys {
                let codingKey = DynamicCodingKey(stringValue: key)
                if let value = try? container.decodeIfPresent(String.self, forKey: codingKey), !value.isEmpty {
                    return value
                }
                if let value = try? container.decodeIfPresent(Int.self, forKey: codingKey) {
                    return String(value)
                }
            }
            return nil
        }

        private static func decodeStringArray(
            container: KeyedDecodingContainer<DynamicCodingKey>,
            keys: [String]) -> [String]
        {
            for key in keys {
                let codingKey = DynamicCodingKey(stringValue: key)
                if let values = try? container.decodeIfPresent([String].self, forKey: codingKey), !values.isEmpty {
                    return values
                }
                if let value = try? container.decodeIfPresent(String.self, forKey: codingKey), !value.isEmpty {
                    return [value]
                }
                if let values = try? container.decodeIfPresent([ProductSKU].self, forKey: codingKey),
                   !values.isEmpty
                {
                    return values.flatMap(\.selectors)
                }
            }
            return []
        }

        private static func decodeDouble(
            container: KeyedDecodingContainer<DynamicCodingKey>,
            keys: [String]) -> Double?
        {
            for key in keys {
                let codingKey = DynamicCodingKey(stringValue: key)
                if let value = Self.scalarAmount(in: container, key: codingKey) { return value }
                if let value = try? container.decodeIfPresent(AmountValue.self, forKey: codingKey) {
                    return value.amount
                }
            }
            return nil
        }

        fileprivate static func scalarAmount(
            in container: KeyedDecodingContainer<DynamicCodingKey>,
            key: DynamicCodingKey,
            cents: Bool = false) -> Double?
        {
            // GitHub scales numeric cents only. Strings are already formatted amounts.
            if let value = try? container.decodeIfPresent(Double.self, forKey: key) {
                return cents ? value / 100 : value
            }
            guard let value = try? container.decodeIfPresent(String.self, forKey: key) else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let isNegative = trimmed.first == "-"
            guard !trimmed.dropFirst(isNegative ? 1 : 0).contains("-") else { return nil }
            let unsigned = trimmed.filter { $0.isNumber || $0 == "." }
            return Double(isNegative ? "-\(unsigned)" : unsigned)
        }
    }

    struct GitHubWebIdentity: Equatable {
        let id: String?
        let login: String?

        var displayName: String? {
            self.login ?? self.id.map { "github:user:\($0)" }
        }
    }

    private struct ProductSKU: Decodable {
        let selectors: [String]

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: DynamicCodingKey.self)
            self.selectors = ["sku", "name", "display_name", "displayName", "product", "product_name", "productName"]
                .compactMap { try? container.decodeIfPresent(String.self, forKey: DynamicCodingKey(stringValue: $0)) }
        }
    }

    private struct AmountValue: Decodable {
        let amount: Double?

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: DynamicCodingKey.self)
            self.amount = ["amount", "value", "total", "cents", "formatted"].lazy.compactMap { key in
                Budget.scalarAmount(in: container, key: DynamicCodingKey(stringValue: key), cents: key == "cents")
            }.first
        }
    }

    fileprivate struct DynamicCodingKey: CodingKey {
        let stringValue: String
        var intValue: Int? {
            nil
        }

        init(stringValue: String) {
            self.stringValue = stringValue
        }

        init?(intValue: Int) { nil }
    }

    private static let copilotProductID = "copilot"
    private static let copilotPremiumRequestSKU = "copilot_premium_request"
    private static let copilotAgentPremiumRequestSKU = "copilot_agent_premium_request"
    private static let sparkPremiumRequestSKU = "spark_premium_request"
    private static let copilotBudgetSelectors: Set<String> = [
        copilotProductID,
        copilotPremiumRequestSKU,
        copilotAgentPremiumRequestSKU,
        sparkPremiumRequestSKU,
    ]

    private let cookieHeaderOverride: String?
    private let expectedGitHubAccountIdentifier: String?
    private let browserDetection: BrowserDetection
    private let transport: any ProviderHTTPTransport
    #if os(macOS)
    var sessionLoader: @Sendable (BrowserDetection) throws -> AnySequence<CopilotGitHubCookieImporter.SessionInfo> = {
        try CopilotGitHubCookieImporter.sessionCandidates(browserDetection: $0)
    }
    #endif
    private let now: @Sendable () -> Date

    public init(
        cookieHeaderOverride: String? = nil,
        expectedGitHubAccountIdentifier: String? = nil,
        browserDetection: BrowserDetection = BrowserDetection(),
        transport: any ProviderHTTPTransport = ProviderHTTPClient.shared,
        now: @escaping @Sendable () -> Date = { Date() })
    {
        self.cookieHeaderOverride = CookieHeaderNormalizer.normalize(cookieHeaderOverride)
        self.expectedGitHubAccountIdentifier = CopilotAccountIdentity
            .normalizedExternalIdentifier(expectedGitHubAccountIdentifier)
        self.browserDetection = browserDetection
        self.transport = transport
        self.now = now
    }

    public func fetchBudgetWindows() async throws -> [NamedRateWindow] {
        if let cookieHeaderOverride {
            return try await self.fetchBudgetWindows(cookieHeader: cookieHeaderOverride)
        }

        if let cached = CookieHeaderCache.load(provider: .copilot),
           !cached.cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            do {
                return try await self.fetchBudgetWindows(cookieHeader: cached.cookieHeader)
            } catch Error.notLoggedIn, Error.accountMismatch {
                CookieHeaderCache.clear(provider: .copilot)
            }
        }

        #if os(macOS)
        for session in try self.sessionLoader(self.browserDetection) {
            do {
                let windows = try await self.fetchBudgetWindows(cookieHeader: session.cookieHeader)
                CookieHeaderCache.store(
                    provider: .copilot,
                    cookieHeader: session.cookieHeader,
                    sourceLabel: session.sourceLabel)
                return windows
            } catch Error.notLoggedIn, Error.accountMismatch {
                continue
            }
        }
        #endif

        throw Error.noSessionCookie
    }

    func fetchBudgetWindows(cookieHeader: String) async throws -> [NamedRateWindow] {
        let nonce = try await self.boundFetchNonce(cookieHeader: cookieHeader)
        var allBudgets: [Budget] = []
        let maxPages = 20
        for page in 1...maxPages {
            let response = try await self.fetchBudgetPage(cookieHeader: cookieHeader, nonce: nonce, page: page)
            allBudgets.append(contentsOf: response.budgets)
            guard response.hasNextPage == true else { break }
            if page == maxPages {
                CodexBarLog.logger(LogCategories.providers).warning(
                    "Copilot budget pagination reached page cap",
                    metadata: ["pageCap": "\(maxPages)"])
            }
        }
        return Self.extraRateWindows(from: allBudgets, now: self.now())
    }

    private func boundFetchNonce(cookieHeader: String) async throws -> String? {
        guard let expected = self.expectedGitHubAccountIdentifier else {
            // Without account binding GitHub may accept a request even if the nonce page failed.
            return try? await self.fetchBudgetPageMetadata(cookieHeader: cookieHeader).nonce
        }
        let metadata = try await self.fetchBudgetPageMetadata(cookieHeader: cookieHeader)
        guard Self.webIdentity(metadata.identity, matches: expected) else {
            throw Error.accountMismatch(expected: expected, actual: metadata.identity?.displayName)
        }
        return metadata.nonce
    }

    private struct BudgetPageMetadata {
        let nonce: String?
        let identity: GitHubWebIdentity?
    }

    private func fetchBudgetPageMetadata(cookieHeader: String) async throws -> BudgetPageMetadata {
        guard let url = URL(string: "https://github.com/settings/billing/budgets") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        request.setValue("CodexBar", forHTTPHeaderField: "User-Agent")

        let data = try await self.budgetData(for: request)
        guard let html = String(data: data, encoding: .utf8) else { throw Error.invalidResponse }
        return BudgetPageMetadata(
            nonce: Self.extractFetchNonce(from: html),
            identity: Self.extractGitHubWebIdentity(from: html))
    }

    private func fetchBudgetPage(cookieHeader: String, nonce: String?, page: Int) async throws -> BudgetResponse {
        guard var components = URLComponents(string: "https://github.com/settings/billing/budgets") else {
            throw URLError(.badURL)
        }
        components.queryItems = [
            URLQueryItem(name: "page", value: "\(page)"),
            URLQueryItem(name: "page_size", value: "10"),
            URLQueryItem(name: "scope", value: "customer"),
        ]
        guard let url = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://github.com/settings/billing/budgets", forHTTPHeaderField: "Referer")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue("true", forHTTPHeaderField: "GitHub-Verified-Fetch")
        request.setValue("CodexBar", forHTTPHeaderField: "User-Agent")
        if let nonce, !nonce.isEmpty {
            request.setValue(nonce, forHTTPHeaderField: "X-Fetch-Nonce")
        }

        let data = try await self.budgetData(for: request)
        guard let page = try? JSONDecoder().decode(BudgetResponse.self, from: data) else {
            throw Error.invalidResponse
        }
        return page
    }

    private func budgetData(for request: URLRequest) async throws -> Data {
        let response = try await self.transport.response(for: request)
        switch response.statusCode {
        case 200: return response.data
        case 401, 403: throw Error.notLoggedIn
        default: throw Error.badStatus(response.statusCode)
        }
    }

    static func extractFetchNonce(from html: String) -> String? {
        let patterns = [
            #"x-fetch-nonce"\s+content="([^"]+)""#,
            #"X-Fetch-Nonce"\s*:\s*"([^"]+)""#,
            #"fetchNonce"\s*:\s*"([^"]+)""#,
            #"data-fetch-nonce="([^"]+)""#,
        ]
        for pattern in patterns {
            if let nonce = TextParsing.firstCapture(pattern: pattern, text: html, options: [.caseInsensitive]) {
                return nonce
            }
        }
        return nil
    }

    private static let metaTagRegex = try? NSRegularExpression(
        pattern: #"<meta\b[^>]*>"#,
        options: [.caseInsensitive])

    private static let metaAttributeRegex = try? NSRegularExpression(
        pattern: #"([A-Za-z_:][-A-Za-z0-9_:.]*)\s*=\s*(['"])(.*?)\2"#,
        options: [.caseInsensitive])

    static func extractGitHubWebIdentity(from html: String) -> GitHubWebIdentity? {
        guard let metaTagRegex, let metaAttributeRegex else { return nil }
        let idNames = ["octolytics-actor-id", "analytics-user-id", "user-id"]
        let loginNames = ["user-login", "octolytics-actor-login", "analytics-user-login"]
        let expectedNames = Set(idNames + loginNames)
        var contentByName: [String: String] = [:]
        let htmlRange = NSRange(html.startIndex..<html.endIndex, in: html)
        for tagMatch in metaTagRegex.matches(in: html, range: htmlRange) {
            guard let tagRange = Range(tagMatch.range, in: html) else { continue }
            let tag = String(html[tagRange])
            let tagNSRange = NSRange(tag.startIndex..<tag.endIndex, in: tag)
            var attributes: [String: String] = [:]
            for attributeMatch in metaAttributeRegex.matches(in: tag, range: tagNSRange) {
                guard let keyRange = Range(attributeMatch.range(at: 1), in: tag),
                      let valueRange = Range(attributeMatch.range(at: 3), in: tag)
                else { continue }
                attributes[String(tag[keyRange]).lowercased()] = String(tag[valueRange])
            }
            guard let name = attributes["name"]?.lowercased(),
                  expectedNames.contains(name),
                  contentByName[name] == nil,
                  let content = attributes["content"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !content.isEmpty
            else { continue }
            contentByName[name] = content
        }
        let id = idNames.lazy.compactMap { contentByName[$0] }.first
        let login = loginNames.lazy.compactMap { contentByName[$0] }.first
        return id == nil && login == nil ? nil : GitHubWebIdentity(id: id, login: login)
    }

    static func webIdentity(_ identity: GitHubWebIdentity?, matches expectedIdentifier: String?) -> Bool {
        guard let expected = CopilotAccountIdentity.normalizedExternalIdentifier(expectedIdentifier),
              let identity
        else { return false }
        if let expectedID = self.githubUserID(from: expected) {
            return identity.id == expectedID
        }
        return identity.login?.lowercased() == expected
    }

    private static func githubUserID(from identifier: String) -> String? {
        let prefix = "github:user:"
        guard identifier.hasPrefix(prefix) else { return nil }
        let suffix = String(identifier.dropFirst(prefix.count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return suffix.isEmpty ? nil : suffix
    }

    static func extraRateWindows(from budgets: [Budget], now: Date) -> [NamedRateWindow] {
        var usedIDs = Set<String>()
        let resetDate = self.approximateNextMonthResetDate(now: now)
        lazy var resetDescription = resetDate.map { UsageFormatter.resetDescription(from: $0, now: now) }
        return budgets.compactMap { budget in
            guard budget.budgetAmount > 0 else { return nil }
            let selectors = budget.normalizedSelectors
            guard !selectors.isDisjoint(with: self.copilotBudgetSelectors) else { return nil }
            let title = self.windowTitle(for: budget, selectors: selectors)
            let id = self.uniqueWindowID(for: budget, title: title, usedIDs: &usedIDs)
            let usedPercent = min(999, max(0, budget.currentAmount / budget.budgetAmount * 100))
            let window = RateWindow(
                usedPercent: usedPercent,
                windowMinutes: nil,
                resetsAt: resetDate,
                resetDescription: resetDescription)
            return NamedRateWindow(id: id, title: title, window: window)
        }
    }

    static func normalizedBillingIdentifier(_ value: String) -> String? {
        let slug = TextParsing.slug(value).replacingOccurrences(of: "-", with: "_")
        guard !slug.isEmpty else { return nil }
        guard slug.contains("premium"), slug.contains("request") else { return slug }
        if slug.contains("spark") { return self.sparkPremiumRequestSKU }
        if slug.contains("agent"), slug.contains("cloud") || slug.contains("coding") {
            return self.copilotAgentPremiumRequestSKU
        }
        if slug.contains("bundled") || slug == "premium_request" || slug == "premium_requests" {
            return self.copilotPremiumRequestSKU
        }
        if slug.contains("copilot") {
            return slug.contains("agent") ? self.copilotAgentPremiumRequestSKU : self.copilotPremiumRequestSKU
        }
        return slug
    }

    private static func windowTitle(for budget: Budget, selectors: Set<String>) -> String {
        let budgetType = if selectors == [self.copilotProductID] {
            "Copilot"
        } else if selectors.contains(self.copilotAgentPremiumRequestSKU) {
            "Copilot Agent Premium Requests"
        } else if selectors.contains(self.sparkPremiumRequestSKU) {
            "Spark Premium Requests"
        } else if selectors.contains(self.copilotPremiumRequestSKU) {
            "All Premium Request SKUs"
        } else if let name = budget.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty
        {
            name
        } else {
            "Copilot Premium Requests"
        }
        return "Budget - \(budgetType)"
    }

    private static func uniqueWindowID(
        for budget: Budget,
        title: String,
        usedIDs: inout Set<String>) -> String
    {
        let source = budget.id ?? budget.budgetProductSkus.joined(separator: "-")
        let slug = TextParsing.slug(source.isEmpty ? title : source)
        let base = slug.isEmpty ? "copilot-budget" : "copilot-budget-\(slug)"
        var candidate = base
        var suffix = 2
        while !usedIDs.insert(candidate).inserted {
            candidate = "\(base)-\(suffix)"
            suffix += 1
        }
        return candidate
    }

    private static func approximateNextMonthResetDate(now: Date) -> Date? {
        // GitHub's budget response does not expose a reset instant. Use the local
        // start of next month as a display-only approximation.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let components = calendar.dateComponents([.year, .month], from: now)
        guard let monthStart = calendar.date(from: DateComponents(
            year: components.year,
            month: components.month,
            day: 1))
        else {
            return nil
        }
        return calendar.date(byAdding: .month, value: 1, to: monthStart)
    }
}

#if os(macOS)
enum CopilotGitHubCookieImporter {
    private static let cookieClient = BrowserCookieClient()
    private static let cookieImportOrder: BrowserCookieImportOrder =
        ProviderDefaults.metadata[.copilot]?.browserCookieOrder ?? Browser.defaultImportOrder
    private static let sessionCookieNames: Set<String> = [
        "user_session",
        "__Host-user_session_same_site",
        "_gh_sess",
        "logged_in",
        "dotcom_user",
    ]

    struct SessionInfo: Sendable {
        let cookies: [HTTPCookie]
        let sourceLabel: String

        var cookieHeader: String {
            self.cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        }
    }

    static func sessionCandidates(
        browserDetection: BrowserDetection,
        loadRecords: @escaping (Browser, BrowserCookieQuery, ((String) -> Void)?) throws
            -> [BrowserCookieStoreRecords] = { try cookieClient.codexBarRecords(matching: $1, in: $0, logger: $2) })
        throws -> AnySequence<SessionInfo>
    {
        try BrowserCookieImportSupport.collectSessions(
            from: self.cookieImportOrder.lazyCookieImportCandidates(using: browserDetection),
            missingError: nil,
            logger: { _ in },
            load: { browser in
                let query = BrowserCookieQuery(domains: ["github.com", "www.github.com"])
                let sources = try loadRecords(browser, query, nil)
                return sources.compactMap { source -> SessionInfo? in
                    guard !source.records.isEmpty else { return nil }
                    let cookies = BrowserCookieClient.makeHTTPCookies(source.records, origin: query.origin)
                    guard cookies.contains(where: { self.sessionCookieNames.contains($0.name) }) else {
                        return nil
                    }
                    return SessionInfo(cookies: cookies, sourceLabel: source.label)
                }
            })
    }
}
#endif
