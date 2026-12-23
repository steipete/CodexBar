#if os(macOS)
import Foundation

extension OpenAIDashboardFetcher {
    struct DashboardAPIResponse {
        let apiData: DashboardAPIData
        /// A bearer retry is paired only with the identity returned by that same cookie session.
        let verifiedSignedInEmail: String?
    }

    struct SessionAuthorization: Decodable {
        struct User: Decodable {
            let email: String
        }

        struct Account: Decodable {
            let id: String?
        }

        let accessToken: String
        let user: User
        let accountID: String?

        private enum CodingKeys: String, CodingKey {
            case accessToken, user, account
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.accessToken = try container.decode(String.self, forKey: .accessToken)
            self.user = try container.decode(User.self, forKey: .user)
            self.accountID = (try? container.decode(Account.self, forKey: .account))?.id
        }

        var verifiedEmail: String? {
            let email = self.user.email.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !email.isEmpty,
                  !self.accessToken.isEmpty,
                  self.accessToken.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
            else { return nil }
            return email
        }
    }

    static func fetchDashboardAPIResponse(
        cookieHeader: String,
        deadline: Date?,
        logger: @escaping (String) -> Void) async throws -> DashboardAPIResponse?
    {
        try Task.checkCancellation()
        guard !cookieHeader.isEmpty else { return nil }
        do {
            var (data, status) = try await self.fetchDashboardUsageResponse(
                cookieHeader: cookieHeader,
                bearerToken: nil,
                deadline: deadline,
                logger: logger)
            var authorization: SessionAuthorization?
            if status == 401 {
                guard let session = try await self.fetchDashboardSessionAuthorization(
                    cookieHeader: cookieHeader,
                    deadline: deadline,
                    logger: logger)
                else { return nil }
                authorization = session
                (data, status) = try await self.fetchDashboardUsageResponse(
                    cookieHeader: cookieHeader,
                    bearerToken: session.accessToken,
                    deadline: deadline,
                    logger: logger)
            }
            guard status >= 200, status < 300 else { return nil }
            let decoded = try JSONDecoder().decode(CodexUsageResponse.self, from: data)
            let result = self.dashboardAPIData(from: decoded)
            let authentication = (cookieHeader: cookieHeader, bearerToken: authorization?.accessToken)
            let monthlyResult = try await self.fetchSpendControlsMonthlyUsageIfNeeded(
                result,
                response: decoded,
                authentication: authentication,
                deadline: deadline,
                logger: logger)
            try Task.checkCancellation()
            let enrichedResult = try await self.fetchWorkspaceRemainingBalanceIfNeeded(
                monthlyResult,
                response: decoded,
                authentication: authentication,
                deadline: deadline,
                logger: logger)
            try Task.checkCancellation()
            if enrichedResult.hasUsageData {
                logger("usage api supplied language-independent rate/credit data")
            }
            return DashboardAPIResponse(
                apiData: enrichedResult,
                verifiedSignedInEmail: authorization?.verifiedEmail)
        } catch {
            if self.isCancellation(error) { throw CancellationError() }
            logger("usage api unavailable")
            return nil
        }
    }

    /// The status is -1 for a response without HTTP metadata, which every caller treats as a failure.
    static func authenticatedData(for request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await CodexAuthenticatedHTTPTransport.current.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? -1)
    }

    static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || Task.isCancelled || (error as? URLError)?.code == .cancelled
    }

    private static func fetchDashboardUsageResponse(
        cookieHeader: String,
        bearerToken: String?,
        deadline: Date?,
        logger: @escaping (String) -> Void) async throws -> (Data, Int)
    {
        try Task.checkCancellation()
        let (data, status) = try await self.authenticatedData(for: self.dashboardUsageAPIRequest(
            cookieHeader: cookieHeader,
            bearerToken: bearerToken,
            timeout: self.requestTimeout(until: deadline, cappedAt: 4)))
        try Task.checkCancellation()
        logger("usage api status=\(status)")
        return (data, status)
    }

    static func fetchDashboardSessionAuthorization(
        cookieHeader: String,
        deadline: Date?,
        logger: @escaping (String) -> Void) async throws -> SessionAuthorization?
    {
        try Task.checkCancellation()
        let (data, status) = try await self.authenticatedData(for: self.dashboardIdentityAPIRequest(
            url: URL(string: "https://chatgpt.com/api/auth/session")!,
            cookieHeader: cookieHeader,
            timeout: self.requestTimeout(until: deadline, cappedAt: 2)))
        try Task.checkCancellation()
        logger("usage session api status=\(status)")
        guard status >= 200, status < 300 else { return nil }
        let session = try JSONDecoder().decode(SessionAuthorization.self, from: data)
        guard session.verifiedEmail != nil else { return nil }
        return session
    }
}
#endif
