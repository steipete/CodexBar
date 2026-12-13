#if os(macOS)
import AppKit
import Foundation

public struct CodexWebDashboardStrategy: ProviderFetchStrategy {
    public let id: String = "codex.web.dashboard"
    public let kind: ProviderFetchKind = .webDashboard

    public init() {}

    public func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        let settings = context.settings?.codex
        return context.sourceMode.usesWeb && settings?.managedAccountStoreUnreadable != true &&
            settings?.managedAccountTargetUnavailable != true &&
            (settings?.profileAccountTargetUnavailable != true || context.sourceMode == .web)
    }

    public func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        // Never fall back to any browser account when a selected managed or profile target is unavailable.
        let settings = context.settings?.codex
        guard settings?.managedAccountStoreUnreadable != true, settings?.managedAccountTargetUnavailable != true,
              settings?.profileAccountTargetUnavailable != true
        else { throw OpenAIDashboardFetcher.FetchError.loginRequired }

        let deadline = OpenAIDashboardFetcher.deadline(startingAt: Date(), timeout: context.webTimeout)
        // Ensure AppKit is initialized before using WebKit in a CLI.
        await MainActor.run {
            _ = NSApplication.shared
        }

        let result: OpenAIWebCodexResult
        do {
            result = try await Self.fetchOpenAIWebCodex(context: context, deadline: deadline)
        } catch let error as URLError where error.code == .timedOut {
            throw OpenAIWebCodexError.timedOut(seconds: context.webTimeout)
        }
        return self.makeResult(
            usage: result.usage,
            credits: result.credits,
            dashboard: result.dashboard,
            sourceLabel: "openai-web")
    }

    public func shouldFallback(on _: Error, context: ProviderFetchContext) -> Bool {
        context.sourceMode == .auto
    }
}

struct OpenAIWebCodexResult {
    let usage: UsageSnapshot
    let credits: CreditsSnapshot?
    let dashboard: OpenAIDashboardSnapshot
}

enum OpenAIWebCodexError: LocalizedError, Equatable {
    case missingUsage
    case policyRejected(CodexDashboardAuthorityDecision)
    case timedOut(seconds: TimeInterval)

    var errorDescription: String? {
        switch self {
        case .missingUsage:
            return "OpenAI web dashboard did not include usage limits."
        case let .timedOut(seconds):
            return "OpenAI web dashboard fetch timed out after \(seconds.formatted()) seconds."
        case let .policyRejected(decision):
            switch decision.reason {
            case let .wrongEmail(expected, actual):
                var details: [String] = []
                if let expected {
                    details.append("expected \(expected)")
                }
                if let actual {
                    details.append("got \(actual)")
                }
                if details.isEmpty {
                    return "OpenAI web dashboard belonged to the wrong account."
                }
                return "OpenAI web dashboard belonged to the wrong account (\(details.joined(separator: ", ")))."
            case .unresolvedWithoutTrustedEvidence:
                return "Active Codex identity is unresolved and no trusted auth-backed continuity exists."
            case .providerAccountMissingScopedEmail:
                return "Active Codex provider account is missing its scoped email, " +
                    "so dashboard ownership cannot be proven."
            case .providerAccountLacksExactOwnershipProof:
                return "OpenAI web dashboard could not be proven to belong to the active provider account."
            case .missingDashboardSignedInEmail:
                return "OpenAI web dashboard did not expose a signed-in email."
            case let .sameEmailAmbiguity(email):
                return "OpenAI web dashboard email \(email) is ambiguous across multiple known owners."
            default:
                return "OpenAI web dashboard was rejected by Codex dashboard authority."
            }
        }
    }
}

extension CodexWebDashboardStrategy {
    @MainActor
    private static func fetchOpenAIWebCodex(
        context: ProviderFetchContext, deadline: Date) async throws -> OpenAIWebCodexResult
    {
        // Provider-specific by design: The Codex dashboard strategy logs its OpenAI web integration separately.
        let logger = CodexBarLog.logger(LogCategories.provider(.openai, scope: "web"))
        let log: @MainActor (String) -> Void = { [verbose = context.verbose] line in
            if verbose {
                logger.verbose(line)
            }
        }
        do {
            return try await self.fetchOpenAIWebDashboard(
                context: context, deadline: deadline, preferCachedCookieHeader: true, logger: log)
        } catch {
            guard Self.shouldRetryWithFreshBrowserImport(after: error) else {
                throw error
            }
            _ = try OpenAIDashboardBrowserCookieImporter.remainingTimeout(until: deadline)
            log("Retrying OpenAI web dashboard with a fresh browser cookie import.")
            return try await self.fetchOpenAIWebDashboard(
                context: context, deadline: deadline, preferCachedCookieHeader: false, logger: log)
        }
    }

    nonisolated static func shouldRetryWithFreshBrowserImport(after error: Error) -> Bool {
        if case OpenAIDashboardFetcher.FetchError.noDashboardData = error { return true }
        return error as? OpenAIWebCodexError == .missingUsage
    }

    @MainActor
    static func makeAuthorizedDashboardResult(
        dashboard: OpenAIDashboardSnapshot,
        context: ProviderFetchContext,
        routingTargetEmail: String?) throws -> OpenAIWebCodexResult
    {
        let input = CodexCLIDashboardAuthorityContext.makeLiveWebInput(
            dashboard: dashboard,
            context: context,
            routingTargetEmail: routingTargetEmail)
        let decision = CodexDashboardAuthority.evaluate(input)

        if decision.cleanup.contains(.dashboardCache) {
            OpenAIDashboardCacheStore.clear()
        }
        switch decision.disposition {
        case .attach:
            let attachedAccountEmail = CodexCLIDashboardAuthorityContext.attachmentEmail(from: input)
            let credits = dashboard.toCreditsSnapshot()
            let usage = dashboard.toUsageSnapshot(provider: .codex, accountEmail: attachedAccountEmail)
                ?? Self.makeCreditsOnlyUsageSnapshot(
                    dashboard: dashboard,
                    attachedAccountEmail: attachedAccountEmail,
                    credits: credits)
            guard let usage else {
                throw OpenAIWebCodexError.missingUsage
            }
            if let attachedAccountEmail {
                OpenAIDashboardCacheStore.save(OpenAIDashboardCache(
                    accountEmail: attachedAccountEmail,
                    snapshot: dashboard))
            }
            return OpenAIWebCodexResult(
                usage: CodexExtraUsageCost.attaching(to: usage, credits: credits),
                credits: credits,
                dashboard: dashboard)
        case .displayOnly:
            throw CodexDashboardPolicyError.displayOnly(decision)
        case .failClosed:
            throw OpenAIWebCodexError.policyRejected(decision)
        }
    }

    private static func makeCreditsOnlyUsageSnapshot(
        dashboard: OpenAIDashboardSnapshot,
        attachedAccountEmail: String?,
        credits: CreditsSnapshot?) -> UsageSnapshot?
    {
        guard credits != nil else { return nil }
        return UsageSnapshot(
            primary: nil,
            secondary: nil,
            tertiary: nil,
            updatedAt: dashboard.updatedAt,
            identity: ProviderIdentitySnapshot(
                providerID: .codex,
                accountEmail: attachedAccountEmail ?? dashboard.signedInEmail,
                accountOrganization: nil,
                loginMethod: dashboard.accountPlan))
    }

    @MainActor
    private static func fetchOpenAIWebDashboard(
        context: ProviderFetchContext,
        deadline: Date,
        preferCachedCookieHeader: Bool,
        logger: @MainActor @escaping (String) -> Void) async throws -> OpenAIWebCodexResult
    {
        let auth = context.fetcher.loadAuthBackedCodexAccount()
        let routingTargetEmail = auth.email?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cacheScope = context.settings?.codex?.openAIWebCacheScope

        let importResult = try await OpenAIDashboardBrowserCookieImporter(browserDetection: context.browserDetection)
            .importBestCookies(
                intoAccountEmail: routingTargetEmail,
                allowAnyAccount: routingTargetEmail == nil,
                preferCachedCookieHeader: preferCachedCookieHeader,
                cacheScope: cacheScope,
                deadline: deadline,
                logger: logger)
        let effectiveEmail = routingTargetEmail ?? importResult.signedInEmail?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let dashboard = try await OpenAIDashboardFetcher().loadLatestDashboard(
            accountEmail: effectiveEmail,
            cacheScope: cacheScope,
            logger: logger,
            debugDumpHTML: context.webDebugDumpHTML,
            timeout: OpenAIDashboardBrowserCookieImporter.remainingTimeout(until: deadline))
        try Task.checkCancellation()
        let remainingTimeout = OpenAIDashboardFetcher.remainingTimeout(until: deadline)
        let subscriptionResult: OpenAISubscriptionFetchResult = if remainingTimeout > 0 {
            await OpenAIDashboardFetcher().fetchSubscriptionMetadata(
                accountEmail: effectiveEmail,
                accountID: dashboard.accountID,
                cacheScope: cacheScope,
                logger: logger,
                timeout: min(8, remainingTimeout))
        } else {
            .unavailable
        }
        try Task.checkCancellation()
        return try self.makeAuthorizedDashboardResult(
            dashboard: Self.dashboardByMergingSubscriptionMetadata(
                dashboard,
                result: subscriptionResult),
            context: context,
            routingTargetEmail: routingTargetEmail)
    }

    static func dashboardByMergingSubscriptionMetadata(
        _ dashboard: OpenAIDashboardSnapshot,
        result: OpenAISubscriptionFetchResult) -> OpenAIDashboardSnapshot
    {
        guard result.succeeded else { return dashboard }
        return dashboard.withSubscriptionMetadata(result.metadata)
    }
}
#else
public struct CodexWebDashboardStrategy: ProviderFetchStrategy {
    public let id: String = "codex.web.dashboard"
    public let kind: ProviderFetchKind = .webDashboard

    public init() {}

    public func isAvailable(_: ProviderFetchContext) async -> Bool {
        false
    }

    public func fetch(_: ProviderFetchContext) async throws -> ProviderFetchResult {
        throw ProviderFetchError.noAvailableStrategy(.codex)
    }
}
#endif
