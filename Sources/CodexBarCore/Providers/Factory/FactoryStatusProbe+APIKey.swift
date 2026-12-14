import Foundation

extension FactoryStatusProbe {
    /// Fetch Factory usage using a Factory API key (`FACTORY_API_KEY` / `fk-…`).
    public func fetch(
        apiKey: String,
        logger: ((String) -> Void)? = nil) async throws -> FactoryStatusSnapshot
    {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw FactoryStatusProbeError.missingAPIKey
        }
        let log: (String) -> Void = { msg in logger?("[factory] \(msg)") }
        log("Using Factory API key")
        return try await self.fetchWithBearerToken(trimmed, logger: log)
    }

    func fetchWithBearerToken(
        _ bearerToken: String,
        logger: (String) -> Void) async throws -> FactoryStatusSnapshot
    {
        var failure: Error?
        for baseURL in [Self.apiBaseURL, self.baseURL] {
            if baseURL != Self.apiBaseURL {
                logger("Trying Factory bearer base URL: \(baseURL.host ?? baseURL.absoluteString)")
            }
            do {
                return try await self.fetchWithCookieHeader(
                    "",
                    bearerToken: bearerToken,
                    baseURL: baseURL)
            } catch {
                // Keep the first auth failure even if the next host returns an unrelated error.
                if (failure as? FactoryStatusProbeError)?.isAuthorizationFailure != true {
                    failure = error
                }
            }
        }
        throw failure ?? FactoryStatusProbeError.notLoggedIn
    }
}
