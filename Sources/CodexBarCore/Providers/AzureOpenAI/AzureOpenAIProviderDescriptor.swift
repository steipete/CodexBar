import Foundation

public enum AzureOpenAIProviderDescriptor {
    public static let descriptor = Self.spec.makeDescriptor(
        credentials: Self.credentials,
        fetchPlan: ProviderFetchPlan(
            sourceModes: [.auto, .api],
            pipeline: ProviderFetchPipeline(resolveStrategies: { _ in [AzureOpenAIAPIFetchStrategy()] })))

    private static let credentials = ProviderCredentialAdapter.apiKey(
        environmentKey: AzureOpenAISettingsReader.apiKeyEnvironmentKey,
        apiKeyDebugLabel: AzureOpenAISettingsReader.apiKeyEnvironmentKey,
        additionalProjections: [
            .enterpriseHost(AzureOpenAISettingsReader.endpointEnvironmentKey),
            .workspaceID(AzureOpenAISettingsReader.deploymentNameEnvironmentKey),
            ProviderCredentialEnvironmentProjection(
                key: AzureOpenAISettingsReader.apiVersionEnvironmentKey,
                value: { $0.sanitizedAzureOpenAIAPIVersion }),
        ],
        resolve: AzureOpenAISettingsReader.apiKey,
        missingCredentialMessage: { _ in AzureOpenAISettingsError.missingAPIKey.errorDescription })

    private static let displayName = "Azure OpenAI"
    private static let spec = PluginProviderSpec(
        id: .azureopenai,
        displayName: Self.displayName,
        sessionLabel: "Status",
        weeklyLabel: "Deployment",
        toggleTitle: "Show \(Self.displayName) status",
        cliName: "azure-openai",
        dashboardURL: "https://ai.azure.com",
        statusLinkURL: "https://azure.status.microsoft/en-us/status",
        // Provider-specific by design: Azure OpenAI deliberately shares OpenAI's icon rendering style.
        icon: (style: .init(provider: .openai), resourceName: "ProviderIcon-codex"),
        color: ProviderColor(hex: 0x0078D4),
        confetti: [0x0078D4, 0x50E6FF, 0xFFFFFF],
        noDataMessage: "\(Self.displayName) usage history is not exposed by the deployment validation probe.",
        config: ProviderConfigCapabilities(workspaceIDValidationOrder: 0, supportsEnterpriseHost: true),
        presentation: ProviderUsagePresentation(menu: ProviderMenuDescriptorPresentation(
            primaryDescriptionIsDetail: { _ in true })),
        aliases: ["azureopenai", "aoai"],
        setup: ProviderSetup(routes: [.init(
            id: "deployment-api-key",
            method: .apiKey,
            platforms: [.macOS, .linux],
            requiredInputs: [
                .init(
                    id: "api-key",
                    configFields: ["apiKey"],
                    environmentVariables: [AzureOpenAISettingsReader.apiKeyEnvironmentKey]),
                .init(
                    id: "endpoint",
                    configFields: ["enterpriseHost"],
                    environmentVariables: [AzureOpenAISettingsReader.endpointEnvironmentKey]),
                .init(
                    id: "deployment",
                    configFields: ["workspaceID"],
                    environmentVariables: [AzureOpenAISettingsReader.deploymentNameEnvironmentKey]),
            ],
            hint: "Supply a key, HTTPS resource endpoint, and deployment name. API version is optional. " +
                "A usage refresh sends a potentially billable validation request, not a usage-history query.")]))
}

struct AzureOpenAIAPIFetchStrategy: ProviderFetchStrategy {
    let id: String = "azureopenai.api"
    let kind: ProviderFetchKind = .apiToken

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        guard let apiKey = ProviderTokenResolver.token(for: .azureopenai, environment: context.env) else {
            throw AzureOpenAIUsageError.missingAPIKey
        }
        try AzureOpenAISettingsReader.validateEndpointOverrides(environment: context.env)
        guard let endpoint = AzureOpenAISettingsReader.endpoint(environment: context.env) else {
            throw AzureOpenAIUsageError.missingEndpoint
        }
        guard let deploymentName = AzureOpenAISettingsReader.deploymentName(environment: context.env) else {
            throw AzureOpenAIUsageError.missingDeploymentName
        }

        let usage = try await AzureOpenAIUsageFetcher.fetchUsage(
            apiKey: apiKey,
            endpoint: endpoint,
            deploymentName: deploymentName,
            apiVersion: AzureOpenAISettingsReader.apiVersion(environment: context.env))
        return self.makeResult(
            usage: usage.toUsageSnapshot(),
            sourceLabel: "deployment")
    }
}

extension ProviderConfig {
    /// Nil inherits AZURE_OPENAI_API_VERSION, falling back to AzureOpenAISettingsReader.defaultAPIVersion.
    public var azureOpenAIAPIVersion: String? {
        get { self.extensionValue(forKey: "azureOpenAIAPIVersion") }
        set { self.setExtensionValue(newValue, forKey: "azureOpenAIAPIVersion") }
    }

    public var sanitizedAzureOpenAIAPIVersion: String? {
        SettingsValue.cleaned(self.azureOpenAIAPIVersion)
    }
}
