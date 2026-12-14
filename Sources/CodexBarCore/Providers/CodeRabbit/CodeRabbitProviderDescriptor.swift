import Foundation

public enum CodeRabbitProviderDescriptor {
    public static let descriptor = Self.spec.makeDescriptor(
        fetchPlan: ProviderFetchPlan(
            sourceModes: [.auto, .cli],
            pipeline: ProviderFetchPipeline(resolveStrategies: { context in
                context.sourceMode == .auto || context.sourceMode == .cli ? [CodeRabbitCLIFetchStrategy()] : []
            })))

    private static let displayName = "CodeRabbit"
    private static let spec = PluginProviderSpec(
        id: .coderabbit,
        displayName: Self.displayName,
        sessionLabel: "Reviews",
        weeklyLabel: "Billing",
        creditsHint: "Review count and billing period from CodeRabbit.",
        dashboardURL: "https://app.coderabbit.ai",
        statusLinkURL: "https://status.coderabbit.ai",
        color: ProviderColor(hex: 0xFF5C35),
        confetti: [0xFF5C35, 0xFFA07A, 0x1A1A24],
        noDataMessage: "\(Self.displayName) cost summary is not supported.",
        menuBarMetrics: .automaticOnly)
}

struct CodeRabbitCLIFetchStrategy: ProviderFetchStrategy {
    let id: String = "coderabbit.cli"
    let kind: ProviderFetchKind = .cli

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        CodeRabbitCLIProbe.executable(
            environment: context.env,
            loginPATH: LoginShellPathCache.shared.current) != nil
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let snapshot = try await CodeRabbitCLIProbe().fetch(environment: context.env)
        return self.makeResult(
            usage: snapshot.toUsageSnapshot(),
            sourceLabel: "cli")
    }
}
