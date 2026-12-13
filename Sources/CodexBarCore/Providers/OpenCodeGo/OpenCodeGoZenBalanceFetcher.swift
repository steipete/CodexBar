import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension OpenCodeGoUsageFetcher {
    static let optionalZenBalanceTimeout: TimeInterval = 5
    static let optionalZenBalanceStartDelay: Duration = .milliseconds(25)
    static let optionalZenBalanceJoinGrace: Duration = .milliseconds(250)

    public static func zenDashboardURL(workspaceID raw: String?) -> URL {
        guard let workspaceID = OpenCodeWebParsing.normalizeWorkspaceID(raw),
              let url = URL(string: "https://opencode.ai/workspace/\(workspaceID)")
        else {
            return URL(string: "https://opencode.ai")!
        }
        return url
    }

    static func completedOptionalZenBalance(
        from task: Task<Double?, Error>,
        timeout: Duration? = Self.optionalZenBalanceJoinGrace) async throws -> Double?
    {
        do {
            return try await self.completedZenBalance(from: task, timeout: timeout)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    /// The optional balance join bound, measured from when the balance task was created so a slow
    /// subscription cannot stack a second full wait on top of the balance request. The app's short
    /// grace is unchanged; only completeness reads use the optional-balance timeout.
    static func optionalZenBalanceJoinTimeout(
        since startedAt: ContinuousClock.Instant,
        waitForZenBalance: Bool,
        now: ContinuousClock.Instant = ContinuousClock.now) -> Duration
    {
        guard waitForZenBalance else { return self.optionalZenBalanceJoinGrace }
        let elapsed = startedAt.duration(to: now)
        let remaining = Duration.seconds(Self.optionalZenBalanceTimeout) - elapsed
        return max(Duration.zero, remaining)
    }

    static func completedZenBalance(
        from task: Task<Double?, Error>,
        timeout: Duration?) async throws -> Double?
    {
        switch await BoundedTaskJoin(sourceTask: task).value(joinGrace: timeout) {
        case let .value(value): value
        case .timedOut: nil
        case let .failure(error): throw error
        }
    }

    static func fetchZenBalance(_ request: ZenBalanceRequest) async throws -> Double? {
        try await OpenCodeLegacyFallback.fetch(
            cookieHeader: request.cookieHeader,
            isUsableLegacyValue: { $0 != nil },
            console: {
                let text = try await self.fetchConsoleText(
                    url: self.consoleBillingStatusURL,
                    workspaceID: request.workspaceID,
                    cookieHeader: request.cookieHeader,
                    timeout: request.timeout,
                    session: request.session)
                return try OpenCodeGoZenBalanceParser.parseConsoleBillingStatus(text: text)
            },
            legacy: {
                let text = try await self.fetchPageText(
                    url: self.zenDashboardURL(workspaceID: request.workspaceID),
                    cookieHeader: request.cookieHeader,
                    timeout: request.timeout,
                    session: request.session)
                if let balance = OpenCodeGoZenBalanceParser.parse(text: text) {
                    return balance
                }
                let billingText = try await self.fetchZenBillingText(request)
                return OpenCodeGoZenBalanceParser.parseBillingServerResponse(text: billingText)
            })
    }
}
