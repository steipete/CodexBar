import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

#if os(macOS)
import SweetCookieKit
#endif

let ollamaDefaultSessionCookieName = "__Secure-session"

private let ollamaSessionCookieNames: Set<String> = [
    "session",
    ollamaDefaultSessionCookieName,
    "ollama_session",
    "__Host-ollama_session",
    "wos-session",
    "__Secure-next-auth.session-token",
    "next-auth.session-token",
]

private func isRecognizedOllamaSessionCookieName(_ name: String) -> Bool {
    if ollamaSessionCookieNames.contains(name) {
        return true
    }
    // next-auth can split tokens into chunked cookies: `<name>.0`, `<name>.1`, ...
    return name.hasPrefix("__Secure-next-auth.session-token.") ||
        name.hasPrefix("next-auth.session-token.")
}

private func hasRecognizedOllamaSessionCookie(in header: String) -> Bool {
    ollamaCookiePairs(from: header).contains { pair in
        isRecognizedOllamaSessionCookieName(pair.name)
    }
}

func normalizedOllamaTokenAccountHeader(_ token: String) -> String {
    let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    guard trimmed.rangeOfCharacter(from: .newlines) == nil else { return "" }

    let lowercased = trimmed.lowercased()
    let headerValue: String
    if lowercased.hasPrefix("cookie:") {
        guard let normalized = CookieHeaderNormalizer.normalize(trimmed) else { return "" }
        headerValue = normalized
    } else if lowercased.hasPrefix("curl ") {
        if let unquoted = CookieHeaderNormalizer.extractHeader(
            from: trimmed, patterns: [#"(?i)(?:^|\s)-H\s*Cookie:\s*([^\s]+)"#])
        {
            headerValue = unquoted
        } else {
            guard let normalized = CookieHeaderNormalizer.normalize(trimmed), normalized != trimmed else { return "" }
            headerValue = normalized
        }
    } else {
        headerValue = trimmed
    }

    let pairs = ollamaCookiePairs(from: headerValue)
    if pairs.contains(where: { $0.name.caseInsensitiveCompare(ollamaDefaultSessionCookieName) == .orderedSame }) {
        return pairs.map { pair in
            let name = pair.name.caseInsensitiveCompare(ollamaDefaultSessionCookieName) == .orderedSame
                ? ollamaDefaultSessionCookieName
                : pair.name
            return "\(name)=\(pair.value)"
        }.joined(separator: "; ")
    }
    if headerValue.contains(";") || pairs.contains(where: { isRecognizedOllamaSessionCookieName($0.name) }) {
        return headerValue
    }
    return "\(ollamaDefaultSessionCookieName)=\(headerValue)"
}

/// Split already-resolved headers literally. A session value can itself contain "Cookie:".
private func ollamaCookiePairs(from header: String) -> [(name: String, value: String)] {
    header.split(separator: ";").compactMap { part in
        guard let separator = part.firstIndex(of: "=") else { return nil }
        let name = part[..<separator].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let value = part[part.index(after: separator)...].trimmingCharacters(in: .whitespacesAndNewlines)
        return (name, value)
    }
}

public enum OllamaUsageError: LocalizedError, Sendable {
    private static let signInURL = "https://ollama.com/signin"

    case missingAPIKey
    case notLoggedIn
    case invalidCredentials
    case parseFailed(String)
    case networkError(String)
    case noSessionCookie
    case manualCookieHeaderEmpty
    case safariCookieAccessDenied
    case browserCookieDecryptionDenied(String)
    case browserCookieDecryptionDisabled(String)

    static func isAuthenticationFailure(_ error: Error) -> Bool {
        switch error {
        case OllamaUsageError.invalidCredentials, OllamaUsageError.notLoggedIn: true
        default: false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            "Missing Ollama API key. Set apiKey in ~/.codexbar/config.json or OLLAMA_API_KEY."
        case .notLoggedIn:
            "Not signed in to Ollama. Please sign in at \(Self.signInURL)."
        case .invalidCredentials:
            "Ollama session cookie expired. Please sign in again at \(Self.signInURL)."
        case let .parseFailed(message):
            "Could not parse Ollama usage: \(message)"
        case let .networkError(message):
            "Ollama request failed: \(message)"
        case .noSessionCookie:
            "No Ollama session cookie found. Please sign in at \(Self.signInURL) in your browser."
        case .manualCookieHeaderEmpty:
            "Ollama cookie source is Manual, but no cookie header is configured. " +
                "Paste a Cookie header from https://ollama.com/settings, or set Cookie source to Auto."
        case .safariCookieAccessDenied:
            "Safari cookies need Full Disk Access for CodexBar (System Settings > Privacy & Security)."
        case let .browserCookieDecryptionDenied(browserName):
            "\(browserName) cookie decryption was declined in Keychain. " +
                "Open the provider card and click Refresh (⌘R) to request Keychain access again."
        case let .browserCookieDecryptionDisabled(browserName):
            "\(browserName) cookie decryption is disabled in CodexBar; enable Keychain access and refresh."
        }
    }
}

#if os(macOS)
private let ollamaCookieImportOrder: BrowserCookieImportOrder =
    ProviderDefaults.metadata[.ollama]?.browserCookieOrder ?? Browser.defaultImportOrder

public enum OllamaCookieImporter {
    private static let cookieClient = BrowserCookieClient()
    private static let cookieDomains = ["ollama.com", "www.ollama.com"]
    static let defaultPreferredBrowsers: [Browser] = [.chrome]
    static let defaultAllowFallbackBrowsers = true

    public struct SessionInfo: Sendable {
        public let cookies: [HTTPCookie]
        public let sourceLabel: String

        public init(cookies: [HTTPCookie], sourceLabel: String) {
            self.cookies = cookies
            self.sourceLabel = sourceLabel
        }

        public var cookieHeader: String {
            self.cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        }
    }

    public static func importSessions(
        browserDetection: BrowserDetection,
        preferredBrowsers: [Browser] = [.chrome],
        allowFallbackBrowsers: Bool = false,
        logger: ((String) -> Void)? = nil) throws -> [SessionInfo]
    {
        var accessError: OllamaUsageError?
        let preferredOrder = preferredBrowsers.isEmpty ? ollamaCookieImportOrder : preferredBrowsers
        let preferredSources = self.cookieSources(
            from: preferredOrder,
            browserDetection: browserDetection,
            accessError: &accessError)
        let canUseFallback = allowFallbackBrowsers && !preferredBrowsers.isEmpty
        return try self.importSessions(
            preferredSources: preferredSources,
            allowFallbackBrowsers: canUseFallback,
            initialAccessError: accessError,
            logger: logger,
            loadFallbackSources: { accessError in
                let fallbackOrder = ollamaCookieImportOrder.filter { !preferredBrowsers.contains($0) }
                return self.cookieSources(
                    from: fallbackOrder,
                    browserDetection: browserDetection,
                    accessError: &accessError)
            },
            loadSessions: self.loadSessions)
    }

    static func importSessions(
        preferredSources: [Browser],
        allowFallbackBrowsers: Bool,
        initialAccessError: OllamaUsageError? = nil,
        logger: ((String) -> Void)? = nil,
        loadFallbackSources: (inout OllamaUsageError?) -> [Browser],
        loadSessions: (Browser, @escaping (String) -> Void) throws -> [SessionInfo]) throws -> [SessionInfo]
    {
        let log: (String) -> Void = { msg in logger?("[ollama-cookie] \(msg)") }
        var accessError = initialAccessError
        var readNonSafari = false

        func collect(_ browsers: [Browser], fallback: Bool) -> [SessionInfo]? {
            var candidates: [SessionInfo] = []
            for browser in browsers {
                do {
                    try candidates.append(contentsOf: loadSessions(browser, log))
                    if browser != .safari { readNonSafari = true }
                } catch {
                    BrowserCookieAccessGate.recordIfNeeded(error)
                    log("\(browser.displayName) cookie import failed: \(error.localizedDescription)")
                    let failure = self.accessError(from: error)
                    if fallback, case .safariCookieAccessDenied = failure { continue }
                    accessError = accessError ?? failure
                }
            }
            return try? self.selectSessionInfos(from: candidates, logger: log)
        }

        if let sessions = collect(preferredSources, fallback: false) { return sessions }
        if allowFallbackBrowsers {
            var fallbackError: OllamaUsageError?
            let sources = loadFallbackSources(&fallbackError)
            if case .safariCookieAccessDenied = fallbackError { fallbackError = nil }
            accessError = accessError ?? fallbackError
            if !sources.isEmpty {
                log("No recognized Ollama session in preferred browsers; trying fallback import order")
                if let sessions = collect(sources, fallback: true) { return sessions }
            }
        }
        if readNonSafari, case .safariCookieAccessDenied = accessError { accessError = nil }
        throw accessError ?? OllamaUsageError.noSessionCookie
    }

    static func selectSessionInfos(
        from candidates: [SessionInfo],
        logger: ((String) -> Void)? = nil) throws -> [SessionInfo]
    {
        var recognized: [SessionInfo] = []
        for candidate in candidates {
            let names = candidate.cookies.map(\.name).joined(separator: ", ")
            logger?("\(candidate.sourceLabel) cookies: \(names)")
            if candidate.cookies.contains(where: { isRecognizedOllamaSessionCookieName($0.name) }) {
                logger?("Found Ollama session cookie in \(candidate.sourceLabel)")
                recognized.append(candidate)
            } else {
                logger?("\(candidate.sourceLabel) cookies found, but no recognized session cookie present")
            }
        }
        guard !recognized.isEmpty else {
            throw OllamaUsageError.noSessionCookie
        }
        return recognized
    }

    static func accessError(from error: Error) -> OllamaUsageError? {
        guard case let BrowserCookieError.accessDenied(browser, _) = error else { return nil }
        if browser == .safari {
            return .safariCookieAccessDenied
        }
        guard browser.usesKeychainForCookieDecryption else { return nil }
        return .browserCookieDecryptionDenied(browser.displayName)
    }

    static func suppressedAccessError(for browser: Browser, now: Date = Date()) -> OllamaUsageError? {
        guard browser.usesKeychainForCookieDecryption else { return nil }
        if KeychainAccessGate.isDisabled {
            return .browserCookieDecryptionDisabled(browser.displayName)
        }
        guard BrowserCookieAccessGate.hasActiveDenial(for: browser, now: now) else { return nil }
        return .browserCookieDecryptionDenied(browser.displayName)
    }

    private static func cookieSources(
        from browserOrder: [Browser],
        browserDetection: BrowserDetection,
        accessError: inout OllamaUsageError?) -> [Browser]
    {
        var sources: [Browser] = []
        for browser in browserOrder where browserDetection.isCookieSourceAvailable(browser) {
            guard self.shouldAttemptCookieSource(browser, accessError: &accessError) else { continue }
            sources.append(browser)
        }
        return sources
    }

    static func shouldAttemptCookieSource(
        _ browser: Browser,
        now: Date = Date(),
        accessError: inout OllamaUsageError?) -> Bool
    {
        guard BrowserCookieAccessGate.shouldAttempt(browser, now: now) else {
            accessError = accessError ?? self.suppressedAccessError(for: browser, now: now)
            return false
        }
        return true
    }

    private static func loadSessions(
        from browserSource: Browser,
        logger: @escaping (String) -> Void) throws -> [SessionInfo]
    {
        let query = BrowserCookieQuery(domains: self.cookieDomains)
        let sources = try Self.cookieClient.codexBarRecords(
            matching: query,
            in: browserSource,
            logger: logger)
        return sources.compactMap { source in
            guard !source.records.isEmpty else { return nil }
            let cookies = BrowserCookieClient.makeHTTPCookies(source.records, origin: query.origin)
            guard !cookies.isEmpty else { return nil }
            return SessionInfo(cookies: cookies, sourceLabel: source.label)
        }
    }
}
#endif

public struct OllamaUsageFetcher: Sendable {
    private static let settingsURL = URL(string: "https://ollama.com/settings")!
    @MainActor private static var recentDumps: [String] = []

    private struct CookieCandidate {
        let cookieHeader: String
        let sourceLabel: String
    }

    struct ResolvedCookieFetch: Sendable {
        let snapshot: OllamaUsageSnapshot
        let cookieHeader: String
        let sourceLabel: String
    }

    public let browserDetection: BrowserDetection
    var sessionFactory = ProviderHTTPSessionFactory()

    public init(browserDetection: BrowserDetection) {
        self.browserDetection = browserDetection
    }

    public func fetch(
        cookieHeaderOverride: String? = nil,
        manualCookieMode: Bool = false,
        logger: ((String) -> Void)? = nil,
        now: Date = Date()) async throws -> OllamaUsageSnapshot
    {
        try await self.fetchResolvedCookie(
            cookieHeaderOverride: cookieHeaderOverride,
            manualCookieMode: manualCookieMode,
            logger: logger,
            now: now).snapshot
    }

    func fetchResolvedCookie(
        cookieHeaderOverride: String? = nil,
        cookieHeaderOverrideSourceLabel: String? = nil,
        manualCookieMode: Bool = false,
        logger: ((String) -> Void)? = nil,
        now: Date = Date()) async throws -> ResolvedCookieFetch
    {
        let candidates = try self.resolveCookieCandidates(
            override: cookieHeaderOverride,
            overrideSourceLabel: cookieHeaderOverrideSourceLabel,
            manualCookieMode: manualCookieMode,
            logger: logger)
        do {
            return try await ProviderCandidateRetryRunner.run(
                candidates,
                shouldRetry: Self.shouldRetryWithNextCookieCandidate,
                onRetry: { candidate, _ in
                    logger?("[ollama] Auth failed for \(candidate.sourceLabel); trying next cookie candidate")
                },
                attempt: { candidate in
                    logger?("[ollama] Using cookies from \(candidate.sourceLabel)")
                    if let logger {
                        let names = ollamaCookiePairs(from: candidate.cookieHeader).map(\.name)
                        if !names.isEmpty { logger("[ollama] Cookie names: \(names.joined(separator: ", "))") }
                    }

                    let diagnostics = RedirectDiagnostics(cookieHeader: candidate.cookieHeader, logger: logger)
                    do {
                        let (html, responseInfo) = try await self.fetchHTMLWithDiagnostics(
                            cookieHeader: candidate.cookieHeader,
                            diagnostics: diagnostics)
                        if let logger {
                            self.logDiagnostics(responseInfo: responseInfo, diagnostics: diagnostics, logger: logger)
                        }
                        switch OllamaUsageParser.parseClassified(html: html, now: now) {
                        case let .success(snapshot):
                            return ResolvedCookieFetch(
                                snapshot: snapshot,
                                cookieHeader: candidate.cookieHeader,
                                sourceLabel: candidate.sourceLabel)
                        case let .failure(failure):
                            if let logger {
                                logger("[ollama] Parse failed: \(failure.usageError.localizedDescription)")
                                self.logHTMLHints(html: html, logger: logger)
                            }
                            throw failure
                        }
                    } catch {
                        if let logger {
                            self.logDiagnostics(responseInfo: nil, diagnostics: diagnostics, logger: logger)
                        }
                        throw error
                    }
                })
        } catch ProviderCandidateRetryRunnerError.noCandidates {
            throw OllamaUsageError.noSessionCookie
        } catch let failure as OllamaUsageParser.ParseFailure {
            throw failure.usageError
        }
    }

    static func shouldRetryWithNextCookieCandidate(after error: Error) -> Bool {
        error is OllamaUsageParser.ParseFailure || OllamaUsageError.isAuthenticationFailure(error)
    }

    private func resolveCookieCandidates(
        override: String?,
        overrideSourceLabel: String? = nil,
        manualCookieMode: Bool,
        logger: ((String) -> Void)?) throws -> [CookieCandidate]
    {
        if let manualHeader = try Self.resolveManualCookieHeader(
            override: override,
            manualCookieMode: manualCookieMode,
            logger: logger)
        {
            return [CookieCandidate(
                cookieHeader: manualHeader,
                sourceLabel: overrideSourceLabel ?? "manual cookie header")]
        }
        #if os(macOS)
        let sessions = try OllamaCookieImporter.importSessions(
            browserDetection: self.browserDetection,
            preferredBrowsers: OllamaCookieImporter.defaultPreferredBrowsers,
            allowFallbackBrowsers: OllamaCookieImporter.defaultAllowFallbackBrowsers,
            logger: logger)
        return sessions.map { session in
            CookieCandidate(cookieHeader: session.cookieHeader, sourceLabel: session.sourceLabel)
        }
        #else
        throw OllamaUsageError.noSessionCookie
        #endif
    }

    public func debugRawProbe(
        cookieHeaderOverride: String? = nil,
        manualCookieMode: Bool = false) async -> String
    {
        let stamp = ISO8601DateFormatter().string(from: Date())
        var lines: [String] = []
        lines.append("=== Ollama Debug Probe @ \(stamp) ===")
        lines.append("")

        do {
            guard let candidate = try self.resolveCookieCandidates(
                override: cookieHeaderOverride,
                manualCookieMode: manualCookieMode,
                logger: { msg in lines.append("[cookie] \(msg)") }).first
            else {
                throw OllamaUsageError.noSessionCookie
            }
            let cookieHeader = candidate.cookieHeader
            lines.append("[cookie] [ollama] Using cookies from \(candidate.sourceLabel)")
            let diagnostics = RedirectDiagnostics(cookieHeader: cookieHeader, logger: nil)
            let cookieNames = CookieHeaderNormalizer.pairs(from: cookieHeader).map(\.name)
            lines.append("Cookie names: \(cookieNames.joined(separator: ", "))")

            let now = Date()
            let (html, responseInfo) = try await self.fetchHTMLWithDiagnostics(
                cookieHeader: cookieHeader,
                diagnostics: diagnostics)
            let snapshot = try OllamaUsageParser.parse(html: html, now: now)

            lines.append("")
            lines.append("Fetch Success")
            lines.append("Status: \(responseInfo.statusCode) \(responseInfo.url)")

            if !diagnostics.redirects.isEmpty {
                lines.append("")
                lines.append("Redirects:")
                for entry in diagnostics.redirects {
                    lines.append("  \(entry)")
                }
            }

            lines.append("")
            lines.append("Plan: \(snapshot.planName ?? "unknown")")
            lines.append("Monthly: \(snapshot.monthlyUsedPercent?.description ?? "nil")%")
            lines.append("Session: \(snapshot.sessionUsedPercent?.description ?? "nil")%")
            lines.append("Weekly: \(snapshot.weeklyUsedPercent?.description ?? "nil")%")
            lines.append("Monthly resetsAt: \(snapshot.monthlyResetsAt?.description ?? "nil")")
            lines.append("Session resetsAt: \(snapshot.sessionResetsAt?.description ?? "nil")")
            lines.append("Weekly resetsAt: \(snapshot.weeklyResetsAt?.description ?? "nil")")

        } catch {
            lines.append("")
            lines.append("Probe Failed: \(error.localizedDescription)")
        }
        let output = lines.joined(separator: "\n")
        Task { @MainActor in Self.recordDump(output) }
        return output
    }

    public static func latestDumps() async -> String {
        await MainActor.run {
            let result = Self.recentDumps.joined(separator: "\n\n---\n\n")
            return result.isEmpty ? "No Ollama probe dumps captured yet." : result
        }
    }

    static func resolveManualCookieHeader(
        override: String?,
        manualCookieMode: Bool,
        logger: ((String) -> Void)? = nil) throws -> String?
    {
        if let rawOverride = override?.trimmingCharacters(in: .whitespacesAndNewlines), !rawOverride.isEmpty {
            let lowercased = rawOverride.lowercased()
            let isCookieCapture = rawOverride.rangeOfCharacter(from: .newlines) != nil
                || lowercased.hasPrefix("cookie:")
                || lowercased.hasPrefix("curl ")
            let normalized = if !isCookieCapture,
                                hasRecognizedOllamaSessionCookie(in: rawOverride)
            {
                rawOverride
            } else {
                CookieHeaderNormalizer.normalize(rawOverride) ?? rawOverride
            }
            guard hasRecognizedOllamaSessionCookie(in: normalized) else {
                logger?("[ollama] Manual cookie header missing recognized session cookie")
                throw OllamaUsageError.noSessionCookie
            }
            logger?("[ollama] Using manual cookie header")
            return normalized
        }
        if manualCookieMode {
            throw OllamaUsageError.manualCookieHeaderEmpty
        }
        return nil
    }

    private func fetchHTMLWithDiagnostics(
        cookieHeader: String,
        diagnostics: RedirectDiagnostics) async throws -> (String, ResponseInfo)
    {
        var request = URLRequest(url: Self.settingsURL)
        request.httpMethod = "GET"
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue(
            "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            forHTTPHeaderField: "accept")
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) " +
                "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36",
            forHTTPHeaderField: "user-agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "accept-language")
        request.setValue("https://ollama.com", forHTTPHeaderField: "origin")
        request.setValue(Self.settingsURL.absoluteString, forHTTPHeaderField: "referer")

        let httpResponse = try await self.sessionFactory.response(for: request, delegate: diagnostics)
        let responseInfo = ResponseInfo(
            statusCode: httpResponse.statusCode,
            url: httpResponse.response.url?.absoluteString ?? "unknown")

        if httpResponse.statusCode == 200, Self.isSignInRedirect(httpResponse.response.url) {
            throw OllamaUsageError.invalidCredentials
        }

        guard httpResponse.statusCode == 200 else {
            if httpResponse.statusCode == 401 || httpResponse.statusCode == 403 {
                throw OllamaUsageError.invalidCredentials
            }
            throw OllamaUsageError.networkError("HTTP \(httpResponse.statusCode)")
        }

        let html = String(data: httpResponse.data, encoding: .utf8) ?? ""
        return (html, responseInfo)
    }

    @MainActor private static func recordDump(_ text: String) {
        if self.recentDumps.count >= 5 {
            self.recentDumps.removeFirst()
        }
        self.recentDumps.append(text)
    }

    private final class RedirectDiagnostics: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let cookieHeader: String
        private let logger: ((String) -> Void)?
        var redirects: [String] = []

        init(cookieHeader: String, logger: ((String) -> Void)?) {
            self.cookieHeader = cookieHeader
            self.logger = logger
        }

        func urlSession(
            _: URLSession,
            task _: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void)
        {
            let from = response.url?.absoluteString ?? "unknown"
            let to = request.url?.absoluteString ?? "unknown"
            self.redirects.append("\(response.statusCode) \(from) -> \(to)")
            guard ProviderNetworkProxy.allowsRedirect(from: response.url, to: request.url) else {
                completionHandler(nil)
                return
            }
            var updated = request
            if OllamaUsageFetcher.shouldAttachCookie(to: request.url), !self.cookieHeader.isEmpty {
                updated.setValue(self.cookieHeader, forHTTPHeaderField: "Cookie")
            } else {
                updated.setValue(nil, forHTTPHeaderField: "Cookie")
            }
            if let referer = response.url?.absoluteString {
                updated.setValue(referer, forHTTPHeaderField: "referer")
            }
            if let logger {
                logger("[ollama] Redirect \(response.statusCode) \(from) -> \(to)")
            }
            completionHandler(updated)
        }
    }

    private struct ResponseInfo {
        let statusCode: Int
        let url: String
    }

    private func logDiagnostics(
        responseInfo: ResponseInfo?,
        diagnostics: RedirectDiagnostics,
        logger: (String) -> Void)
    {
        if let responseInfo {
            logger("[ollama] Response: \(responseInfo.statusCode) \(responseInfo.url)")
        }
        if !diagnostics.redirects.isEmpty {
            logger("[ollama] Redirects:")
            for entry in diagnostics.redirects {
                logger("[ollama]   \(entry)")
            }
        }
    }

    private func logHTMLHints(html: String, logger: (String) -> Void) {
        logger("[ollama] HTML length: \(html.utf8.count) bytes")
        for heading in [
            "Included usage",
            "Monthly usage",
            "Cloud Usage",
            "Session usage",
            "Hourly usage",
            "Weekly usage",
        ] {
            logger("[ollama] Contains \(heading): \(html.contains(heading))")
        }
    }

    static func shouldAttachCookie(to url: URL?) -> Bool {
        guard url?.scheme?.lowercased() == "https" else { return false }
        guard let host = url?.host?.lowercased() else { return false }
        return host == "ollama.com" || host.hasSuffix(".ollama.com")
    }

    static func isSignInRedirect(_ url: URL?) -> Bool {
        guard url?.scheme?.lowercased() == "https" else { return false }
        guard let url, let host = url.host?.lowercased() else { return false }
        let path = url.path.lowercased()
        if host == "ollama.com" || host == "www.ollama.com" {
            return path == "/signin"
        }
        // WorkOS AuthKit ultimately bounces unauthenticated requests to a hosted
        // Ollama sign-in page on the `signin.ollama.com` subdomain; any landing
        // there means the session is expired and the user must sign in again.
        if host == "signin.ollama.com" {
            return true
        }
        // WorkOS AuthKit serves the hosted authorization flow from auth.workos.com
        // (and historically api.workos.com); match any WorkOS host carrying the
        // authorize path so the detection survives host changes or CNAMEs.
        return host.hasSuffix(".workos.com") && path.hasPrefix("/user_management/authorize")
    }
}

public struct OllamaAPISettingsReader: Sendable {
    public static let apiKeyEnvironmentKeys = [
        "OLLAMA_API_KEY",
        "OLLAMA_KEY",
    ]

    public static func apiKey(
        environment: [String: String] = ProcessInfo.processInfo.environment) -> String?
    {
        SettingsValue.first(in: environment, keys: self.apiKeyEnvironmentKeys)
    }
}
