import CodexBarCore
import Foundation

extension AntigravityQuotaFamilyVisibility {
    static func singleFamily(for title: String) -> (name: String, tag: String)? {
        switch title {
        case "Claude 5-hour", "Claude weekly": ("Claude", "C")
        case "GPT 5-hour", "GPT weekly": ("GPT", "GPT")
        default: nil
        }
    }

    static func localizedTitle(_ title: String) -> String {
        guard let family = self.singleFamily(for: title) else { return L(title) }
        // All catalogs keep the model names verbatim. Reuse the localized cadence and word order.
        let template = title.hasSuffix("weekly") ? L("Claude/GPT weekly") : L("Claude/GPT 5-hour")
        return template.replacingOccurrences(of: "Claude/GPT", with: family.name)
    }
}

struct AntigravityProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .antigravity
    let supportsLoginFlow = true

    @MainActor
    func settingsActions(context: ProviderSettingsContext) -> [ProviderSettingsActionsDescriptor] {
        guard context.settings.antigravityUsageDataSource == .auto else { return [] }
        let id = "antigravity-cli-login"
        return [ProviderSettingsActionsDescriptor(
            id: id,
            title: "Login with Google",
            subtitle: L("antigravity_cli_run_command", "agy login"),
            actions: [ProviderSettingsActionDescriptor(
                id: id,
                title: "Open Terminal",
                style: .bordered,
                isVisible: nil,
                perform: {
                    guard context.settings.antigravityUsageDataSource == .auto else { return }
                    await context.runLoginFlow()
                })],
            isVisible: nil)]
    }

    @MainActor
    func loginMenuAction(context: ProviderMenuLoginContext) -> (label: String, action: MenuDescriptor.MenuAction)? {
        guard context.settings.antigravityUsageDataSource == .auto else {
            return (L("Usage source") + "…", .providerSettings(.antigravity))
        }
        return (L("Login with Google") + " (agy login)…", .switchAccount(.antigravity))
    }

    @MainActor
    func runLoginFlow(context: ProviderLoginContext) async -> Bool {
        let controller = context.controller
        defer { controller.loginPhase = .idle }
        guard controller.settings.antigravityUsageDataSource == .auto else { return false }
        let command = await Self.loginCommand(environment: controller.store.environmentBase)
        guard !Task.isCancelled, controller.settings.antigravityUsageDataSource == .auto else { return false }
        guard let command else {
            controller.presentLoginAlert(title: "Login failed", message: "antigravity_cli_install")
            return false
        }
        if await TerminalLauncher().launch(controller.settings.terminalApp, command: command) == .failed {
            controller.presentLoginAlert(title: "Login failed", message: L("antigravity_cli_run_command", "agy login"))
        }
        // The terminal owns sign-in. Only a subsequent usage refresh can confirm success.
        return false
    }

    @concurrent
    static func loginCommand(environment: [String: String]) async -> String? {
        guard let path = BinaryLocator.resolveAntigravityBinary(env: environment),
              path.hasPrefix("/"), path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let quoted = path.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(quoted)' login"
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
                    "Auto runs agy usage --json (v1.5.22 or later), then reads a configured statusLine snapshot, " +
                    "then counts offline conversations. Live quota follows agy’s own login; " +
                    "saved Google accounts are no longer used.",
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
            subtitle: "Optional. Select each profile's Gemini folder (usually .gemini; for T3 Code, " +
                "the profile folder containing antigravity-acp) to combine local token and cost history. " +
                "The primary home is always included. Does not change sign-in or quotas.",
            binding: context.binding(\.antigravityAdditionalProfileHomes))]
    }
}
