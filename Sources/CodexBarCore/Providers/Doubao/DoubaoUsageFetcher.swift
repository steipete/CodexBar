import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct DoubaoUsageSnapshot: Sendable {
    public let remainingRequests: Int
    public let limitRequests: Int
    public let resetTime: Date?
    public let updatedAt: Date
    public let apiKeyValid: Bool
    public let totalTokens: Int?
    public let requestLimitsReliable: Bool
    public let codingPlanUsage: DoubaoCodingPlanUsage?
    public init(
        remainingRequests: Int,
        limitRequests: Int,
        resetTime: Date?,
        updatedAt: Date,
        apiKeyValid: Bool = false,
        totalTokens: Int? = nil,
        requestLimitsReliable: Bool = true,
        codingPlanUsage: DoubaoCodingPlanUsage? = nil)
    {
        self.remainingRequests = remainingRequests
        self.limitRequests = limitRequests
        self.resetTime = resetTime
        self.updatedAt = updatedAt
        self.apiKeyValid = apiKeyValid
        self.totalTokens = totalTokens
        self.requestLimitsReliable = requestLimitsReliable
        self.codingPlanUsage = codingPlanUsage
    }

    public func toUsageSnapshot() -> UsageSnapshot {
        if let codingPlanUsage {
            return codingPlanUsage.toUsageSnapshot(updatedAt: self.updatedAt)
        }

        let primary: RateWindow?
        if self.limitRequests > 0, self.requestLimitsReliable {
            let used = max(0, self.limitRequests - self.remainingRequests)
            primary = RateWindow(
                usedPercent: min(100, Double(used) / Double(self.limitRequests) * 100),
                windowMinutes: nil,
                resetsAt: self.resetTime,
                resetDescription: "\(used)/\(self.limitRequests) requests")
        } else if self.apiKeyValid {
            // Ark can return successful requests without a trustworthy request-limit window.
            // Omitting the window prevents the UI from presenting unknown usage as 100% left.
            primary = nil
        } else {
            primary = RateWindow(
                usedPercent: 0,
                windowMinutes: nil,
                resetsAt: self.resetTime,
                resetDescription: "No usage data")
        }

        return UsageSnapshot(
            primary: primary,
            secondary: nil,
            updatedAt: self.updatedAt,
            identity: .init(providerID: .doubao, accountEmail: nil, accountOrganization: nil, loginMethod: nil))
    }

    fileprivate init(plan: DoubaoCodingPlanUsage, date: Date) {
        self.init(
            remainingRequests: 0,
            limitRequests: 0,
            resetTime: nil,
            updatedAt: plan.updateTime ?? date,
            apiKeyValid: true,
            codingPlanUsage: plan)
    }
}

public struct DoubaoCodingPlanUsage: Sendable, Equatable {
    public struct Quota: Sendable, Equatable {
        public let level: String
        public let percent: Double
        public let resetTime: Date?

        public init(level: String, percent: Double, resetTime: Date?) {
            self.level = level
            self.percent = percent
            self.resetTime = resetTime
        }
    }

    public let status: String?
    public let updateTime: Date?
    public let quotas: [Quota]

    public init(status: String?, updateTime: Date?, quotas: [Quota]) {
        self.status = status
        self.updateTime = updateTime
        self.quotas = quotas
    }

    public func toUsageSnapshot(updatedAt: Date) -> UsageSnapshot {
        let levels = self.quotas.map { $0.level.lowercased() }
        func windows(_ prefix: String) -> (session: RateWindow?, weekly: RateWindow?, monthly: RateWindow?) {
            func window(_ aliases: [String], minutes: Int) -> RateWindow? {
                // Keep the first matching quota in response order, regardless of alias.
                let names = aliases.map { prefix + $0 }
                guard let index = levels.firstIndex(where: names.contains) else { return nil }
                let quota = self.quotas[index]
                return RateWindow(
                    usedPercent: min(100, max(0, quota.percent)),
                    windowMinutes: minutes,
                    resetsAt: quota.resetTime,
                    resetDescription: nil)
            }
            return (
                window(["session", "5-hour", "five_hour", "5h"], minutes: 5 * 60),
                window(["weekly", "week"], minutes: 7 * 24 * 60),
                window(["monthly", "month"], minutes: 30 * 24 * 60))
        }

        let coding = windows("")
        var extra: [NamedRateWindow] = []
        for (prefix, id) in [
            ("agent_", "doubao-agent"),
            ("coding_team_", "doubao-coding-team"),
            ("agent_team_", "doubao-agent-team"),
        ] {
            let plan = windows(prefix)
            if let session = plan.session {
                extra.append(.init(id: "\(id)-session", title: "5-hour", window: session))
            }
            if let weekly = plan.weekly {
                extra.append(.init(id: "\(id)-weekly", title: "Weekly", window: weekly))
            }
            if let monthly = plan.monthly {
                extra.append(.init(id: "\(id)-monthly", title: "Monthly", window: monthly))
            }
        }
        return UsageSnapshot(
            primary: coding.session,
            secondary: coding.weekly,
            tertiary: coding.monthly,
            extraRateWindows: extra.isEmpty ? nil : extra,
            updatedAt: self.updateTime ?? updatedAt,
            identity: .init(providerID: .doubao, accountEmail: nil, accountOrganization: nil, loginMethod: self.status))
    }
}

public enum DoubaoUsageError: LocalizedError, Sendable {
    case missingCredentials
    case networkError(String)
    case apiError(Int, String)
    case parseFailed(String)
    case arkcliNotFound
    case arkcliAuthenticationRequired
    case arkcliTimedOut
    case arkcliOutputTooLarge
    case arkcliFailed(Int32, String)
    case incompletePlanUsage(String)
    case noPlanUsage(String?)

    public var errorDescription: String? {
        switch self {
        case .missingCredentials:
            "Missing Doubao API key (ARK_API_KEY)."
        case let .networkError(message):
            "Doubao network error: \(message)"
        case let .apiError(code, message):
            "Doubao API error (\(code)): \(message)"
        case let .parseFailed(message):
            "Failed to parse Doubao response: \(message)"
        case .arkcliNotFound:
            "arkcli was not found. Install arkcli, run 'arkcli auth login', or configure Doubao API credentials."
        case .arkcliAuthenticationRequired:
            "arkcli is not signed in. Run 'arkcli auth login' and refresh Doubao usage."
        case .arkcliTimedOut:
            "arkcli usage timed out. Check arkcli authentication and try again."
        case .arkcliOutputTooLarge:
            "arkcli returned too much output. Update arkcli and try again."
        case let .arkcliFailed(code, message):
            "arkcli usage failed (\(code)): \(message)"
        case let .incompletePlanUsage(message):
            "arkcli returned incomplete Coding or Agent Plan usage: \(message)"
        case let .noPlanUsage(message):
            if let message, !message.isEmpty {
                "arkcli returned no usable Coding or Agent Plan usage: \(message)"
            } else {
                "arkcli returned no active Coding or Agent Plan usage."
            }
        }
    }
}

public struct DoubaoUsageFetcher: Sendable {
    private static let log = CodexBarLog.logger(LogCategories.provider(.doubao, scope: "usage"))
    private static let apiURL = URL(string: "https://ark.cn-beijing.volces.com/api/coding/v3/chat/completions")!
    private static let codingPlanAPIURL = URL(
        string: "https://open.volcengineapi.com/?Action=GetCodingPlanUsage&Version=2024-01-01")!
    /// Agent Plan usage lives behind a sibling Volcengine Top OpenAPI action (`GetAFPUsage`,
    /// AFP = "Agent Flow Points"), signed with the same AK/SK the Coding Plan path uses.
    /// Accounts can hold Coding Plan and Agent Plan simultaneously, so both actions must be
    /// queried independently.
    private static let agentPlanAPIURL = URL(
        string: "https://open.volcengineapi.com/?Action=GetAFPUsage&Version=2024-01-01")!

    /// Closure that runs `arkcli usage plan` and returns raw stdout.
    public typealias ArkcliRunner = @Sendable () async throws -> Data

    private struct ProbeResult {
        let snapshot: DoubaoUsageSnapshot
        let statusCode: Int

        var hasAmbiguousZeroRemaining: Bool {
            self.statusCode == 200
                && self.snapshot.requestLimitsReliable
                && self.snapshot.limitRequests > 0
                && self.snapshot.remainingRequests == 0
        }
    }

    public static func fetchUsage(
        apiKey: String,
        session transport: any ProviderHTTPTransport = ProviderHTTPClient.shared) async throws -> DoubaoUsageSnapshot
    {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DoubaoUsageError.missingCredentials
        }

        let initial = try await self.probe(apiKey: apiKey, transport: transport)
        guard initial.hasAmbiguousZeroRemaining else { return initial.snapshot }

        do {
            let confirmation = try await self.probe(apiKey: apiKey, transport: transport)
            // This path starts only after a complete HTTP 200 request-limit pair
            // reported zero. An immediate 429 confirms that exhausted state even
            // when Ark omits the headers from the throttle response.
            if confirmation.statusCode == 429, !confirmation.snapshot.requestLimitsReliable {
                return initial.snapshot
            }
            guard confirmation.hasAmbiguousZeroRemaining else {
                return confirmation.snapshot
            }

            Self.log.warning(
                """
                Doubao Ark returned limit=\(confirmation.snapshot.limitRequests) remaining=0 \
                with HTTP 200 twice; treating request-limit headers as unreliable.
                """)
            return DoubaoUsageSnapshot(
                remainingRequests: confirmation.snapshot.remainingRequests,
                limitRequests: confirmation.snapshot.limitRequests,
                resetTime: confirmation.snapshot.resetTime,
                updatedAt: confirmation.snapshot.updatedAt,
                apiKeyValid: confirmation.snapshot.apiKeyValid,
                totalTokens: confirmation.snapshot.totalTokens,
                requestLimitsReliable: false)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw error
            }
            self.log.warning(
                """
                Doubao zero-remaining confirmation failed; preserving the initial exhausted state: \
                \(error.localizedDescription)
                """)
            return initial.snapshot
        }
    }

    public static func fetchCodingPlanUsage(
        credentials: DoubaoCodingPlanCredentials,
        session transport: any ProviderHTTPTransport = ProviderHTTPClient.shared,
        date: Date = Date()) async throws -> DoubaoUsageSnapshot
    {
        guard !credentials.accessKeyID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !credentials.secretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw DoubaoUsageError.missingCredentials
        }

        func signedRequest(_ url: URL) -> URLRequest {
            let body = Data()
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 15
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            DoubaoVolcengineSigner.sign(request: &request, body: body, credentials: credentials, date: date)
            return request
        }

        let response = try await transport.response(for: signedRequest(self.codingPlanAPIURL))
        guard response.statusCode == 200 else {
            let summary = Self.apiErrorSummary(statusCode: response.statusCode, data: response.data)
            Self.log.error("Doubao coding plan API returned \(response.statusCode): \(summary)")
            throw DoubaoUsageError.apiError(response.statusCode, summary)
        }

        let coding = try self.decodeCodingPlanUsage(from: response.data)
        // Keep the required Coding Plan request sequential with the best-effort Agent Plan probe.
        let agent: DoubaoCodingPlanUsage
        do {
            agent = try await self.fetchAgentPlanUsage(signedRequest(self.agentPlanAPIURL), transport: transport)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard !coding.quotas.isEmpty || Self.isAgentPlanAbsence(error) else { throw error }
            Self.log.debug("Doubao agent plan usage unavailable; preserving Coding Plan usage: \(error)")
            return DoubaoUsageSnapshot(plan: coding, date: date)
        }

        guard !agent.quotas.isEmpty else { return DoubaoUsageSnapshot(plan: coding, date: date) }
        guard !coding.quotas.isEmpty else { return DoubaoUsageSnapshot(plan: agent, date: date) }
        let combined = DoubaoCodingPlanUsage(
            status: coding.status,
            updateTime: coding.updateTime ?? agent.updateTime,
            quotas: coding.quotas + agent.quotas)
        return DoubaoUsageSnapshot(plan: combined, date: date)
    }

    private static func isAgentPlanAbsence(_ error: Error) -> Bool {
        guard case let DoubaoUsageError.apiError(statusCode, _) = error else { return false }
        return statusCode == 403 || statusCode == 404
    }

    private static func fetchAgentPlanUsage(
        _ request: URLRequest,
        transport: any ProviderHTTPTransport) async throws -> DoubaoCodingPlanUsage
    {
        let response: ProviderHTTPResponse
        do {
            response = try await transport.response(for: request)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            throw DoubaoUsageError.networkError(error.localizedDescription)
        }
        guard response.statusCode == 200 else {
            let summary = Self.apiErrorSummary(statusCode: response.statusCode, data: response.data)
            let error = DoubaoUsageError.apiError(response.statusCode, summary)
            if self.isAgentPlanAbsence(error) {
                Self.log.debug("Doubao agent plan is unavailable: \(summary)")
            } else {
                Self.log.error("Doubao agent plan API returned \(response.statusCode): \(summary)")
            }
            throw error
        }
        return try self.decodeAgentPlanUsage(from: response.data)
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw DoubaoUsageError.parseFailed(error.localizedDescription)
        }
    }

    static func decodeAgentPlanUsage(from data: Data) throws -> DoubaoCodingPlanUsage {
        let result = try self.decode(PlanResponse<AgentPlanResultPayload>.self, from: data).result
        var quotas: [DoubaoCodingPlanUsage.Quota] = []
        func appendQuota(_ window: AgentPlanWindowPayload?, level: String) {
            guard let window, window.quota > 0 else { return }
            let percent = min(100, max(0, window.used / window.quota * 100))
            quotas.append(DoubaoCodingPlanUsage.Quota(
                level: level,
                percent: percent,
                resetTime: self.date(fromEpochMilliseconds: window.resetTime)))
        }
        // Only the 5-hour/weekly/monthly windows have a renderer slot in `toUsageSnapshot`;
        // the daily window (`AFPDaily`) is intentionally skipped to match the arkcli path.
        appendQuota(result.fiveHour, level: "agent_5h")
        appendQuota(result.weekly, level: "agent_weekly")
        appendQuota(result.monthly, level: "agent_monthly")
        return DoubaoCodingPlanUsage(status: nil, updateTime: nil, quotas: quotas)
    }

    private static func date(fromEpochMilliseconds milliseconds: TimeInterval?) -> Date? {
        guard let milliseconds, milliseconds > 0 else { return nil }
        return Date(timeIntervalSince1970: milliseconds / 1000)
    }

    static func decodeCodingPlanUsage(from data: Data) throws -> DoubaoCodingPlanUsage {
        let usage = try self.decode(PlanResponse<ResultPayload>.self, from: data).result
        // Reclaimed plans omit QuotaUsage and can still have an active Agent Plan.
        let quotas = (usage.quotaUsage ?? []).map { quota in
            DoubaoCodingPlanUsage.Quota(
                level: quota.level,
                percent: quota.percent,
                resetTime: self.date(fromEpoch: quota.resetTimestamp))
        }
        return DoubaoCodingPlanUsage(
            status: usage.status,
            updateTime: self.date(fromEpoch: usage.updateTimestamp),
            quotas: quotas)
    }

    private static func date(fromEpoch timestamp: TimeInterval?) -> Date? {
        guard let timestamp, timestamp > 0 else { return nil }
        return Date(timeIntervalSince1970: timestamp)
    }

    public static func fetchCodingPlanUsage(
        runArkcli: ArkcliRunner? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        date: Date = Date()) async throws -> DoubaoUsageSnapshot
    {
        let stdoutData: Data = if let runArkcli {
            try await runArkcli()
        } else {
            try await Self.runArkcliUsagePlan(environment: environment)
        }

        return try DoubaoUsageSnapshot(plan: self.decodeArkcliUsage(from: stdoutData), date: date)
    }

    static func decodeArkcliUsage(from data: Data) throws -> DoubaoCodingPlanUsage {
        let response = try self.decode(ArkcliUsageResponse.self, from: data)
        var allQuotas: [DoubaoCodingPlanUsage.Quota] = []
        var updateTime: Date?
        let authMethod = response.viewer?.authMethod?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if authMethod?.lowercased() == "none" {
            throw DoubaoUsageError.arkcliAuthenticationRequired
        }
        var firstError: String?
        for item in response.items {
            let product = item.product.lowercased()
            let prefix: String
            switch product {
            case "agent-plan": prefix = "agent_"
            case "coding-plan": prefix = ""
            case "agent-plan-team": prefix = "agent_team_"
            case "coding-plan-team": prefix = "coding_team_"
            default: continue
            }
            if item.subscribed == false {
                if firstError == nil, let error = item.error, !error.isEmpty { firstError = error }
                continue
            }
            guard let periods = item.periods, !periods.isEmpty else {
                let error = item.error?.trimmingCharacters(in: .whitespacesAndNewlines)
                let message = error.flatMap { $0.isEmpty ? nil : Self.compactText($0) }
                    ?? "\(product) has no usage periods"
                throw DoubaoUsageError.incompletePlanUsage(message)
            }
            if let candidate = self.arkcliDate(item.updatedAt) {
                updateTime = max(updateTime ?? candidate, candidate)
            }
            for period in periods {
                allQuotas.append(.init(
                    level: prefix + period.label,
                    percent: period.percent,
                    resetTime: period.resetAt?.date))
            }
        }

        guard !allQuotas.isEmpty else {
            throw DoubaoUsageError.noPlanUsage(firstError.map(Self.compactText))
        }
        return DoubaoCodingPlanUsage(status: authMethod, updateTime: updateTime, quotas: allQuotas)
    }

    static func runArkcliUsagePlan(
        environment: [String: String],
        loginPATH: [String]? = LoginShellPathCache.shared.current) async throws -> Data
    {
        guard let arkcliPath = BinaryLocator.resolveArkcliBinary(env: environment, loginPATH: loginPATH) else {
            throw DoubaoUsageError.arkcliNotFound
        }

        var commandEnvironment = environment
        commandEnvironment["ARKCLI_NO_UPDATE_NOTIFIER"] = "1"
        commandEnvironment["PATH"] = PathBuilder.effectivePATH(
            purposes: [.tty, .nodeTooling],
            env: environment,
            loginPATH: loginPATH)

        let maxBytes = 256 * 1024
        do {
            let result = try await SubprocessRunner.run(
                binary: arkcliPath,
                arguments: ["usage", "plan", "--format", "json"],
                environment: commandEnvironment,
                timeout: 15,
                maxOutputBytes: maxBytes,
                label: "doubao arkcli usage plan")
            // Lossy decoding can expand invalid UTF-8 beyond the subprocess byte cap.
            guard result.stdout.utf8.count <= maxBytes else { throw DoubaoUsageError.arkcliOutputTooLarge }
            return Data(result.stdout.utf8)
        } catch SubprocessRunnerError.timedOut {
            throw DoubaoUsageError.arkcliTimedOut
        } catch SubprocessRunnerError.outputTooLarge {
            throw DoubaoUsageError.arkcliOutputTooLarge
        } catch let SubprocessRunnerError.nonZeroExit(code, stderr) {
            let json = try? JSONSerialization.jsonObject(with: Data(stderr.utf8)) as? [String: Any]
            let fullMessage = json.flatMap(Self.errorMessage) ?? stderr
            if Self.isArkcliAuthenticationError(fullMessage) {
                throw DoubaoUsageError.arkcliAuthenticationRequired
            }
            let message = Self.compactText(fullMessage)
            throw DoubaoUsageError.arkcliFailed(code, message.isEmpty ? "unknown error" : message)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as DoubaoUsageError {
            throw error
        } catch {
            throw DoubaoUsageError.networkError("Failed to launch arkcli: \(error.localizedDescription)")
        }
    }

    private static func isArkcliAuthenticationError(_ message: String) -> Bool {
        let normalized = message.lowercased()
        return [
            "not logged in",
            "not authenticated",
            "authentication required",
            "login required",
            "please login",
            "please log in",
            "arkcli auth login",
            "credentialinvalid",
            "requires volcengine ark sso sts",
        ].contains(where: normalized.contains)
    }

    private static func arkcliDate(_ value: TimeInterval?) -> Date? {
        guard let value, value > 0 else { return nil }
        // arkcli reports both epoch seconds and milliseconds across versions.
        return Date(timeIntervalSince1970: value >= 1e11 ? value / 1000 : value)
    }

    private static func probe(
        apiKey: String,
        transport: any ProviderHTTPTransport) async throws -> ProbeResult
    {
        var request = URLRequest(url: self.apiURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let body: [String: Any] = [
            // The alias follows the account's configured model as individual IDs retire.
            "model": "ark-code-latest",
            "max_tokens": 1,
            "messages": [["role": "user", "content": "hi"]],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let response = try await transport.response(for: request)
        let data = response.data

        // Accept both 200 (success) and 429 (rate limited) – both carry rate limit headers.
        guard response.statusCode == 200 || response.statusCode == 429 else {
            let summary = Self.apiErrorSummary(statusCode: response.statusCode, data: data)
            Self.log.error("Doubao API returned \(response.statusCode): \(summary)")
            throw DoubaoUsageError.apiError(response.statusCode, summary)
        }

        let headers = response.response.allHeaderFields
        let remaining = Self.intHeader(headers, "x-ratelimit-remaining-requests")
        let limit = Self.intHeader(headers, "x-ratelimit-limit-requests")
        let updatedAt = Date()
        let resetTime = Self.stringHeader(headers, "x-ratelimit-reset-requests").flatMap {
            Self.parseResetTime($0, now: updatedAt)
        }

        var totalTokens: Int?
        if remaining == nil, limit == nil,
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let usage = json["usage"] as? [String: Any]
        {
            totalTokens = usage["total_tokens"] as? Int
        }

        // A bare 429 validates the key but may describe another throttle.
        let requestLimitsReliable = limit != nil && (response.statusCode == 429 || remaining != nil)

        let snapshot = DoubaoUsageSnapshot(
            remainingRequests: remaining ?? 0,
            limitRequests: limit ?? 0,
            resetTime: resetTime,
            updatedAt: updatedAt,
            apiKeyValid: true,
            totalTokens: totalTokens,
            requestLimitsReliable: requestLimitsReliable)

        Self.log.debug(
            """
            Doubao usage parsed remaining=\(snapshot.remainingRequests) \
            limit=\(snapshot.limitRequests) valid=\(snapshot.apiKeyValid)
            """)

        return ProbeResult(snapshot: snapshot, statusCode: response.statusCode)
    }

    private static func stringHeader(_ headers: [AnyHashable: Any], _ name: String) -> String? {
        if let value = headers[name] as? String {
            return value
        }
        for (key, val) in headers {
            if let keyStr = key as? String,
               keyStr.caseInsensitiveCompare(name) == .orderedSame,
               let valStr = val as? String
            {
                return valStr
            }
        }
        return nil
    }

    private static func intHeader(_ headers: [AnyHashable: Any], _ name: String) -> Int? {
        if let value = headers[name] as? String, let int = Int(value) {
            return int
        }
        for (key, val) in headers {
            if let keyStr = key as? String,
               keyStr.lowercased() == name,
               let valStr = val as? String,
               let int = Int(valStr)
            {
                return int
            }
        }
        return nil
    }

    private static func parseResetTime(_ value: String, now: Date) -> Date? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return nil
        }

        if let date = ISO8601DateParser.parse(trimmed) {
            return date
        }

        var seconds: TimeInterval = 0
        let pattern = /(\d+(?:\.\d+)?)(ms|[dhms])/
        for match in trimmed.lowercased().matches(of: pattern) {
            guard let num = Double(match.1) else { continue }
            switch match.2 {
            case "d": seconds += num * 86400
            case "h": seconds += num * 3600
            case "m": seconds += num * 60
            case "s": seconds += num
            case "ms": seconds += num / 1000
            default: break
            }
        }
        if seconds > 0 {
            return now.addingTimeInterval(seconds)
        }

        return TimeInterval(trimmed).map(now.addingTimeInterval)
    }

    private static func apiErrorSummary(statusCode: Int, data: Data) -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data),
              let json = root as? [String: Any]
        else {
            if let text = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !text.isEmpty
            {
                return self.compactText(text)
            }
            return "Unexpected response body (\(data.count) bytes)."
        }

        // Volcengine Top OpenAPI error shape: { "ResponseMetadata": { "Error": { "Code": ..., "Message": ... } } }
        if let metadata = json["ResponseMetadata"] as? [String: Any],
           let volcError = metadata["Error"] as? [String: Any]
        {
            let parts = ["Code", "Message"].compactMap { key in
                (volcError[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { !$0.isEmpty }
            if !parts.isEmpty { return self.compactText(parts.joined(separator: ": ")) }
        }

        return self.errorMessage(json).map(self.compactText) ?? "HTTP \(statusCode) (\(data.count) bytes)."
    }

    private static func errorMessage(_ json: [String: Any]) -> String? {
        let error = json["error"] as? [String: Any]
        for case let message as String in [error?["message"], json["message"]] {
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    private static func compactText(_ text: String) -> String {
        let collapsed = text
            .components(separatedBy: .newlines)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return collapsed.count <= 200 ? collapsed : "\(collapsed.prefix(200))..."
    }

    // MARK: - arkcli JSON response

    private struct ArkcliUsageResponse: Decodable {
        let viewer: ArkcliViewer?
        let items: [ArkcliUsageItem]
    }

    private struct ArkcliViewer: Decodable {
        let authMethod: String?

        enum CodingKeys: String, CodingKey {
            case authMethod = "auth_method"
        }
    }

    private struct ArkcliUsageItem: Decodable {
        let product: String
        let subscribed: Bool?
        let periods: [ArkcliPeriod]?
        let updatedAt: TimeInterval?
        let error: String?

        enum CodingKeys: String, CodingKey {
            case product
            case subscribed
            case periods
            case updatedAt = "updated_at"
            case error
        }
    }

    private struct ArkcliPeriod: Decodable {
        let label: String
        let percent: Double
        let resetAt: ArkcliResetAt?

        enum CodingKeys: String, CodingKey {
            case label
            case percent
            case resetAt = "reset_at"
        }
    }

    private enum ArkcliResetAt: Decodable {
        case string(String)
        case number(TimeInterval)

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(TimeInterval.self) {
                self = .number(number)
            } else {
                self = try .string(container.decode(String.self))
            }
        }

        var date: Date? {
            switch self {
            case let .string(value):
                ISO8601DateParser.parse(value.trimmingCharacters(in: .whitespacesAndNewlines))
            case let .number(value):
                DoubaoUsageFetcher.arkcliDate(value)
            }
        }
    }

    // MARK: - Volcengine signed API response

    private struct PlanResponse<Payload: Decodable>: Decodable {
        let result: Payload

        private enum CodingKeys: String, CodingKey {
            case result = "Result"
        }
    }

    private struct ResultPayload: Decodable {
        let status: String?
        let updateTimestamp: TimeInterval?
        let quotaUsage: [QuotaPayload]?

        private enum CodingKeys: String, CodingKey {
            case status = "Status"
            case updateTimestamp = "UpdateTimestamp"
            case quotaUsage = "QuotaUsage"
        }
    }

    private struct QuotaPayload: Decodable {
        let level: String
        let percent: Double
        let resetTimestamp: TimeInterval?

        private enum CodingKeys: String, CodingKey {
            case level = "Level"
            case percent = "Percent"
            case resetTimestamp = "ResetTimestamp"
        }
    }

    // MARK: - Agent Plan (GetAFPUsage) signed API response

    private struct AgentPlanResultPayload: Decodable {
        let fiveHour: AgentPlanWindowPayload?
        let weekly: AgentPlanWindowPayload?
        let monthly: AgentPlanWindowPayload?

        private enum CodingKeys: String, CodingKey {
            case fiveHour = "AFPFiveHour"
            case weekly = "AFPWeekly"
            case monthly = "AFPMonthly"
        }
    }

    private struct AgentPlanWindowPayload: Decodable {
        let quota: Double
        let used: Double
        let resetTime: TimeInterval?

        private enum CodingKeys: String, CodingKey {
            case quota = "Quota"
            case used = "Used"
            case resetTime = "ResetTime"
        }
    }
}
