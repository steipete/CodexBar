struct AntigravityCLIReportFetchStrategy: ProviderFetchStrategy {
    let id = "antigravity.cli-report"
    let kind = ProviderFetchKind.cli

    func isAvailable(_: ProviderFetchContext) async -> Bool {
        true // Report a missing CLI to users who explicitly selected this source.
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        guard let binary = BinaryLocator.resolveAntigravityBinary(env: context.env) else {
            throw AntigravityStatusProbeError.cliReportFailed(.executableNotFound)
        }
        let usage = try await AntigravityCLIHTTPSFetchStrategy.fetchReportSnapshot(
            binary: binary,
            environment: context.env)
        return self.makeResult(usage: usage, sourceLabel: AntigravityUsageDataSource.officialCLI.sourceLabel)
    }

    func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool {
        false
    }
}
