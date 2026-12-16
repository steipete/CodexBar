import CodexBarCore
import Foundation

struct AntigravityProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .antigravity
    let supportsLoginFlow = true

    @MainActor
    func settingsActions(context: ProviderSettingsContext) -> [ProviderSettingsActionsDescriptor] {
        guard context.settings.antigravityUsageDataSource == .auto else { return [] }
        let id = "antigravity-cli-login"
        return [ProviderSettingsActionsDescriptor(
            id: id,
            title: "Account",
            subtitle: context.statusText(id) ?? L("antigravity_cli_sign_in_hint"),
            actions: [ProviderSettingsActionDescriptor(
                id: id,
                title: "Login with Google",
                style: .bordered,
                isVisible: nil,
                perform: {
                    guard context.statusText(id) == nil else { return }
                    context.setStatusText(id, L("Waiting in browser…"))
                    defer { context.setStatusText(id, nil) }
                    await context.runLoginFlow()
                })],
            isVisible: nil)]
    }

    @MainActor
    func loginMenuAction(context: ProviderMenuLoginContext) -> (label: String, action: MenuDescriptor.MenuAction)? {
        guard context.settings.antigravityUsageDataSource == .auto else {
            return (L("Usage source") + "…", .providerSettings(.antigravity))
        }
        return (L("Login with Google") + "…", .switchAccount(.antigravity))
    }

    @MainActor
    func runLoginFlow(context: ProviderLoginContext) async -> Bool {
        let controller = context.controller
        controller.loginPhase = .waitingBrowser
        let outcome = await self.signIn(store: controller.store)
        controller.loginPhase = .idle
        guard !Task.isCancelled else { return false }
        let message: String
        switch outcome {
        case .signedIn, .cancelled:
            return false
        case .missingCLI, .requiresUpdate:
            message = L("antigravity_cli_install")
        case .timedOut:
            message = L("The browser login did not complete in time. Try Antigravity login again.")
        case .failed:
            message = L("antigravity_cli_run_command", "agy login")
        case .unverified:
            message = L("antigravity_cli_run_command", "agy login --status")
        }
        controller.presentLoginAlert(title: "Antigravity login failed", message: message)
        return false
    }

    @MainActor
    func signIn(store: UsageStore) async -> AntigravityCLILogin.Outcome {
        guard store.settings.antigravityUsageDataSource == .auto else { return .cancelled }
        let environment = store.makeFetchContext(provider: .antigravity, override: nil).env
        let outcome = await AntigravityCLILogin.run(environment: environment)
        guard !Task.isCancelled, store.settings.antigravityUsageDataSource == .auto else { return .cancelled }
        if outcome == .signedIn {
            await store.refreshProvider(.antigravity, allowDisabled: true)
        }
        return outcome
    }

    @MainActor
    func presentation(context _: ProviderPresentationContext) -> ProviderPresentation {
        ProviderPresentation(showsVersionInSettings: false) { context in
            context.store.sourceLabel(for: context.provider)
        }
    }

    @MainActor
    func defaultSourceLabel(context: ProviderSourceLabelContext) -> String? {
        context.settings.antigravityUsageDataSource.rawValue
    }

    @MainActor
    func sourceMode(context: ProviderSourceModeContext) -> ProviderSourceMode {
        switch context.settings.antigravityUsageDataSource {
        case .auto: .auto
        case .statusline: .statusline
        }
    }

    @MainActor
    func settingsToggles(context: ProviderSettingsContext) -> [ProviderSettingsToggleDescriptor] {
        [
            ProviderSettingsToggleDescriptor(
                id: "antigravity-prioritize-exhausted-quotas",
                title: "Prioritize exhausted quotas",
                subtitle: "Optional. In Automatic mode, let exhausted five-hour or weekly lanes outrank " +
                    "still-usable model families. Applies to the menu bar and Overview ranking.",
                binding: context.binding(\.antigravityPrioritizeExhaustedQuotas),
                statusText: nil,
                actions: [],
                isVisible: nil,
                onChange: nil,
                onAppDidBecomeActive: nil,
                onAppearWhenEnabled: nil),
        ]
    }

    @MainActor
    func settingsPickers(context: ProviderSettingsContext) -> [ProviderSettingsPickerDescriptor] {
        [
            ProviderSettingsPickerDescriptor(
                id: "antigravity-usage-source",
                title: "Usage source",
                subtitle: context.settings.antigravityUsageDataSource == .statusline ?
                    "Set agy’s statusLine command to codexbar antigravity-statusline. " +
                    "The menu shows the last quota received from the CLI." :
                    L("antigravity_cli_auto_hint"),
                binding: context.rawValueBinding(\.antigravityUsageDataSource, fallback: .auto),
                options: AntigravityUsageDataSource.allCases.map {
                    ProviderSettingsPickerOption(id: $0.rawValue, title: $0.displayName)
                },
                isVisible: nil,
                onChange: nil,
                trailingText: {
                    guard context.settings.antigravityUsageDataSource == .auto else { return nil }
                    let label = context.store.sourceLabel(for: .antigravity)
                    return label == "auto" ? nil : label
                }),
        ]
    }

    @MainActor
    func settingsDirectoryLists(context: ProviderSettingsContext) -> [ProviderSettingsDirectoryListDescriptor] {
        [ProviderSettingsDirectoryListDescriptor(
            id: "antigravity-profile-homes",
            title: "Additional Gemini profile homes",
            subtitle: "Optional. Select each profile's .gemini folder to combine local token and cost history. " +
                "The primary home is always included. Does not change sign-in or quotas.",
            binding: context.binding(\.antigravityAdditionalProfileHomes))]
    }
}
