import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum AntigravityRemoteFetchError: LocalizedError, Sendable, Equatable {
    case notLoggedIn
    case reauthenticationRequired
    case permissionDenied(String)
    case apiError(String)
    case parseFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notLoggedIn:
            "Antigravity Google auth not found. Use Antigravity login to authenticate."
        case .reauthenticationRequired:
            "This Antigravity account was signed in with an OAuth client that cannot read its quota. "
                + "Sign in to it again."
        case let .permissionDenied(message):
            "Antigravity remote API permission denied: \(message)"
        case let .apiError(message):
            "Antigravity remote API error: \(message)"
        case let .parseFailed(message):
            "Could not parse Antigravity remote usage: \(message)"
        }
    }
}

public struct AntigravityRemoteUsageFetcher: Sendable {
    public var timeout: TimeInterval = 10.0
    public var homeDirectory: String
    @ProcessEnvironment public var environment: [String: String]
    public var dataLoader: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    public var oauthClientResolver: @Sendable () -> AntigravityOAuthClient?
    public var credentialsUpdateHandler: @Sendable (AntigravityOAuthCredentials) async throws -> Void

    private static let log = CodexBarLog.logger(LogCategories.provider(.antigravity))
    private static let baseURL = "https://cloudcode-pa.googleapis.com"
    private static let loadCodeAssistEndpoint = "\(baseURL)/v1internal:loadCodeAssist"
    private static let onboardUserEndpoint = "\(baseURL)/v1internal:onboardUser"
    private static let refreshSafetyWindow: TimeInterval = 60
    private static let clientMetadata = [
        "ideType": "ANTIGRAVITY",
        "platform": "PLATFORM_UNSPECIFIED",
        "pluginType": "GEMINI",
    ]

    /// Cloud Code requires the Hub client family for quota access; pin a shared compatibility identity.
    private static let userAgent: String = {
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "amd64"
        #endif
        #if os(Linux)
        let platform = "linux"
        #else
        let platform = "darwin"
        #endif
        return "antigravity/hub/2.9.1 \(platform)/\(architecture)"
    }()

    private struct FetchContext {
        let timeout: TimeInterval
        let store: AntigravityOAuthCredentialsStore?
        let dataLoader: @Sendable (URLRequest) async throws -> (Data, URLResponse)
        let oauthClientResolver: @Sendable () -> AntigravityOAuthClient?
        let credentialsUpdateHandler: @Sendable (AntigravityOAuthCredentials) async throws -> Void

        func persistCredentials(_ credentials: AntigravityOAuthCredentials) async throws {
            if let store {
                try store.save(credentials)
            } else {
                try await self.credentialsUpdateHandler(credentials)
            }
        }
    }

    public init(
        timeout: TimeInterval = 10.0,
        homeDirectory: String = NSHomeDirectory(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        dataLoader: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = { request in
            try await ProviderHTTPClient.shared.data(for: request)
        },
        oauthClientResolver: @escaping @Sendable () -> AntigravityOAuthClient? = {
            AntigravityOAuthConfig.resolvedClient()
        },
        credentialsUpdateHandler: @escaping @Sendable (AntigravityOAuthCredentials) async throws -> Void = { _ in })
    {
        self.timeout = timeout
        self.homeDirectory = homeDirectory
        self.environment = environment
        self.dataLoader = dataLoader
        self.oauthClientResolver = oauthClientResolver
        self.credentialsUpdateHandler = credentialsUpdateHandler
    }

    public func fetch() async throws -> AntigravityStatusSnapshot {
        let source = try Self.resolveCredentialSource(homeDirectory: self.homeDirectory, environment: self.environment)
        guard let initialCredentials = source.credentials else {
            throw AntigravityRemoteFetchError.notLoggedIn
        }
        let store = source.store
        guard let storedAccessToken = initialCredentials.accessToken?.trimmedNonEmpty else {
            throw AntigravityRemoteFetchError.notLoggedIn
        }

        var credentials = initialCredentials
        var accessToken = storedAccessToken
        let context = FetchContext(
            timeout: self.timeout,
            store: store,
            dataLoader: self.dataLoader,
            oauthClientResolver: self.oauthClientResolver,
            credentialsUpdateHandler: self.credentialsUpdateHandler)
        if let expiryDate = credentials.expiryDate, expiryDate.timeIntervalSinceNow <= Self.refreshSafetyWindow {
            guard let refreshToken = credentials.refreshToken?.trimmedNonEmpty else {
                throw AntigravityRemoteFetchError.notLoggedIn
            }
            let refreshed = try await Self.refreshAccessToken(
                credentials: credentials,
                refreshToken: refreshToken,
                context: context)
            accessToken = refreshed.accessToken
            credentials = refreshed.credentials
            if let store {
                credentials = try store.load() ?? credentials
            }
            credentials.accessToken = credentials.accessToken?.trimmedNonEmpty ?? accessToken
        }

        let claims = Self.extractClaims(from: credentials)
        let codeAssist = try await Self.loadCodeAssist(
            accessToken: accessToken,
            timeout: self.timeout,
            dataLoader: self.dataLoader)
        if credentials.projectID?.trimmedNonEmpty == nil, codeAssist.rejectsClientForConsumerTier {
            // Quota endpoints would answer with a placeholder summary that reports every bucket at 100%.
            throw AntigravityRemoteFetchError.reauthenticationRequired
        }
        let projectId = try await Self.resolveProjectID(
            accessToken: accessToken,
            storedProjectID: credentials.projectID?.trimmedNonEmpty,
            initialResponse: codeAssist,
            context: context)
        if let projectId, credentials.projectID?.trimmedNonEmpty != projectId {
            credentials.projectID = projectId
            do {
                try await context.persistCredentials(credentials)
            } catch {
                Self.log.warning("Could not persist Antigravity project ID: \(error.localizedDescription)")
            }
        }
        let bearer = try await Self.verifyBearerIdentity(
            accessToken: accessToken,
            claims: claims,
            timeout: min(self.timeout, 2),
            dataLoader: self.dataLoader)
        let plan = Self.resolvePlan(response: codeAssist, claims: claims)
        let accountID = bearer.verifiedOwner
        let effectiveEmail = bearer.accountEmail
        do {
            let response: AntigravityQuotaSummaryResponse = try await Self.fetchQuotaResponse(
                endpoint: "https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary",
                accessToken: accessToken,
                projectId: projectId,
                timeout: min(self.timeout, 2),
                dataLoader: self.dataLoader)
            try Task.checkCancellation()
            let summary = try response.snapshot(
                accountEmail: effectiveEmail,
                accountPlan: plan,
                accountID: accountID,
                source: .remote)
            if summary.hasKnownQuotaSummary {
                if plan?.lowercased() == "free",
                   try summary.toUsageSnapshot().extraRateWindows?.contains(where: {
                       $0.usageKnown && $0.window.windowMinutes == 300
                   }) == true
                {
                    return try response.snapshot(
                        accountEmail: effectiveEmail,
                        accountID: accountID,
                        source: .remote)
                }
                return summary
            }
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled ||
                (error as? AntigravityRemoteFetchError) == .notLoggedIn
            {
                throw error
            }
            try Task.checkCancellation()
        }
        let models = try await Self.fetchModelQuotas(
            accessToken: accessToken,
            projectId: projectId,
            timeout: self.timeout,
            dataLoader: self.dataLoader)

        return AntigravityStatusSnapshot(
            modelQuotas: models,
            accountEmail: effectiveEmail,
            accountPlan: plan,
            accountID: accountID,
            source: .remote)
    }

    private static func loadCodeAssist(
        accessToken: String,
        timeout: TimeInterval,
        dataLoader: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) async throws
        -> CodeAssistResponse
    {
        try await self.sendRequest(
            endpoint: self.loadCodeAssistEndpoint,
            accessToken: accessToken,
            body: ["metadata": self.clientMetadata],
            timeout: timeout,
            dataLoader: dataLoader)
    }

    private static func fetchQuotaResponse<Response: Decodable>(
        endpoint: String,
        accessToken: String,
        projectId: String?,
        timeout: TimeInterval,
        dataLoader: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) async throws
        -> Response
    {
        let body: [String: Any] = (projectId?.trimmedNonEmpty).map { ["project": $0] } ?? [:]
        return try await Self.sendRequest(
            endpoint: endpoint,
            accessToken: accessToken,
            body: body,
            timeout: timeout,
            dataLoader: dataLoader)
    }

    private static func fetchModelQuotas(
        accessToken: String,
        projectId: String?,
        timeout: TimeInterval,
        dataLoader: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) async throws
        -> [AntigravityModelQuota]
    {
        do {
            let response: FetchAvailableModelsResponse = try await Self.fetchQuotaResponse(
                endpoint: "\(Self.baseURL)/v1internal:fetchAvailableModels",
                accessToken: accessToken,
                projectId: projectId,
                timeout: timeout,
                dataLoader: dataLoader)
            let modelQuotas = try Self.parseModelQuotas(response)
            if Self.shouldVerifyFullRemoteQuotas(modelQuotas) {
                let quotaBuckets = try await Self.fetchQuotaBucketsIfPermitted(
                    accessToken: accessToken,
                    projectId: projectId,
                    timeout: timeout,
                    dataLoader: dataLoader)
                guard let quotaBuckets, quotaBuckets.contains(where: { $0.remainingFraction != nil }) else {
                    return []
                }
                return Self.mergeVerifiedQuotas(modelQuotas: modelQuotas, verifiedQuotas: quotaBuckets)
            }
            return modelQuotas
        } catch let error as AntigravityRemoteFetchError {
            guard case .permissionDenied = error else {
                throw error
            }
            Self.log.info("Falling back to retrieveUserQuota for Antigravity remote usage")
            return try await Self.fetchQuotaBucketsIfPermitted(
                accessToken: accessToken,
                projectId: projectId,
                timeout: timeout,
                dataLoader: dataLoader) ?? []
        }
    }

    private static func mergeVerifiedQuotas(
        modelQuotas: [AntigravityModelQuota],
        verifiedQuotas: [AntigravityModelQuota]) -> [AntigravityModelQuota]
    {
        var verifiedByModelID = Dictionary(
            uniqueKeysWithValues: verifiedQuotas.map { (Self.quotaKey($0), $0) })
        var merged = modelQuotas.compactMap { modelQuota -> AntigravityModelQuota? in
            guard let verifiedQuota = verifiedByModelID.removeValue(forKey: Self.quotaKey(modelQuota)) else {
                return nil
            }
            let resetTime = verifiedQuota.resetTime ?? modelQuota.resetTime
            return AntigravityModelQuota(
                label: modelQuota.label,
                modelId: modelQuota.modelId,
                remainingFraction: verifiedQuota.remainingFraction ?? modelQuota.remainingFraction,
                resetTime: resetTime,
                resetDescription: resetTime.map { UsageFormatter.resetDescription(from: $0) })
        }
        let unmatchedVerifiedQuotas = verifiedByModelID.values
            .filter { $0.remainingFraction != nil }
            .sorted { lhs, rhs in
                lhs.modelId.localizedCaseInsensitiveCompare(rhs.modelId) == .orderedAscending
            }
        merged.append(contentsOf: unmatchedVerifiedQuotas)
        return merged
    }

    private static func quotaKey(_ quota: AntigravityModelQuota) -> String {
        quota.modelId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func shouldVerifyFullRemoteQuotas(_ quotas: [AntigravityModelQuota]) -> Bool {
        !quotas.isEmpty && quotas.allSatisfy { ($0.remainingFraction ?? 0) >= 0.999 }
    }

    private static func fetchQuotaBucketsIfPermitted(
        accessToken: String,
        projectId: String?,
        timeout: TimeInterval,
        dataLoader: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) async throws
        -> [AntigravityModelQuota]?
    {
        do {
            let response: RetrieveUserQuotaResponse = try await Self.fetchQuotaResponse(
                endpoint: "\(Self.baseURL)/v1internal:retrieveUserQuota",
                accessToken: accessToken,
                projectId: projectId,
                timeout: timeout,
                dataLoader: dataLoader)
            return try Self.parseQuotaBuckets(response)
        } catch let quotaError as AntigravityRemoteFetchError {
            guard case .permissionDenied = quotaError else {
                throw quotaError
            }
            Self.log.info("Antigravity remote quota endpoint is not permitted for this account")
            return nil
        }
    }

    private static func resolveProjectID(
        accessToken: String,
        storedProjectID: String?,
        initialResponse: CodeAssistResponse,
        context: FetchContext) async throws
        -> String?
    {
        if let projectID = storedProjectID ?? initialResponse.projectID {
            return projectID
        }

        guard let tierID = Self.pickOnboardTier(from: initialResponse) else {
            return nil
        }

        let onboardBody: [String: Any] = [
            "tierId": tierID,
            "metadata": Self.clientMetadata,
        ]

        do {
            let onboardResponse: OnboardResponse = try await Self.sendRequest(
                endpoint: Self.onboardUserEndpoint,
                accessToken: accessToken,
                body: onboardBody,
                timeout: context.timeout,
                dataLoader: context.dataLoader)
            if let projectID = onboardResponse.projectID {
                return projectID
            }
        } catch {
            Self.log.warning("Antigravity onboarding request failed", metadata: [
                "error": "\(error.localizedDescription)",
            ])
        }

        for _ in 0..<5 {
            try? await Task.sleep(for: .milliseconds(2000))
            let refreshed = try await Self.loadCodeAssist(
                accessToken: accessToken,
                timeout: context.timeout,
                dataLoader: context.dataLoader)
            if let projectID = refreshed.projectID {
                return projectID
            }
        }

        return nil
    }

    private static func sendRequest<Response: Decodable>(
        endpoint: String,
        accessToken: String,
        body: [String: Any],
        timeout: TimeInterval,
        dataLoader: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) async throws
        -> Response
    {
        guard let url = URL(string: endpoint) else {
            throw AntigravityRemoteFetchError.apiError("Invalid endpoint URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let httpResponse = try await ProviderHTTPTransportHandler(dataLoader).response(for: request)

        switch httpResponse.statusCode {
        case 200:
            break
        case 401:
            throw AntigravityRemoteFetchError.notLoggedIn
        case 403:
            let message = String(data: httpResponse.data, encoding: .utf8)?.trimmedNonEmpty ?? "HTTP 403"
            throw AntigravityRemoteFetchError.permissionDenied(message)
        default:
            let message = String(data: httpResponse.data, encoding: .utf8)?.trimmedNonEmpty
                ?? "HTTP \(httpResponse.statusCode)"
            throw AntigravityRemoteFetchError.apiError("HTTP \(httpResponse.statusCode): \(message)")
        }

        do {
            return try JSONDecoder().decode(Response.self, from: httpResponse.data)
        } catch {
            throw AntigravityRemoteFetchError.parseFailed(error.localizedDescription)
        }
    }

    private static func parseModelQuotas(_ response: FetchAvailableModelsResponse) throws -> [AntigravityModelQuota] {
        let models = response.models ?? [:]
        return models.compactMap { modelID, model in
            guard let quotaInfo = model.quotaInfo else { return nil }
            let resetTime = ISO8601DateParser.parse(quotaInfo.resetTime)
            let label = model.displayName?.trimmedNonEmpty
                ?? model.label?.trimmedNonEmpty
                ?? modelID
            return AntigravityModelQuota(
                label: label,
                modelId: modelID,
                remainingFraction: quotaInfo.remainingFraction,
                resetTime: resetTime,
                resetDescription: resetTime.map { UsageFormatter.resetDescription(from: $0) })
        }
    }

    private static func parseQuotaBuckets(_ response: RetrieveUserQuotaResponse) throws -> [AntigravityModelQuota] {
        guard let buckets = response.buckets else {
            throw AntigravityRemoteFetchError.parseFailed("No quota buckets in response")
        }

        var modelQuotaMap: [String: (fraction: Double?, resetTime: String?)] = [:]
        for bucket in buckets {
            guard let modelID = bucket.modelId?.trimmedNonEmpty else { continue }
            let next = (bucket.remainingFraction, bucket.resetTime)
            if let existing = modelQuotaMap[modelID],
               (existing.fraction ?? .greatestFiniteMagnitude) <= (next.0 ?? .greatestFiniteMagnitude)
            {
                continue
            }
            modelQuotaMap[modelID] = next
        }

        return modelQuotaMap.sorted { $0.key < $1.key }.map { modelID, info in
            let resetTime = ISO8601DateParser.parse(info.resetTime)
            return AntigravityModelQuota(
                label: modelID,
                modelId: modelID,
                remainingFraction: info.fraction,
                resetTime: resetTime,
                resetDescription: resetTime.map { UsageFormatter.resetDescription(from: $0) })
        }
    }

    private static func resolvePlan(response: CodeAssistResponse, claims: TokenClaims) -> String? {
        if let tier = response.paidTier,
           tier.name?.trimmedNonEmpty != nil || tier.id?.trimmedNonEmpty != nil
        {
            return tier.name?.trimmedNonEmpty ?? "Paid"
        }
        if let planType = response.planInfo?.planType?.trimmedNonEmpty {
            return planType
        }

        switch response.currentTier?.id?.trimmedNonEmpty {
        case "standard-tier":
            return "Paid"
        case "free-tier":
            return claims.hostedDomain == nil ? "Free" : "Workspace"
        case "legacy-tier":
            return "Legacy"
        default:
            return response.currentTier?.name?.trimmedNonEmpty
        }
    }

    private static func pickOnboardTier(from response: CodeAssistResponse) -> String? {
        response.allowedTiers?
            .first(where: { $0.isDefault == true && $0.id?.trimmedNonEmpty != nil })?.id?.trimmedNonEmpty
            ?? response.allowedTiers?.first(where: { $0.id?.trimmedNonEmpty != nil })?.id?.trimmedNonEmpty
            ?? response.paidTier?.id?.trimmedNonEmpty
            ?? response.currentTier?.id?.trimmedNonEmpty
    }

    private static func resolveCredentialSource(
        homeDirectory: String,
        environment: [String: String]) throws -> (
        credentials: AntigravityOAuthCredentials?,
        store: AntigravityOAuthCredentialsStore?)
    {
        let homeURL = URL(fileURLWithPath: homeDirectory, isDirectory: true)
        let primaryStore = AntigravityOAuthCredentialsStore(
            fileURL: AntigravityOAuthCredentialsStore.defaultURL(home: homeURL))
        if let tokenValue = environment[AntigravityOAuthCredentialsStore.environmentCredentialsKey] {
            guard let credentials = AntigravityOAuthCredentialsStore.credentials(fromTokenAccountValue: tokenValue)
            else {
                throw AntigravityRemoteFetchError.parseFailed("Could not decode selected account credentials.")
            }
            return (credentials, nil)
        }
        return try (primaryStore.load(), primaryStore)
    }

    private struct RefreshResult {
        let accessToken: String
        let credentials: AntigravityOAuthCredentials
    }

    private static func refreshAccessToken(
        credentials: AntigravityOAuthCredentials,
        refreshToken: String,
        context: FetchContext) async throws
        -> RefreshResult
    {
        let oauthClient = try Self.refreshOAuthClient(
            from: credentials,
            oauthClientResolver: context.oauthClientResolver)

        var request = URLRequest(url: AntigravityOAuthConfig.tokenURL)
        request.httpMethod = "POST"
        request.timeoutInterval = context.timeout
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = FormURLEncoding.body([
            "client_id": oauthClient.clientID,
            "client_secret": oauthClient.clientSecret,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token",
        ])

        let httpResponse = try await ProviderHTTPTransportHandler(context.dataLoader).response(for: request)
        guard httpResponse.statusCode == 200 else {
            throw AntigravityRemoteFetchError.notLoggedIn
        }
        guard let json = try JSONSerialization.jsonObject(with: httpResponse.data) as? [String: Any],
              let accessToken = json["access_token"] as? String
        else {
            throw AntigravityRemoteFetchError.parseFailed("Could not parse refresh response")
        }

        let updatedCredentials = Self.updatedCredentials(credentials, refreshResponse: json)
        try await context.persistCredentials(updatedCredentials)
        return RefreshResult(accessToken: accessToken, credentials: updatedCredentials)
    }

    private static func refreshOAuthClient(
        from credentials: AntigravityOAuthCredentials,
        oauthClientResolver: @escaping @Sendable () -> AntigravityOAuthClient?) throws
        -> AntigravityOAuthClient
    {
        if let clientID = credentials.clientID?.trimmedNonEmpty,
           let clientSecret = credentials.clientSecret?.trimmedNonEmpty
        {
            return AntigravityOAuthClient(clientID: clientID, clientSecret: clientSecret)
        }

        guard let client = oauthClientResolver() else {
            throw AntigravityRemoteFetchError.apiError(AntigravityOAuthConfig.missingCredentialsMessage)
        }
        return client
    }

    private static func updatedCredentials(
        _ credentials: AntigravityOAuthCredentials,
        refreshResponse: [String: Any]) -> AntigravityOAuthCredentials
    {
        var credentials = credentials
        if let accessToken = refreshResponse["access_token"] as? String {
            credentials.accessToken = accessToken
        }
        if let expiresIn = refreshResponse["expires_in"] as? Double {
            credentials.expiryDateMilliseconds = (Date().timeIntervalSince1970 + expiresIn) * 1000
        }
        if let idToken = refreshResponse["id_token"] as? String {
            credentials.idToken = idToken
        }
        return credentials
    }

    private struct BearerIdentityResult {
        let accountEmail: String?
        let verifiedOwner: String?
    }

    private static func verifyBearerIdentity(
        accessToken: String,
        claims: TokenClaims,
        timeout: TimeInterval,
        dataLoader: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) async throws
        -> BearerIdentityResult
    {
        var request = URLRequest(url: AntigravityOAuthConfig.userInfoURL)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = timeout
        let data: Data
        let response: URLResponse
        do {
            try Task.checkCancellation()
            (data, response) = try await dataLoader(request)
            try Task.checkCancellation()
        } catch {
            try Task.checkCancellation()
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw error
            }
            // Fail closed on verified widget ownership; preserve stored email only when transport fails.
            return BearerIdentityResult(accountEmail: claims.email, verifiedOwner: nil)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            return BearerIdentityResult(accountEmail: claims.email, verifiedOwner: nil)
        }
        if httpResponse.statusCode == 401 || httpResponse.statusCode == 403 {
            return BearerIdentityResult(accountEmail: nil, verifiedOwner: nil)
        }
        guard httpResponse.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return BearerIdentityResult(accountEmail: claims.email, verifiedOwner: nil)
        }

        let unverified = AntigravityOAuthCredentials.isEmailVerifiedFalse(json["verified_email"])
            || AntigravityOAuthCredentials.isEmailVerifiedFalse(json["email_verified"])
        let bearerEmail = unverified ? nil : (json["email"] as? String)?.trimmedNonEmpty
        let bearerSubject = ((json["sub"] as? String) ?? (json["id"] as? String))?.trimmedNonEmpty
        let emailConflict = claims.email != nil && bearerEmail != nil
            && claims.email!.caseInsensitiveCompare(bearerEmail!) != .orderedSame
        let subjectConflict = claims.subject != nil && bearerSubject != nil && claims.subject != bearerSubject
        if emailConflict || subjectConflict {
            Self.log.warning("Antigravity OAuth bearer identity conflicts with saved credential claims")
            return BearerIdentityResult(accountEmail: nil, verifiedOwner: nil)
        }
        if unverified {
            return BearerIdentityResult(accountEmail: nil, verifiedOwner: nil)
        }
        if let bearerEmail {
            let owner = AntigravityVerifiedAccountOwner.ownerID(
                subject: claims.subject ?? bearerSubject,
                email: bearerEmail)
            return BearerIdentityResult(accountEmail: claims.email, verifiedOwner: owner)
        }
        if let bearerSubject {
            let owner = AntigravityVerifiedAccountOwner.ownerID(subject: bearerSubject, email: nil)
            return BearerIdentityResult(accountEmail: claims.email, verifiedOwner: owner)
        }
        return BearerIdentityResult(accountEmail: claims.email, verifiedOwner: nil)
    }

    private struct TokenClaims {
        let subject: String?
        let email: String?
        let hostedDomain: String?
    }

    private static func extractClaims(from credentials: AntigravityOAuthCredentials) -> TokenClaims {
        let claims = AntigravityOAuthCredentials.claims(fromIDToken: credentials.idToken)
        let emailVerifiedExplicitlyFalse = AntigravityOAuthCredentials.isEmailVerifiedFalse(claims?["email_verified"])
        let idTokenEmail = AntigravityOAuthCredentials.email(fromIDToken: credentials.idToken)
        let email = emailVerifiedExplicitlyFalse ? nil : (idTokenEmail ?? credentials.email?.trimmedNonEmpty)
        return TokenClaims(
            subject: (claims?["sub"] as? String)?.trimmedNonEmpty,
            email: email,
            hostedDomain: (claims?["hd"] as? String)?.trimmedNonEmpty)
    }
}

private struct ProjectReference: Decodable {
    let value: String?

    init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        if let stringValue = try? single.decode(String.self) {
            self.value = stringValue
            return
        }

        let keyed = try decoder.container(keyedBy: CodingKeys.self)
        self.value = try keyed.decodeIfPresent(String.self, forKey: .id)
            ?? keyed.decodeIfPresent(String.self, forKey: .projectID)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case projectID = "projectId"
    }
}

private struct CodeAssistResponse: Decodable {
    let planInfo: CodeAssistPlanInfo?
    let currentTier: TierInfo?
    let paidTier: TierInfo?
    let allowedTiers: [AllowedTier]?
    let ineligibleTiers: [IneligibleTier]?
    let cloudaicompanionProject: ProjectReference?

    var projectID: String? {
        self.cloudaicompanionProject?.value?.trimmedNonEmpty
    }

    /// Consumer accounts are unonboarded when the token's OAuth client is not the consumer sign-in client.
    var rejectsClientForConsumerTier: Bool {
        self.currentTier == nil && self.projectID == nil && self.ineligibleTiers?.contains {
            $0.reasonCode == "GOOGLE_TOS_NOT_SUPPORTED_BY_CLIENT"
        } == true
    }
}

private struct CodeAssistPlanInfo: Decodable {
    let planType: String?
}

private struct TierInfo: Decodable {
    let id: String?
    let name: String?
}

private struct AllowedTier: Decodable {
    let id: String?
    let isDefault: Bool?
}

private struct IneligibleTier: Decodable {
    let reasonCode: String?
}

private struct OnboardResponse: Decodable {
    let response: OnboardInnerResponse?

    var projectID: String? {
        self.response?.cloudaicompanionProject?.value?.trimmedNonEmpty
    }
}

private struct OnboardInnerResponse: Decodable {
    let cloudaicompanionProject: ProjectReference?
}

private struct FetchAvailableModelsResponse: Decodable {
    let models: [String: AntigravityRemoteModel]?
}

private struct RetrieveUserQuotaResponse: Decodable {
    let buckets: [RetrieveUserQuotaBucket]?
}

private struct RetrieveUserQuotaBucket: Decodable {
    let modelId: String?
    let remainingFraction: Double?
    let resetTime: String?
}

private struct AntigravityRemoteModel: Decodable {
    let displayName: String?
    let label: String?
    let quotaInfo: AntigravityRemoteQuotaInfo?
}

private struct AntigravityRemoteQuotaInfo: Decodable {
    let remainingFraction: Double?
    let resetTime: String?
}
