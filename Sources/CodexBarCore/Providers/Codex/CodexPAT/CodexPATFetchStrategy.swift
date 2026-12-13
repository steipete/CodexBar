import Foundation

struct CodexPATFetchStrategy: ProviderFetchStrategy {
    let id: String = "codex.pat"
    let kind: ProviderFetchKind = .apiToken

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        (try? CodexOAuthCredentialsStore.loadPAT(env: Self.credentialEnvironment(context.env))) != nil
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let credentialEnv = Self.credentialEnvironment(context.env)
        let credentials = try CodexOAuthCredentialsStore.loadPAT(env: credentialEnv)
        let fetched = try await CodexPATUsageFetcher.fetchUsage(
            credentials: credentials,
            cliVersion: Self.resolvedCLIVersion(context: context),
            env: credentialEnv)
        return try Self.makeResult(
            usageResponse: fetched.usage,
            whoami: fetched.whoami,
            updatedAt: Date())
    }

    func shouldFallback(on error: Error, context: ProviderFetchContext) -> Bool {
        context.sourceMode == .auto && CodexOAuthFetchError.allowsCredentialFallback(error)
    }

    /// PAT lives in the Codex CLI auth file. Managed-account `CODEX_HOME` isolation is for OAuth
    /// workspaces and must not hide that token, including the fail-closed dummy home used when a
    /// persisted managed account no longer exists. Profile homes keep a local PAT when present and
    /// otherwise fall through to ambient `~/.codex`.
    static func credentialEnvironment(_ env: [String: String]) -> [String: String] {
        guard let home = env["CODEX_HOME"] else { return env }
        if self.isManagedOrFailClosedCodexHome(home) {
            return self.ambientCredentialEnvironment(env)
        }
        if (try? CodexOAuthCredentialsStore.loadPAT(env: env)) != nil {
            return env
        }
        return self.ambientCredentialEnvironment(env)
    }

    private static func ambientCredentialEnvironment(_ env: [String: String]) -> [String: String] {
        var ambient = env
        // `loadPAT` only honors `CODEX_HOME`. Stripping a managed home without pointing at
        // `$HOME/.codex` falls through to the process user's real home, which hides a PAT
        // that tests (and some launchd/sudo environments) keep under a different HOME.
        if let home = env["HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines), !home.isEmpty {
            ambient["CODEX_HOME"] = URL(fileURLWithPath: home, isDirectory: true)
                .appendingPathComponent(".codex", isDirectory: true)
                .standardizedFileURL.path
        } else {
            ambient.removeValue(forKey: "CODEX_HOME")
        }
        return ambient
    }

    private static func isManagedOrFailClosedCodexHome(_ path: String) -> Bool {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        if (normalized as NSString).lastPathComponent == "managed-store-unreadable" {
            return true
        }
        return normalized.split(separator: "/").contains("managed-codex-homes")
    }

    private static func resolvedCLIVersion(context: ProviderFetchContext) -> String? {
        if let version = context.resolvedCLIVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
           !version.isEmpty
        {
            return version
        }
        return CodexProviderDescriptor.descriptor.cli.versionDetector?(context.browserDetection)
    }

    private static func makeResult(
        usageResponse: CodexUsageResponse,
        whoami: CodexPATWhoami?,
        updatedAt: Date) throws -> ProviderFetchResult
    {
        let credits = usageResponse.creditsSnapshot(updatedAt: updatedAt, includeCredits: true)
        let usage: UsageSnapshot
        if let reconciled = CodexReconciledState.fromPAT(
            response: usageResponse,
            whoami: whoami,
            updatedAt: updatedAt)
        {
            usage = reconciled.toUsageSnapshot().withDataConfidence(usageResponse.dataConfidence)
        } else {
            guard credits != nil else { throw UsageError.noRateLimitsFound }
            usage = UsageSnapshot(
                primary: nil,
                secondary: nil,
                updatedAt: updatedAt,
                identity: CodexReconciledState.patIdentity(response: usageResponse, whoami: whoami),
                planObservation: CodexReconciledState.patPlanObservation(
                    response: usageResponse,
                    whoami: whoami,
                    observedAt: updatedAt))
        }

        let strategy = Self()
        return ProviderFetchResult(
            usage: CodexExtraUsageCost.attaching(to: usage, credits: credits),
            credits: credits,
            dashboard: nil,
            sourceLabel: CodexUsageDataSource.pat.sourceLabel,
            strategyID: strategy.id,
            strategyKind: strategy.kind,
            codexResetCreditsAttempted: true)
    }
}

#if DEBUG
extension CodexPATFetchStrategy {
    static func _resolvedCLIVersionForTesting(context: ProviderFetchContext) -> String? {
        self.resolvedCLIVersion(context: context)
    }

    static func _credentialEnvironmentForTesting(_ env: [String: String]) -> [String: String] {
        self.credentialEnvironment(env)
    }

    static func _mapResultForTesting(
        _ data: Data,
        whoami: CodexPATWhoami? = nil) throws -> ProviderFetchResult
    {
        let usageResponse = try JSONDecoder().decode(CodexUsageResponse.self, from: data)
        return try self.makeResult(
            usageResponse: usageResponse,
            whoami: whoami,
            updatedAt: Date())
    }
}
#endif
