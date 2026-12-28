import Foundation

public enum AsideProviderDescriptor {
    public static let descriptor = ProviderDescriptor(
        id: .aside_cli,
        menuBarMetrics: ProviderMenuBarMetricCapabilities(supported: [.automatic, .primary]),
        metadata: ProviderMetadata(
            id: .aside_cli,
            displayName: "Aside",
            sessionLabel: "Weekly",
            weeklyLabel: "Weekly",
            opusLabel: nil,
            supportsOpus: false,
            supportsCredits: false,
            creditsHint: "",
            toggleTitle: "Show Aside usage",
            cliName: "aside_cli",
            defaultEnabled: false,
            widgetSelectable: false,
            dashboardURL: nil,
            statusPageURL: nil),
        branding: ProviderBranding(
            iconStyle: .init(provider: .aside_cli),
            iconResourceName: "ProviderIcon-aside_cli",
            color: ProviderColor(hex: 0x6266CF),
            confettiPalette: [.init(hex: 0x6266CF), .init(hex: 0xA5B4FC), .init(hex: 0xDDD6FE)]),
        tokenCost: ProviderTokenCostConfig(
            supportsTokenCost: false,
            noDataMessage: { "The Aside CLI reports credits only." }),
        pace: .init(primary: .weekly),
        // A plan name cannot distinguish two accounts on the same tier.
        history: .init(alwaysTracksPlanUtilization: false, requiresSnapshotIdentity: true),
        presentation: ProviderUsagePresentation(
            optionalDetails: .init(hiddenTitlesWithoutOptionalUsage: [AsideCLIUsage.creditTitle])),
        fetchPlan: ProviderFetchPlan(
            sourceModes: [.auto, .cli],
            pipeline: ProviderFetchPipeline(resolveStrategies: { context in
                context.sourceMode == .auto || context.sourceMode == .cli ? [AsideCLIFetchStrategy()] : []
            })),
        cli: ProviderCLIConfig(name: "aside_cli", versionDetector: nil))
}

struct AsideCLIFetchStrategy: ProviderFetchStrategy {
    let id = "aside_cli.cli"
    let kind: ProviderFetchKind = .cli

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        guard !KeychainAccessGate.isDisabled else { throw AsideCLIError.disabled }
        let tool = CLITool(name: "aside", overrideKey: "ASIDE_CLI_PATH")
        if let path = context.env[tool.overrideKey],
           !path.hasPrefix("/") || !FileManager.default.isExecutableProgram(atPath: path)
        {
            throw SubprocessRunnerError.binaryNotFound("aside")
        }
        guard let binary = BinaryLocator.resolve(tool, env: context.env) else {
            throw SubprocessRunnerError.binaryNotFound("aside")
        }
        let usage = try await AsideCLIUsage.fetch(binary: binary, environment: context.env)
        return self.makeResult(usage: usage, sourceLabel: "cli")
    }
}
