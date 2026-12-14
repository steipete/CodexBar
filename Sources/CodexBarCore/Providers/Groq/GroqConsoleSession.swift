import Foundation

public enum GroqConsoleSession {
    /// Long-lived (~30 day) opaque session cookie. Exchanged for a fresh JWT.
    public static let sessionCookieName = "stytch_session"
    /// Short-lived session JWT cookie. Used directly if a refresh isn't possible.
    public static let jwtCookieName = "stytch_session_jwt"
    /// Environment override (a session JWT), primarily for CLI/testing.
    public static let sessionEnvironmentKey = "GROQ_SESSION_JWT"
    /// Environment override (an opaque session token) for CLI/testing the refresh path.
    public static let sessionTokenEnvironmentKey = "GROQ_SESSION_TOKEN"

    public struct SessionInfo: Sendable {
        /// Long-lived opaque token; when present, exchanged for a fresh JWT.
        public let sessionToken: String?
        /// Short-lived JWT read straight from the browser (fallback / override).
        public let directJWT: String?
        public let sourceLabel: String

        public init(sessionToken: String?, directJWT: String?, sourceLabel: String) {
            self.sessionToken = sessionToken
            self.directJWT = directJWT
            self.sourceLabel = sourceLabel
        }
    }

    /// Resolves a usable session JWT for `SessionInfo`: refreshes the opaque
    /// token when available (robust for background polling), else falls back to
    /// the short-lived JWT cookie.
    static func resolveJWT(
        for session: SessionInfo,
        environment: [String: String],
        transport: any ProviderHTTPTransport) async throws -> String
    {
        let jwt = self.trimmed(session.directJWT)
        if let token = self.trimmed(session.sessionToken) {
            do {
                return try await GroqConsoleStytch.refreshSessionJWT(
                    sessionToken: token,
                    environment: environment,
                    transport: transport)
            } catch {
                guard let jwt else { throw error }
                return jwt
            }
        }
        guard let jwt else { throw GroqConsoleError.missingSession }
        return jwt
    }

    static func trimmed(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    static func environmentSession(_ environment: [String: String]) -> SessionInfo? {
        let jwt = self.trimmed(environment[self.sessionEnvironmentKey])
        let token = self.trimmed(environment[self.sessionTokenEnvironmentKey])
        guard token != nil || jwt != nil else { return nil }
        return SessionInfo(sessionToken: token, directJWT: jwt, sourceLabel: "env")
    }

    /// Pulls the session JWT out of a raw `Cookie:` header string (manual entry).
    public static func session(fromCookieHeader header: String?) -> SessionInfo? {
        guard let normalized = CookieHeaderNormalizer.normalize(header) else { return nil }
        var token: String?
        var jwt: String?
        for pair in CookieHeaderNormalizer.pairs(from: normalized) where !pair.value.isEmpty {
            if pair.name == self.sessionCookieName { token = pair.value }
            if pair.name == self.jwtCookieName { jwt = pair.value }
        }
        guard token != nil || jwt != nil else { return nil }
        return SessionInfo(sessionToken: token, directJWT: jwt, sourceLabel: "manual")
    }
}

extension String {
    fileprivate var nonEmpty: String? {
        self.isEmpty ? nil : self
    }
}

extension GroqConsoleSession {
    /// Resolves candidate sessions from (1) the environment override, then
    /// (2) browser cookie stores in the configured import order.
    public static func resolveSessions(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        browserDetection: BrowserDetection = BrowserDetection(),
        logger: ((String) -> Void)? = nil) -> [SessionInfo]
    {
        if let override = self.environmentSession(environment) {
            return [override]
        }
        #if os(macOS)
        return self.importSessions(browserDetection: browserDetection, logger: logger)
        #else
        return []
        #endif
    }

    public static func hasSession(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        browserDetection: BrowserDetection = BrowserDetection(),
        logger: ((String) -> Void)? = nil) -> Bool
    {
        !self.resolveSessions(
            environment: environment,
            browserDetection: browserDetection,
            logger: logger).isEmpty
    }
}

#if os(macOS)
import SweetCookieKit

extension GroqConsoleSession {
    private static let log = CodexBarLog.logger(LogCategories.providers)
    private static let cookieClient = BrowserCookieClient()
    private static let cookieDomains = ["groq.com", "console.groq.com"]
    private static let cookieImportOrder: BrowserCookieImportOrder =
        ProviderDefaults.metadata[.groq]?.browserCookieOrder ?? Browser.defaultImportOrder

    static func importSessions(
        browserDetection: BrowserDetection,
        logger: ((String) -> Void)?) -> [SessionInfo]
    {
        var sessions: [SessionInfo] = []
        let candidates = self.cookieImportOrder.cookieImportCandidates(using: browserDetection)
        for browserSource in candidates {
            do {
                let profiles = try BrowserCookieImportSupport.loadProfiles(
                    from: browserSource,
                    domains: self.cookieDomains,
                    client: self.cookieClient,
                    logger: { self.emit($0, logger: logger) })
                sessions.append(contentsOf: profiles.compactMap { profile in
                    let token = profile.cookies.first { $0.name == self.sessionCookieName }?.value.nonEmpty
                    let jwt = profile.cookies.first { $0.name == self.jwtCookieName }?.value.nonEmpty
                    guard token != nil || jwt != nil else { return nil }
                    return SessionInfo(sessionToken: token, directJWT: jwt, sourceLabel: profile.label)
                })
            } catch {
                BrowserCookieAccessGate.recordIfNeeded(error)
                self.emit(
                    "\(browserSource.displayName) cookie import failed: \(error.localizedDescription)",
                    logger: logger)
            }
        }
        return sessions
    }

    private static func emit(_ message: String, logger: ((String) -> Void)?) {
        logger?("[groq-cookie] \(message)")
        self.log.debug("\(message)")
    }
}
#endif
