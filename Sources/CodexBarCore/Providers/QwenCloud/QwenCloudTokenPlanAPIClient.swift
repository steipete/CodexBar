import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Qwen Cloud token-plan gateway client.
///
/// Owns request construction (cornerstoneParam envelope, CSRF / cookie /
/// origin / referer headers, percent-encoded form body) for the three
/// `zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/*` endpoints the
/// dashboard exposes. Endpoint URLs and required authentication metadata
/// (sec_token) come from the caller; the client does not own the session
/// itself.
struct QwenCloudTokenPlanAPIClient: Sendable {
    struct Context: Sendable {
        let secToken: String
        let secTokenSource: String
        @ProcessEnvironment private(set) var environment: [String: String]
        let apiCookieHeader: String
        let dashboardURL: URL
    }

    let transport: any ProviderHTTPTransport
    let context: Context

    func fetch(api: String, dataParameters: [String: String] = [:]) async throws -> Data {
        let context = self.context
        let url = QwenCloudUsageFetcher.resolveAPIURL(api: api, environment: context.environment)
        guard let host = url.host else {
            throw QwenCloudUsageError.networkError("Invalid quota URL")
        }

        let cookies = CookieHeaderNormalizer.pairs(from: context.apiCookieHeader)
        func cookie(_ name: String) -> String? {
            cookies.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
        let loginCSRF = cookie("login_aliyunid_csrf")
        let paramsJSON = try self.parameters(api: api, dataParameters: dataParameters, anonymousID: cookie("cna"))

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue(context.apiCookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue(
            QwenCloudUsageFetcher.gatewayHostBase(environment: context.environment),
            forHTTPHeaderField: "Origin")
        request.setValue(context.dashboardURL.absoluteString, forHTTPHeaderField: "Referer")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        if let csrf = loginCSRF ?? cookie("csrf") {
            request.setValue(csrf, forHTTPHeaderField: "x-xsrf-token")
            request.setValue(csrf, forHTTPHeaderField: "x-csrf-token")
        }

        request.httpBody = FormURLEncoding.body([
            ("product", QwenCloudUsageFetcher.consoleProduct),
            ("action", QwenCloudUsageFetcher.consoleAction),
            ("sec_token", context.secToken),
            ("region", QwenCloudUsageFetcher.region),
            ("language", QwenCloudUsageFetcher.language),
            ("params", paramsJSON),
        ])
        QwenCloudUsageFetcher.log.info(
            "Fetching Qwen Cloud token plan API",
            metadata: [
                "api": api,
                "apiHost": host,
                "apiCookieNames": cookies.map(\.name).uniquedSorted().joined(separator: ","),
                "hasCSRF": loginCSRF == nil ? "0" : "1",
                "secTokenSource": context.secTokenSource,
            ])

        try Task.checkCancellation()
        let (data, response) = try await self.transport.data(for: request)
        if let http = response as? HTTPURLResponse {
            QwenCloudUsageFetcher.log.info(
                "Qwen Cloud HTTP response",
                metadata: [
                    "status": "\(http.statusCode)",
                    "contentType": http.value(forHTTPHeaderField: "Content-Type") ?? "unknown",
                    "bodyBytes": "\(data.count)",
                ])
            switch http.statusCode {
            case 200:
                return data
            case _ where http.isQwenLoginRedirect:
                throw QwenCloudUsageError.loginRequired
            case 401, 403:
                throw QwenCloudUsageError.invalidCredentials
            default:
                throw QwenCloudUsageError.apiError("HTTP \(http.statusCode)")
            }
        }
        return data
    }

    private func parameters(api: String, dataParameters: [String: String], anonymousID: String?) throws -> String {
        var cornerstone: [String: Any] = [
            "feTraceId": UUID().uuidString.lowercased(),
            "feURL": self.context.dashboardURL.absoluteString,
            "protocol": "V2",
            "console": "ONE_CONSOLE",
            "productCode": "p_efm",
            "domain": self.context.dashboardURL.host ?? "home.qwencloud.com",
            "consoleSite": "QWENCLOUD",
            "userNickName": "",
            "userPrincipalName": "",
            "xsp_lang": QwenCloudUsageFetcher.language,
        ]
        if let anonymousID {
            cornerstone["X-Anonymous-Id"] = anonymousID
        }
        var apiData = dataParameters as [String: Any]
        apiData["cornerstoneParam"] = cornerstone
        let params: [String: Any] = [
            "Api": api,
            "V": "1.0",
            "Data": apiData,
        ]
        let paramsData = try JSONSerialization.data(withJSONObject: params)
        guard let paramsJSON = String(data: paramsData, encoding: .utf8) else {
            throw QwenCloudUsageError.parseFailed("Could not encode request parameters")
        }
        return paramsJSON
    }

    func fetchOptional(api: String, dataParameters: [String: String] = [:]) async throws -> Data? {
        do {
            return try await self.fetch(api: api, dataParameters: dataParameters)
        } catch {
            try OneConsole.checkCancellation(error)
            QwenCloudUsageFetcher.log.warning(
                "Optional Qwen Cloud token plan metadata fetch failed",
                metadata: ["api": api, "error": error.localizedDescription])
            return nil
        }
    }
}
