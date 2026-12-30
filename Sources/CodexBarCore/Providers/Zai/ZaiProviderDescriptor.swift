import Foundation

public enum ZaiProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.makeDescriptor()
    private static let credentials = ProviderCredentialAdapter.apiKey(
        environmentKey: ZaiSettingsReader.apiTokenKey,
        resolve: ZaiSettingsReader.apiToken,
        tokenAccountSupport: TokenAccountSupport(
            title: "API tokens",
            subtitle: "Stored in the CodexBar config file.",
            placeholder: "Paste token…",
            injection: .environment(key: ZaiSettingsReader.apiTokenKey),
            requiresManualCookieSource: false,
            cookieName: nil,
            showsTeamModeControls: true),
        authDetector: { environment, settings in
            let region = settings?.zai?.configuredAPIRegion
                ?? ZaiSettingsReader.inferredRegion(environment: environment)
            let token = ZaiSettingsReader.apiToken(for: region, environment: environment)
            return token == nil ? [] : ["api"]
        },
        usesRegion: true,
        configValidator: { config in
            var issues = ProviderCredentialAdapter.regionValidator(
                displayName: "z.ai",
                isValid: { ZaiAPIRegion(rawValue: $0) != nil })(config)
            if let accounts = config.tokenAccounts?.accounts,
               accounts.contains(where: {
                   ZaiUsageScope(account: $0) == .team &&
                       ($0.sanitizedOrganizationID == nil || $0.sanitizedWorkspaceID == nil)
               })
            {
                issues.append(CodexBarConfigIssue(
                    severity: .warning,
                    provider: .zai,
                    field: "tokenAccounts",
                    code: "zai_team_context_missing",
                    message: "z.ai Team mode requires both organizationID and workspaceID."))
            }
            return issues
        },
        missingCredentialMessage: { _ in ZaiSettingsError.missingToken.errorDescription },
        accountEnvironmentOverride: { environment, account in
            let team = ZaiUsageScope(account: account) == .team
            environment[ZaiSettingsReader.bigModelOrganizationKey] = team ? account.sanitizedOrganizationID : nil
            environment[ZaiSettingsReader.bigModelProjectKey] = team ? account.sanitizedWorkspaceID : nil
        })

    static func makeDescriptor() -> ProviderDescriptor {
        ProviderDescriptor(
            id: .zai,
            settingsSection: .init(ZaiProviderSettingsKey.self, credentialSettings: { context in
                let configuredRegion = context.config?.sanitizedRegion.flatMap(ZaiAPIRegion.init(rawValue:))
                return ZaiProviderSettings(configuredAPIRegion: configuredRegion, account: context.account)
            }),
            credentials: self.credentials,
            metadata: ProviderMetadata(
                id: .zai,
                displayName: "z.ai / GLM",
                sessionLabel: "5-hour",
                weeklyLabel: "Weekly",
                opusLabel: nil,
                supportsOpus: false,
                supportsCredits: false,
                creditsHint: "",
                toggleTitle: "Show z.ai / GLM usage",
                cliName: "zai",
                defaultEnabled: false,
                sharePlanLabels: ["free": "Free", "pro": "Pro", "max": "Max", "team": "Team"],
                dashboardURL: ZaiAPIRegion.global.dashboardURL.absoluteString,
                statusPageURL: nil),
            branding: ProviderBranding(
                iconStyle: .init(provider: .zai),
                iconResourceName: "ProviderIcon-zai",
                color: ProviderColor(red: 232 / 255, green: 90 / 255, blue: 106 / 255),
                confettiPalette: [
                    ProviderColor(hex: 0x126EF6),
                    ProviderColor(hex: 0x2D2D2D),
                    ProviderColor(hex: 0xDFE2E7),
                ]),
            tokenCost: ProviderTokenCostConfig(
                supportsTokenCost: false,
                noDataMessage: { "z.ai cost summary is not supported." }),
            pace: ProviderPaceCapability(
                resetWindowPace: .custom { window, _ in
                    Self.isMonthlyMCPWindow(window)
                },
                inferredMonthlyDuration: .custom(self.isMonthlyMCPWindow),
                primary: .exact(kind: .session, minutes: 5 * 60),
                secondary: .exact(kind: .weekly, minutes: 7 * 24 * 60),
                sessionPaceWindowRule: .windowDuration(minutes: 5 * 60)),
            presentation: ProviderUsagePresentation(
                extraRateWindowSelector: { snapshot in
                    (snapshot.extraRateWindows ?? []).filter { $0.id == "zai-mcp" }
                },
                menuBarBalanceDetailLabels: ["Account balance"],
                automaticSelectionPrioritizesExhaustedWindow: false,
                menuBarWindowResolver: { context in
                    guard context.metric == .automatic else { return .unhandled }
                    return .automaticCandidates([
                        context.snapshot.primary,
                        context.snapshot.secondary,
                    ].compactMap(\.self))
                },
                primaryBindingQuotaLanes: [.secondary],
                optionalDetails: ProviderOptionalDetailsPresentation(
                    costSummaryTitles: ["Hourly tokens", "Daily tokens"])),
            fetchPlan: self.fetchPlan(),
            cli: ProviderCLIConfig(
                name: "zai",
                aliases: ["z.ai"],
                versionDetector: nil))
    }

    private static func isMonthlyMCPWindow(_ window: RateWindow) -> Bool {
        window.windowMinutes == ProviderPaceCapability.monthlyWindowSentinelMinutes
            && window.resetDescription == "MCP"
    }

    private static func fetchPlan() -> ProviderFetchPlan {
        ProviderFetchPlan(
            sourceModes: [.auto, .api],
            pipeline: ProviderFetchPipeline(resolveStrategies: { _ in
                [ScriptFetchStrategy(
                    id: "zai.js",
                    provider: .zai,
                    bundledPlugin: "zai",
                    secretKey: ZaiSettingsReader.apiTokenKey,
                    sourceLabel: "api",
                    validateContext: { context in
                        let settings = context.settings?.zai
                        if let configuredRegion = settings?.configuredAPIRegion {
                            try ZaiSettingsReader.validateEndpointOverrides(
                                region: configuredRegion,
                                environment: context.env)
                        } else {
                            try ZaiSettingsReader.validateEndpointOverrides(environment: context.env)
                        }
                        if settings?.usageScope == .team,
                           settings?.teamContext == nil,
                           ZaiBigModelTeamContext(environment: context.env) == nil
                        {
                            throw ZaiProviderSettingsError.missingTeamContext
                        }
                    },
                    resolveValues: { context in
                        let settings = context.settings?.zai
                        let region = settings?.configuredAPIRegion
                            ?? ZaiSettingsReader.inferredRegion(environment: context.env)
                        guard let token = ZaiSettingsReader.apiToken(
                            for: region,
                            environment: context.env)
                        else { return nil }
                        var plainValues = [
                            "Z_AI_REGION": region.rawValue,
                            "Z_AI_USAGE_SCOPE": (settings?.usageScope ?? .personal).rawValue,
                            "Z_AI_QUOTA_ENDPOINT": ZaiEndpointRouter.resolveQuotaURL(
                                region: region,
                                environment: context.env).absoluteString,
                            "Z_AI_MODEL_USAGE_ENDPOINT": ZaiEndpointRouter.resolveModelUsageURL(
                                region: region,
                                environment: context.env).absoluteString,
                        ]
                        plainValues["Z_AI_BALANCE_ENDPOINT"] = ZaiEndpointRouter.resolveBalanceURL(
                            region: region, environment: context.env)?.absoluteString
                        if let team = settings?.teamContext ?? ZaiBigModelTeamContext(environment: context.env) {
                            plainValues["Z_AI_ORGANIZATION"] = team.organizationID
                            plainValues["Z_AI_PROJECT"] = team.projectID
                        }
                        return ScriptFetchStrategy.Values(
                            settings: plainValues,
                            secrets: [ZaiSettingsReader.apiTokenKey: token])
                    },
                    isEnabled: { _ in true })]
            }))
    }
}
