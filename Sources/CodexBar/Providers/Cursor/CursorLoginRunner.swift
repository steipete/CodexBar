import AppKit
import CodexBarCore
import Foundation

/// Opens Cursor in a concrete browser and waits until that browser's cookie store exposes a session.
@MainActor
final class CursorLoginRunner {
    struct AccountIdentity: Equatable, Sendable {
        let accountID: String?
        let email: String?

        init(accountID: String? = nil, email: String?) {
            self.accountID = CursorLoginAccountSelector.normalized(accountID)
            self.email = CursorLoginAccountSelector.normalized(email)?.lowercased()
        }

        func isDifferent(from prior: Self?) -> Bool {
            guard let prior, prior.accountID != nil || prior.email != nil else {
                return self.accountID != nil || self.email != nil
            }
            if let accountID, let priorID = prior.accountID { return accountID != priorID }
            guard let email, let priorEmail = prior.email else { return false }
            return email != priorEmail
        }
    }

    struct AccountPolicy: Equatable, Sendable {
        let priorAccount: AccountIdentity?
        let requiresConfirmation: Bool
    }

    static func accountPolicy(
        configuredSource: ProviderCookieSource,
        identity: ProviderIdentitySnapshot?,
        hasPriorSnapshot: Bool) -> AccountPolicy
    {
        guard hasPriorSnapshot else {
            return AccountPolicy(priorAccount: nil, requiresConfirmation: false)
        }
        let account = AccountIdentity(accountID: identity?.accountID, email: identity?.accountEmail)
        return AccountPolicy(
            priorAccount: configuredSource == .auto ? account : nil,
            requiresConfirmation: true)
    }

    enum Phase {
        case loading
        case waitingLogin
        case success
        case failed(String)
    }

    struct Result {
        enum Outcome {
            case success
            case cancelled
            case failed(String)
        }

        let outcome: Outcome
        let email: String?
    }

    typealias BrowserLoginCandidatesLoader = @Sendable (URL, TimeInterval) async throws
        -> [CursorStatusProbe.BrowserLoginResult]
    typealias Sleeper = @Sendable (UInt64) async throws -> Void
    typealias SessionCacheReplacer = @MainActor @Sendable (CursorStatusProbe.BrowserLoginSession) async -> Bool
    typealias RouteLauncher = @MainActor (CursorLoginBrowserRouter.Route) async -> Bool
    typealias BrowserApplicationResolver = @MainActor (URL) -> URL?
    typealias RouteResolver = @MainActor (URL, URL?) -> CursorLoginBrowserRouter.Resolution
    typealias AccountChooser = CursorLoginAccountSelector.Chooser

    private let loadBrowserLoginCandidates: BrowserLoginCandidatesLoader
    private let launchRoute: RouteLauncher
    private let sleeper: Sleeper
    private let replaceSessionCache: SessionCacheReplacer
    private let priorAccount: AccountIdentity?
    private let requiresAccountConfirmation: Bool
    private let browserApplicationResolver: BrowserApplicationResolver
    private let routeResolver: RouteResolver
    private let accountChooser: AccountChooser?
    private let conditionalMutationCoordinator: CookieHeaderCache.ConditionalMutationCoordinator
    private let timeout: TimeInterval
    private let pollInterval: TimeInterval
    private let logger = CodexBarLog.logger(LogCategories.provider(.cursor, scope: "login"))

    static let authURL = URL(string: "https://cursor.com/login")!

    init(
        browserDetection: BrowserDetection,
        priorAccount: AccountIdentity? = nil,
        requiresAccountConfirmation: Bool? = nil,
        timeout: TimeInterval = 120,
        pollInterval: TimeInterval = 2,
        launchRoute: @escaping RouteLauncher = { route in await CursorLoginRunner.launch(route) },
        loadBrowserLoginCandidates: BrowserLoginCandidatesLoader? = nil,
        sleeper: @escaping Sleeper = { try await Task.sleep(nanoseconds: $0) },
        browserApplicationResolver: @escaping BrowserApplicationResolver = {
            NSWorkspace.shared.urlForApplication(toOpen: $0)
        },
        routeResolver: RouteResolver? = nil,
        accountChooser: AccountChooser? = nil,
        conditionalMutationCoordinator: CookieHeaderCache.ConditionalMutationCoordinator = .shared,
        replaceSessionCache: @escaping SessionCacheReplacer = { session in
            await CursorLoginRunner.replaceCachedSession(session)
        })
    {
        self.priorAccount = priorAccount
        self.requiresAccountConfirmation = requiresAccountConfirmation ?? (priorAccount != nil)
        self.browserApplicationResolver = browserApplicationResolver
        self.routeResolver = routeResolver ?? { loginURL, handlerApplicationURL in
            CursorLoginBrowserRouter.resolve(
                loginURL: loginURL,
                handlerApplicationURL: handlerApplicationURL,
                supportsBrowser: { applicationURL in
                    CursorStatusProbe.supportsInteractiveLoginBrowser(
                        applicationURL: applicationURL,
                        browserDetection: browserDetection)
                })
        }
        self.accountChooser = accountChooser
        self.conditionalMutationCoordinator = conditionalMutationCoordinator
        self.timeout = timeout
        self.pollInterval = pollInterval
        self.launchRoute = launchRoute
        self.sleeper = sleeper
        self.replaceSessionCache = replaceSessionCache
        self.loadBrowserLoginCandidates = loadBrowserLoginCandidates ?? { browserApplicationURL, timeout in
            let probe = CursorStatusProbe(
                browserDetection: browserDetection,
                conditionalMutationCoordinator: conditionalMutationCoordinator)
            return try await probe.fetchBrowserLoginCandidates(
                browserApplicationURL: browserApplicationURL,
                timeout: timeout)
        }
    }

    func run(onPhaseChange: @escaping @MainActor (Phase) -> Void) async -> Result {
        await BrowserCookieAccessGate.withExplicitRetry {
            await ProviderInteractionContext.$current.withValue(.userInitiated) {
                await self.runUserInitiated(onPhaseChange: onPhaseChange)
            }
        }
    }

    private func runUserInitiated(onPhaseChange: @escaping @MainActor (Phase) -> Void) async -> Result {
        onPhaseChange(.loading)
        self.logger.info("Cursor login started")
        guard !Task.isCancelled else {
            self.logger.info("Cursor login cancelled before cache ownership")
            return Result(outcome: .cancelled, email: nil)
        }

        let cacheMutationGate = CookieHeaderCache.beginConditionalMutationGate(
            provider: .cursor,
            coordinator: self.conditionalMutationCoordinator)
        defer { CookieHeaderCache.endConditionalMutationGate(cacheMutationGate) }

        let loginURL = Self.authURL
        let handlerApplicationURL = self.browserApplicationResolver(loginURL)
        let route: CursorLoginBrowserRouter.Route

        switch self.routeResolver(loginURL, handlerApplicationURL) {
        case let .route(resolvedRoute):
            route = CursorLoginBrowserRouter.Route(
                launchURL: loginURL,
                browserApplicationURL: resolvedRoute.browserApplicationURL)
        case .cancelled:
            self.logger.info("Cursor login browser selection cancelled")
            return Result(outcome: .cancelled, email: nil)
        case .unavailable:
            let message = Self.unsupportedBrowserMessage(applicationURL: handlerApplicationURL)
            onPhaseChange(.failed(message))
            self.logger.error("Cursor login browser unavailable", metadata: ["error": message])
            return Result(outcome: .failed(message), email: nil)
        }

        guard !Task.isCancelled else {
            return self.cancelAfterTaskCancellation()
        }
        let launched = await self.launchRoute(route)
        guard !Task.isCancelled else {
            return self.cancelAfterTaskCancellation()
        }
        guard launched else {
            let message = L("Could not open Grok Build login in your browser.")
            onPhaseChange(.failed(message))
            self.logger.error("Cursor login browser launch failed")
            return Result(outcome: .failed(message), email: nil)
        }

        onPhaseChange(.waitingLogin)
        return await self.pollForLogin(in: route.browserApplicationURL, onPhaseChange: onPhaseChange)
    }

    private func pollForLogin(in browser: URL, onPhaseChange: @MainActor (Phase) -> Void) async -> Result {
        let deadline = Date().addingTimeInterval(self.timeout)
        var lastError: Error?

        repeat {
            if Task.isCancelled {
                return self.cancelAfterTaskCancellation()
            }

            do {
                let remainingTime = deadline.timeIntervalSinceNow
                guard remainingTime > 0 else { break }
                let loaded = try await self.loadBrowserLoginCandidates(browser, remainingTime)
                if Task.isCancelled {
                    return self.cancelAfterTaskCancellation()
                }
                if let result = await self.completeLoadedCandidates(
                    loaded,
                    onPhaseChange: onPhaseChange)
                {
                    return result
                }
            } catch {
                if Task.isCancelled {
                    return self.cancelAfterTaskCancellation()
                }
                lastError = error
            }
            guard Date() < deadline else { break }
            let delay = UInt64(max(0.1, self.pollInterval) * 1_000_000_000)
            try? await self.sleeper(delay)
        } while true

        if Task.isCancelled {
            return self.cancelAfterTaskCancellation()
        }
        let message = self.timeoutMessage(lastError: lastError)
        onPhaseChange(.failed(message))
        self.logger.warning("Cursor login timed out", metadata: ["error": message])
        return Result(outcome: .failed(message), email: nil)
    }

    private func completeLoadedCandidates(
        _ loaded: [CursorStatusProbe.BrowserLoginResult],
        onPhaseChange: @MainActor (Phase) -> Void) async -> Result?
    {
        let candidates = self.deduplicatedCandidates(from: loaded)
        guard let first = candidates.first else { return nil }
        var candidate = first
        // Switching still needs confirmation for a single, potentially stale browser profile.
        if self.requiresAccountConfirmation || candidates.count > 1 {
            let choices = candidates.enumerated().map { index, result in
                CursorLoginAccountSelector.Candidate(
                    selectionID: "cursor-candidate-\(index)",
                    name: result.snapshot.accountName,
                    email: result.snapshot.accountEmail,
                    sourceLabel: result.sourceLabel)
            }
            guard let id = CursorLoginAccountSelector.selectCandidateID(from: choices, chooser: self.accountChooser),
                  let index = choices.firstIndex(where: { $0.selectionID == id })
            else {
                self.logger.info("Cursor login account selection cancelled")
                return Result(outcome: .cancelled, email: nil)
            }
            candidate = candidates[index]
        }
        guard !Task.isCancelled else { return self.cancelAfterTaskCancellation() }
        guard await self.replaceSessionCache(candidate.session) else {
            let message = L("Grok Build login failed")
            onPhaseChange(.failed(message))
            self.logger.error("Cursor login session cache commit failed")
            return Result(outcome: .failed(message), email: nil)
        }
        onPhaseChange(.success)
        self.logger.info("Cursor login completed", metadata: ["outcome": "success"])
        return Result(outcome: .success, email: candidate.snapshot.accountEmail)
    }

    private func deduplicatedCandidates(from loaded: [CursorStatusProbe.BrowserLoginResult])
    -> [CursorStatusProbe.BrowserLoginResult] {
        var candidates: [CursorStatusProbe.BrowserLoginResult] = []
        var ids = Set<String>()
        var emails = Set<String>()
        var emailOnly = [String: Int]()
        for candidate in loaded {
            let identity = AccountIdentity(
                accountID: candidate.snapshot.accountID,
                email: candidate.snapshot.accountEmail)
            guard identity.isDifferent(from: self.priorAccount) else { continue }
            if let id = identity.accountID {
                guard ids.insert(id).inserted else { continue }
                // Upgrade an email-only match in place. Distinct stable IDs can share an email.
                if let email = identity.email {
                    emails.insert(email)
                    if let index = emailOnly.removeValue(forKey: email) {
                        candidates[index] = candidate
                        continue
                    }
                }
            } else {
                guard let email = identity.email, emails.insert(email).inserted else { continue }
                emailOnly[email] = candidates.count
            }
            candidates.append(candidate)
        }
        return candidates
    }

    private func cancelAfterTaskCancellation() -> Result {
        self.logger.info("Cursor login cancelled")
        return Result(outcome: .cancelled, email: nil)
    }

    @MainActor
    static func replaceCachedSession(
        _ session: CursorStatusProbe.BrowserLoginSession,
        afterCommit: @MainActor () -> Void = {}) async -> Bool
    {
        // Candidate discovery is cache-independent. Keep both active stores intact until the replacement is durable.
        guard CursorStatusProbe.commitBrowserLoginSession(session) else { return false }
        afterCommit()
        await CursorSessionStore.shared.clearCookies()
        return true
    }

    private static func launch(_ route: CursorLoginBrowserRouter.Route) async -> Bool {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
            _ = try await NSWorkspace.shared.open(
                [route.launchURL],
                withApplicationAt: route.browserApplicationURL,
                configuration: configuration)
            return true
        } catch {
            return false
        }
    }

    private func timeoutMessage(lastError: Error?) -> String {
        if self.priorAccount != nil {
            let hint = L("Finish switching to a different Grok Build account in your browser, then try again.")
            guard let lastError else {
                return String(format: L("Timed out waiting for Grok Build account switch. %@"), hint)
            }
            return String(
                format: L("Timed out waiting for Grok Build account switch. %@ Last error: %@"),
                hint,
                lastError.localizedDescription)
        }

        let hint = L("Sign in to cursor.com in your browser, then refresh Grok Build in CodexBar.")
        guard let lastError else {
            return String(format: L("Timed out waiting for Grok Build login. %@"), hint)
        }
        return String(
            format: L("Timed out waiting for Grok Build login. %@ Last error: %@"),
            hint,
            lastError.localizedDescription)
    }

    private static func unsupportedBrowserMessage(applicationURL: URL?) -> String {
        let headline = L("Could not open Grok Build login in your browser.")
        let manualFallback = String(
            format: L("Paste a Cookie header from %@."),
            "cursor.com")
        guard let applicationURL else {
            return "\(headline) \(L("Browser cookies")): \(L("Unsupported")). \(manualFallback)"
        }
        let applicationName = applicationURL.deletingPathExtension().lastPathComponent
        let unsupported = String(format: L("%@: unsupported"), applicationName)
        return "\(headline) \(unsupported). \(manualFallback)"
    }
}
