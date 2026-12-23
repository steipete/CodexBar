import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct AlibabaCodingPlanCookies: Codable, Sendable {
    let api: String
    let dashboard: String?
    let userInfo: String?

    init(header: String) {
        self.api = header
        self.dashboard = header
        self.userInfo = header
    }

    init?(cached: String) {
        guard let data = Data(base64Encoded: cached),
              let headers = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = headers
    }

    init?(cookies: [HTTPCookie], region: AlibabaCodingPlanAPIRegion) {
        // An explicit HTTPS proxy represents these same three regional destinations.
        guard let api = OneConsoleCookieHeaderBuilder.header(from: cookies, targetURL: region.consoleRPCURL) else {
            return nil
        }
        self.api = api
        self.dashboard = OneConsoleCookieHeaderBuilder.header(from: cookies, targetURL: region.dashboardURL)
        let info = region.dashboardURL.deletingLastPathComponent().appendingPathComponent("tool/user/info.json")
        self.userInfo = OneConsoleCookieHeaderBuilder.header(from: cookies, targetURL: info)
    }
}

public struct AlibabaCodingPlanUsageFetcher: Sendable {
    private static let log = CodexBarLog.logger("alibaba-coding-plan")
    private static let browserLikeUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) " +
        "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36"
    private static let safariLikeUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) " +
        "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.3 Safari/605.1.15"

    enum AuthMode {
        case apiKey
        case webSession
    }

    public static func fetchUsage(
        apiKey: String,
        region: AlibabaCodingPlanAPIRegion = .international,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        now: Date = Date(),
        transport: any ProviderHTTPTransport = ProviderHTTPClient.shared) async throws -> AlibabaCodingPlanUsageSnapshot
    {
        let cleanedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedKey.isEmpty else {
            throw AlibabaCodingPlanUsageError.invalidCredentials
        }
        if let rejectedKey = AlibabaCodingPlanSettingsReader.rejectedEndpointOverrideKey(environment: environment) {
            throw ProviderEndpointOverrideError.alibabaCodingPlan(rejectedKey)
        }

        do {
            return try await self.fetchUsageOnce(
                apiKey: cleanedKey,
                region: region,
                environment: environment,
                now: now,
                transport: transport)
        } catch let error as AlibabaCodingPlanUsageError {
            guard region == .international, error.shouldRetryOnAlternateRegion else { throw error }
            Self.log.debug("Alibaba Coding Plan request failed on intl host; retrying cn host")
            return try await self.fetchUsageOnce(
                apiKey: cleanedKey,
                region: .chinaMainland,
                environment: environment,
                now: now,
                transport: transport)
        }
    }

    public static func fetchUsage(
        cookieHeader: String,
        region: AlibabaCodingPlanAPIRegion = .international,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        now: Date = Date(),
        transport: any ProviderHTTPTransport = ProviderHTTPClient.shared) async throws -> AlibabaCodingPlanUsageSnapshot
    {
        guard let normalizedCookie = CookieHeaderNormalizer.normalize(cookieHeader) else {
            throw AlibabaCodingPlanSettingsError.invalidCookie
        }
        return try await self.fetchUsage(region: region) { target in
            try await self.fetchUsageOnce(
                cookies: AlibabaCodingPlanCookies(header: normalizedCookie),
                region: target,
                environment: environment,
                now: now,
                transport: transport)
        }
    }

    static func fetchUsage(
        region: AlibabaCodingPlanAPIRegion,
        load: (AlibabaCodingPlanAPIRegion) async throws -> AlibabaCodingPlanUsageSnapshot)
        async throws -> AlibabaCodingPlanUsageSnapshot
    {
        do {
            return try await load(region)
        } catch {
            guard region == .international else { throw error }
            switch error {
            case AlibabaCodingPlanSettingsError.missingCookie: break
            case let failure as AlibabaCodingPlanUsageError where failure.shouldRetryOnAlternateRegion: break
            default: throw error
            }
            do {
                return try await load(.chinaMainland)
            } catch AlibabaCodingPlanSettingsError.missingCookie {
                throw error
            }
        }
    }

    private static func fetchUsageOnce(
        apiKey: String,
        region: AlibabaCodingPlanAPIRegion,
        environment: [String: String],
        now: Date,
        transport: any ProviderHTTPTransport) async throws -> AlibabaCodingPlanUsageSnapshot
    {
        let url = self.resolveQuotaURL(region: region, environment: environment)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = self.queryCodingPlanAPIRequestBody(region: region)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(apiKey, forHTTPHeaderField: "X-DashScope-API-Key")
        request.setValue(Self.browserLikeUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(region.gatewayBaseURLString, forHTTPHeaderField: "Origin")
        request.setValue(region.dashboardURL.absoluteString, forHTTPHeaderField: "Referer")

        return try await self.fetchQuota(request, transport: transport, now: now, authMode: .apiKey)
    }

    static func fetchUsageOnce(
        cookies: AlibabaCodingPlanCookies,
        region: AlibabaCodingPlanAPIRegion,
        environment: [String: String],
        now: Date = Date(),
        transport: any ProviderHTTPTransport = ProviderHTTPClient.shared) async throws -> AlibabaCodingPlanUsageSnapshot
    {
        if let rejectedKey = AlibabaCodingPlanSettingsReader.rejectedEndpointOverrideKey(environment: environment) {
            throw ProviderEndpointOverrideError.alibabaCodingPlan(rejectedKey)
        }
        let cookieHeader = cookies.api
        let url = self.resolveQuotaURL(region: region, environment: environment, console: true)
        let secToken = try await self.resolveConsoleSECToken(
            cookies: cookies,
            region: region,
            environment: environment,
            transport: transport)
        let anonymousID = self.extractCookieValue(name: "cna", from: cookieHeader)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = self.queryCodingPlanConsoleRequestBody(
            region: region,
            secToken: secToken,
            anonymousID: anonymousID)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        if let csrf = self.extractCookieValue(name: "login_aliyunid_csrf", from: cookieHeader) ??
            self.extractCookieValue(name: "csrf", from: cookieHeader)
        {
            request.setValue(csrf, forHTTPHeaderField: "x-xsrf-token")
            request.setValue(csrf, forHTTPHeaderField: "x-csrf-token")
        }
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue(Self.browserLikeUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(region.gatewayBaseURLString, forHTTPHeaderField: "Origin")
        request.setValue(region.consoleRefererURL.absoluteString, forHTTPHeaderField: "Referer")

        return try await self.fetchQuota(request, transport: transport, now: now, authMode: .webSession)
    }

    private static func fetchQuota(
        _ request: URLRequest,
        transport: any ProviderHTTPTransport,
        now: Date,
        authMode: AuthMode) async throws -> AlibabaCodingPlanUsageSnapshot
    {
        let response = try await transport.response(for: request)
        let data = response.data
        guard response.statusCode == 200 else {
            if authMode == .webSession,
               response.response.isAlibabaLoginRedirect { throw AlibabaCodingPlanUsageError.loginRequired }
            if response.statusCode == 401 || response.statusCode == 403 {
                throw authMode == .apiKey ? AlibabaCodingPlanUsageError.invalidCredentials : .loginRequired
            }
            let body = String(data: data, encoding: .utf8) ?? ""
            Self.log.error("Alibaba Coding Plan returned \(response.statusCode): \(body)")
            throw AlibabaCodingPlanUsageError.apiError("HTTP \(response.statusCode)")
        }

        return try self.parseUsageSnapshot(from: data, now: now, authMode: authMode)
    }

    private static func queryCodingPlanAPIRequestBody(region: AlibabaCodingPlanAPIRegion) -> Data {
        let payload: [String: Any] = [
            "queryCodingPlanInstanceInfoRequest": [
                "commodityCode": region.commodityCode,
            ],
        ]
        return (try? JSONSerialization.data(withJSONObject: payload, options: [])) ?? Data("{}".utf8)
    }

    private static func queryCodingPlanConsoleRequestBody(
        region: AlibabaCodingPlanAPIRegion,
        secToken: String,
        anonymousID: String?) -> Data
    {
        let traceID = UUID().uuidString.lowercased()
        var cornerstoneParam: [String: Any] = [
            "feTraceId": traceID,
            "feURL": region.dashboardURL.absoluteString,
            "protocol": "V2",
            "console": "ONE_CONSOLE",
            "productCode": "p_efm",
            "domain": region.consoleDomain,
            "consoleSite": region.consoleSite,
            "userNickName": "",
            "userPrincipalName": "",
            "xsp_lang": "en-US",
        ]
        if let anonymousID, !anonymousID.isEmpty {
            cornerstoneParam["X-Anonymous-Id"] = anonymousID
        }

        let paramsObject: [String: Any] = [
            "Api": region.consoleQuotaAPIName,
            "V": "1.0",
            "Data": [
                "queryCodingPlanInstanceInfoRequest": [
                    "commodityCode": region.commodityCode,
                    "onlyLatestOne": true,
                ],
                "cornerstoneParam": cornerstoneParam,
            ],
        ]

        guard let paramsData = try? JSONSerialization.data(withJSONObject: paramsObject, options: []),
              let paramsString = String(data: paramsData, encoding: .utf8)
        else {
            return Data()
        }

        return FormURLEncoding.body([
            ("params", paramsString),
            ("region", region.currentRegionID),
            ("sec_token", secToken),
        ])
    }

    static func resolveQuotaURL(
        region: AlibabaCodingPlanAPIRegion,
        environment: [String: String],
        console: Bool = false) -> URL
    {
        if let override = AlibabaCodingPlanSettingsReader.quotaURL(environment: environment) {
            return override
        }
        return AlibabaConsoleURL.replacingHost(
            of: console ? region.consoleRPCURL : region.quotaURL,
            with: AlibabaCodingPlanSettingsReader.hostOverride(environment: environment))
    }

    static func resolveConsoleDashboardURL(
        region: AlibabaCodingPlanAPIRegion,
        environment: [String: String]) -> URL
    {
        AlibabaConsoleURL.replacingHost(
            of: region.dashboardURL, with: AlibabaCodingPlanSettingsReader.hostOverride(environment: environment))
    }

    private static func resolveConsoleSECToken(
        cookies: AlibabaCodingPlanCookies,
        region: AlibabaCodingPlanAPIRegion,
        environment: [String: String],
        transport: any ProviderHTTPTransport) async throws -> String
    {
        let cookieSECToken = self.extractCookieValue(name: "sec_token", from: cookies.api)

        let dashboardURL = self.resolveConsoleDashboardURL(region: region, environment: environment)

        var request = URLRequest(url: dashboardURL)
        request.httpMethod = "GET"
        request.setValue(cookies.dashboard, forHTTPHeaderField: "Cookie")
        request.setValue(Self.safariLikeUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(
            "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            forHTTPHeaderField: "Accept")

        if let response = try? await transport.response(for: request),
           response.statusCode == 200,
           let html = String(data: response.data, encoding: .utf8),
           let token = self.extractConsoleSECToken(from: html),
           !token.isEmpty
        {
            return token
        }

        if let token = try? await self.fetchSECTokenFromUserInfo(
            cookieHeader: cookies.userInfo,
            region: region,
            environment: environment,
            transport: transport)
        {
            return token
        }

        if let cookieSECToken, !cookieSECToken.isEmpty {
            return cookieSECToken
        }

        throw AlibabaCodingPlanUsageError.loginRequired
    }

    private static func fetchSECTokenFromUserInfo(
        cookieHeader: String?,
        region: AlibabaCodingPlanAPIRegion,
        environment: [String: String],
        transport: any ProviderHTTPTransport) async throws -> String?
    {
        let gatewayBaseURL = AlibabaCodingPlanSettingsReader.hostOverride(environment: environment)
            .flatMap { ProviderEndpointOverrideValidator.normalizedHTTPSURL(from: $0) }
            ?? URL(string: region.gatewayBaseURLString)!
        let userInfoURL = gatewayBaseURL.appendingPathComponent("tool/user/info.json")
        var request = URLRequest(url: userInfoURL)
        request.httpMethod = "GET"
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue(Self.safariLikeUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        let referer = gatewayBaseURL.absoluteString.hasSuffix("/") ? gatewayBaseURL.absoluteString : gatewayBaseURL
            .absoluteString + "/"
        request.setValue(referer, forHTTPHeaderField: "Referer")

        let response = try await transport.response(for: request)
        guard response.statusCode == 200 else {
            return nil
        }

        let object = try JSONSerialization.jsonObject(with: response.data, options: [])
        let expanded = OneConsoleJSON.expandEmbeddedJSON(object)
        return self.findFirstString(forKeys: ["secToken", "sec_token"], in: expanded)
    }

    static func parseUsageSnapshot(
        from data: Data,
        now: Date = Date(),
        authMode: AuthMode = .webSession) throws -> AlibabaCodingPlanUsageSnapshot
    {
        guard !data.isEmpty else {
            throw AlibabaCodingPlanUsageError.parseFailed("Empty response body")
        }

        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            if self.isLikelyLoginHTML(data) {
                throw authMode == .apiKey ? AlibabaCodingPlanUsageError.apiKeyUnavailableInRegion : .loginRequired
            }
            throw AlibabaCodingPlanUsageError.parseFailed("Invalid JSON response")
        }
        let expanded = OneConsoleJSON.expandEmbeddedJSON(object)
        guard let dictionary = expanded as? [String: Any] else {
            throw AlibabaCodingPlanUsageError.parseFailed("Unexpected payload")
        }

        if let statusCode = self.findFirstInt(forKeys: ["statusCode", "status_code", "code"], in: dictionary),
           statusCode != 0,
           statusCode != 200
        {
            let message = self.findFirstString(
                forKeys: ["statusMessage", "status_msg", "message", "msg", "errorMsg"],
                in: dictionary)
                ?? "status code \(statusCode)"
            let lower = message.lowercased()
            if statusCode == 401 || statusCode == 403 || lower.contains("api key") || lower.contains("unauthorized") {
                throw AlibabaCodingPlanUsageError.invalidCredentials
            }
            throw AlibabaCodingPlanUsageError.apiError(message)
        }

        try self.throwIfLoginOrExpiredSessionError(in: dictionary, authMode: authMode)

        let instances = self.instances(in: dictionary)
        let (instanceInfo, active) = self.selectedInstance(instances, now: now)
        // An active plan must never inherit another instance's name or counters.
        let scoped = instances.count > 1 && active
        let quotaInfo = instanceInfo.flatMap(self.findQuotaInfo(in:)) ??
            (scoped ? nil : self.findQuotaInfo(in: dictionary))
        let planName = self.findPlanName(
            in: dictionary, selected: instanceInfo, instances: instances, scoped: scoped)
        if let quota = quotaInfo {
            let snapshot = AlibabaCodingPlanUsageSnapshot(
                planName: planName,
                fiveHourUsedQuota: self.anyInt(for: ["per5HourUsedQuota", "perFiveHourUsedQuota"], in: quota),
                fiveHourTotalQuota: self.anyInt(for: ["per5HourTotalQuota", "perFiveHourTotalQuota"], in: quota),
                fiveHourNextRefreshTime: self.anyDate(
                    for: ["per5HourQuotaNextRefreshTime", "perFiveHourQuotaNextRefreshTime"],
                    in: quota),
                weeklyUsedQuota: self.anyInt(for: ["perWeekUsedQuota"], in: quota),
                weeklyTotalQuota: self.anyInt(for: ["perWeekTotalQuota"], in: quota),
                weeklyNextRefreshTime: self.anyDate(for: ["perWeekQuotaNextRefreshTime"], in: quota),
                monthlyUsedQuota: self.anyInt(for: ["perBillMonthUsedQuota", "perMonthUsedQuota"], in: quota),
                monthlyTotalQuota: self.anyInt(for: ["perBillMonthTotalQuota", "perMonthTotalQuota"], in: quota),
                monthlyNextRefreshTime: self.anyDate(
                    for: ["perBillMonthQuotaNextRefreshTime", "perMonthQuotaNextRefreshTime"],
                    in: quota),
                updatedAt: now)

            if snapshot.fiveHourTotalQuota != nil ||
                snapshot.weeklyTotalQuota != nil ||
                snapshot.monthlyTotalQuota != nil
            {
                return snapshot
            }
        }
        if active || (instanceInfo == nil && self.activeSignalScore(in: dictionary, now: now) > 0), let planName {
            return AlibabaCodingPlanUsageSnapshot(
                planName: planName,
                fiveHourUsedQuota: nil,
                fiveHourTotalQuota: nil,
                fiveHourNextRefreshTime: nil,
                weeklyUsedQuota: nil,
                weeklyTotalQuota: nil,
                weeklyNextRefreshTime: nil,
                monthlyUsedQuota: nil,
                monthlyTotalQuota: nil,
                monthlyNextRefreshTime: nil,
                updatedAt: now)
        }
        let diagnostics = self.payloadDiagnostics(payload: dictionary)
        if quotaInfo == nil {
            Self.log.error("Alibaba coding plan quota payload missing expected fields: \(diagnostics)")
            throw AlibabaCodingPlanUsageError.parseFailed("Missing coding plan quota data (\(diagnostics))")
        }
        Self.log.error("Alibaba coding plan payload had no usable windows: \(diagnostics)")
        throw AlibabaCodingPlanUsageError.parseFailed("No quota windows found in payload (\(diagnostics))")
    }

    private static func throwIfLoginOrExpiredSessionError(
        in dictionary: [String: Any],
        authMode: AuthMode) throws
    {
        let failingFrame = OneConsoleJSON.firstMatch(in: dictionary) { dict in
            self.parseBool(dict["success"]) == false || self.parseBool(dict["Success"]) == false ? dict : nil
        }
        let codeCandidates = [
            failingFrame.flatMap {
                self.findFirstString(forKeys: ["errorCode", "Code", "code", "status", "statusCode"], in: $0)
            },
            self.findFirstString(forKeys: ["errorCode"], in: dictionary),
            self.findFirstString(forKeys: ["code", "Code", "status", "statusCode"], in: dictionary),
        ]
        let messageCandidates = [
            failingFrame.flatMap {
                self.findFirstString(
                    forKeys: ["errorMsg", "Message", "message", "msg", "statusMessage"],
                    in: $0)
            },
            self.findFirstString(forKeys: ["errorMsg"], in: dictionary),
            self.findFirstString(forKeys: ["message", "Message", "msg", "statusMessage"], in: dictionary),
        ]
        let combinedCode = codeCandidates.compactMap(\.self).joined(separator: " ").lowercased()
        let combinedMessage = messageCandidates.compactMap(\.self).joined(separator: " ").lowercased()
        let combined = "\(combinedCode) \(combinedMessage)"

        let loginMarkers = [
            "login",
            "log in",
            "notlogined",
            "postonlyortokenerror",
            "tokenerror",
            "request has expired",
            "refresh page",
            "请求已经过期",
        ]
        if loginMarkers.contains(where: combined.contains) {
            throw authMode == .apiKey ? AlibabaCodingPlanUsageError.apiKeyUnavailableInRegion : .loginRequired
        }
        if authMode == .apiKey,
           combinedMessage.contains("console session") || combinedMessage.contains("api key mode may be unavailable")
        {
            throw AlibabaCodingPlanUsageError.apiKeyUnavailableInRegion
        }
    }

    private static func isLikelyLoginHTML(_ data: Data) -> Bool {
        guard let text = String(data: data, encoding: .utf8)?.lowercased() else { return false }
        return (text.contains("<html") || text.contains("<!doctype html")) &&
            (text.contains("login") || text.contains("sign in") || text.contains("signin"))
    }

    private static func instances(in payload: [String: Any]) -> [[String: Any]] {
        let infos = OneConsoleJSON.findFirstValue(
            forExactKeys: ["codingPlanInstanceInfos", "coding_plan_instance_infos"],
            in: payload,
            transform: { $0 as? [Any] })
        return infos?.compactMap { $0 as? [String: Any] } ?? []
    }

    private static func findPlanName(
        in payload: [String: Any], selected: [String: Any]?, instances: [[String: Any]], scoped: Bool) -> String?
    {
        let keys = ["planName", "plan_name", "instanceName", "instance_name", "packageName", "package_name"]
        let planKeys = ["planName", "plan_name", "packageName", "package_name"]
        if let selected,
           let name = self.anyString(for: keys, in: selected) ?? self.findFirstString(forKeys: planKeys, in: selected)
        {
            return name
        }
        if !scoped {
            for info in instances.dropFirst() {
                if let name = self.anyString(for: keys, in: info) { return name }
            }
        }
        return OneConsoleJSON.findFirstValue(
            forExactKeys: planKeys, in: payload, descendingIntoArrays: !scoped, transform: OneConsoleJSON.string)
    }

    private static func selectedInstance(
        _ instances: [[String: Any]], now: Date) -> (info: [String: Any]?, active: Bool)
    {
        var best = instances.first
        var bestScore = 0
        for info in instances {
            let score = self.activeSignalScore(in: info, now: now)
            if score > bestScore {
                best = info
                bestScore = score
            }
        }
        return (best, bestScore > 0)
    }

    private static func activeSignalScore(in source: [String: Any], now: Date) -> Int {
        if let status = self.anyString(for: ["status", "instanceStatus"], in: source)?.uppercased() {
            if ["VALID", "ACTIVE"].contains(status) {
                return 3
            }
            if ["EXPIRED", "INVALID", "INACTIVE", "DISABLED", "TERMINATED", "STOPPED"].contains(status) {
                return -1
            }
        }

        if let isActive = OneConsoleJSON.firstValue(
            forKeys: ["isActive", "active"],
            in: source,
            transform: self.parseBool)
        {
            return isActive ? 3 : -1
        }

        if let expiry = self.anyDate(for: ["endTime", "periodEndTime", "expireTime", "expirationTime"], in: source),
           expiry.timeIntervalSince(now) > 0
        {
            return 1
        }

        return 0
    }

    private static func payloadDiagnostics(payload: [String: Any]) -> String {
        let topKeys = payload.keys.sorted()
        let dataDict = self.findFirstDictionary(forKeys: ["data", "successResponse", "success_response"], in: payload)
        let dataKeys = dataDict?.keys.sorted() ?? []
        let instanceInfo = self.selectedInstance(self.instances(in: payload), now: Date()).info
        let instanceKeys = instanceInfo?.keys.sorted() ?? []
        let hasQuota = self.findQuotaInfo(in: payload) != nil
        let planUsage =
            self.anyString(for: ["planUsage", "usageRate", "usage", "usageValue"], in: instanceInfo ?? [:]) ??
            self.findFirstString(forKeys: ["planUsage", "usageRate", "usage", "usageValue"], in: payload)
        let compactPlanUsage = planUsage?.replacingOccurrences(of: "\n", with: " ") ?? "none"
        let status = self.anyString(for: ["status", "instanceStatus"], in: instanceInfo ?? [:]) ?? "none"

        return "topKeys=\(topKeys.joined(separator: ",")) dataKeys=\(dataKeys.joined(separator: ",")) " +
            "instanceKeys=\(instanceKeys.joined(separator: ",")) hasQuota=\(hasQuota ? "1" : "0") " +
            "status=\(status) planUsage=\(compactPlanUsage)"
    }

    private static func findQuotaInfo(in payload: [String: Any]) -> [String: Any]? {
        if let direct = self.findFirstDictionary(
            forKeys: ["codingPlanQuotaInfo", "coding_plan_quota_info"],
            in: payload)
        {
            return direct
        }
        return OneConsoleJSON.findObject(
            containingAnyOf: [
                "per5HourUsedQuota",
                "per5HourTotalQuota",
                "perWeekUsedQuota",
                "perWeekTotalQuota",
                "perBillMonthUsedQuota",
                "perBillMonthTotalQuota",
            ],
            in: payload)
    }

    private static func findFirstDictionary(forKeys keys: [String], in value: Any) -> [String: Any]? {
        // Preserve Coding Plan's dictionary-only named-object lookup.
        OneConsoleJSON.findFirstValue(
            forExactKeys: keys, in: value, descendingIntoArrays: false, transform: { $0 as? [String: Any] })
    }

    private static func findFirstInt(forKeys keys: [String], in value: Any) -> Int? {
        OneConsoleJSON.findFirstValue(forExactKeys: keys, in: value, transform: OneConsoleJSON.int)
    }

    private static func findFirstString(forKeys keys: [String], in value: Any) -> String? {
        OneConsoleJSON.findFirstValue(forExactKeys: keys, in: value, transform: OneConsoleJSON.string)
    }

    private static func anyInt(for keys: [String], in dict: [String: Any]) -> Int? {
        OneConsoleJSON.firstValue(forKeys: keys, in: dict, transform: OneConsoleJSON.int)
    }

    private static func anyString(for keys: [String], in dict: [String: Any]) -> String? {
        OneConsoleJSON.firstValue(forKeys: keys, in: dict, transform: OneConsoleJSON.string)
    }

    private static func anyDate(for keys: [String], in dict: [String: Any]) -> Date? {
        OneConsoleJSON.firstValue(forKeys: keys, in: dict, transform: OneConsoleJSON.date)
    }

    private static func parseBool(_ raw: Any?) -> Bool? {
        if let value = raw as? Bool {
            return value
        }
        if let number = raw as? NSNumber {
            return number.boolValue
        }
        guard let string = OneConsoleJSON.string(raw)?.lowercased() else { return nil }
        switch string {
        case "true", "1", "yes", "active", "valid":
            return true
        case "false", "0", "no", "inactive", "invalid", "expired":
            return false
        default:
            return nil
        }
    }

    private static func extractConsoleSECToken(from html: String) -> String? {
        let patterns = [
            #"SEC_TOKEN\s*:\s*\"([^\"]+)\""#,
            #"SEC_TOKEN\s*:\s*'([^']+)'"#,
            #"secToken\s*:\s*\"([^\"]+)\""#,
            #"sec_token\s*:\s*\"([^\"]+)\""#,
            #"sec_token\s*:\s*'([^']+)'"#,
            #"\"SEC_TOKEN\"\s*:\s*\"([^\"]+)\""#,
            #"\"sec_token\"\s*:\s*\"([^\"]+)\""#,
        ]

        for pattern in patterns {
            if let token = OneConsoleSECTokenResolver.firstMatchGroup(pattern: pattern, in: html), !token.isEmpty {
                return token
            }
        }
        return nil
    }

    private static func extractCookieValue(name: String, from cookieHeader: String) -> String? {
        let segments = cookieHeader.split(separator: ";")
        for segment in segments {
            let part = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let index = part.firstIndex(of: "=") else { continue }
            let key = String(part[..<index]).trimmingCharacters(in: .whitespacesAndNewlines)
            if key == name {
                let value = String(part[part.index(after: index)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }
}

public enum AlibabaCodingPlanUsageError: LocalizedError, Sendable, Equatable, ProviderAuthenticationFailure {
    case loginRequired
    case invalidCredentials
    case networkError(String)
    case apiError(String)
    case parseFailed(String)
    case apiKeyUnavailableInRegion

    var shouldRetryOnAlternateRegion: Bool {
        switch self {
        case .loginRequired, .invalidCredentials:
            true
        case .apiKeyUnavailableInRegion, .networkError:
            false
        case let .apiError(message):
            message.contains("HTTP 404") || message.contains("HTTP 403")
        case let .parseFailed(message):
            message.contains("Missing coding plan quota data") || message.contains("No quota windows found")
        }
    }

    public var errorDescription: String? {
        switch self {
        case .loginRequired:
            "Alibaba Coding Plan console login is required. " +
                "Sign in to Model Studio/Bailian in a supported browser or paste a Cookie header."
        case .invalidCredentials:
            "Alibaba Coding Plan API credentials are invalid or expired."
        case .apiKeyUnavailableInRegion:
            "Alibaba Coding Plan quota is not available through Coding Plan API keys for this account/region. " +
                "Use cookie authentication in Settings -> Providers -> Alibaba if the Alibaba console exposes a " +
                "compatible session, or switch regions if quota API access is available there."
        case let .networkError(message):
            "Alibaba Coding Plan network error: \(message)"
        case let .apiError(message):
            "Alibaba Coding Plan API error: \(message)"
        case let .parseFailed(message):
            "Failed to parse Alibaba Coding Plan response: \(message)"
        }
    }

    package var isAuthenticationFailure: Bool {
        switch self {
        case .loginRequired, .invalidCredentials: true
        default: false
        }
    }
}
