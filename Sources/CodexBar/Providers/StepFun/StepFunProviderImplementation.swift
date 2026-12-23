import CodexBarCore
import Foundation

struct StepFunProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .stepfun

    @MainActor
    func presentation(context _: ProviderPresentationContext) -> ProviderPresentation {
        ProviderPresentation { _ in "web" }
    }

    @MainActor
    func isAvailable(context: ProviderAvailabilityContext) -> Bool {
        let settings = context.settings.stepfunSettingsSnapshot(tokenOverride: nil)
        guard settings.cookieSource != .off else { return false }
        if settings.cookieSource == .manual {
            return !StepFunTokenNormalizer.normalize(settings.manualToken).isEmpty
        }
        return (!settings.username.isEmpty && !settings.password.isEmpty)
            || CookieHeaderCache.load(provider: .stepfun, scope: settings.cacheScope) != nil
            || (StepFunSettingsReader.username(environment: context.environment) != nil
                && StepFunSettingsReader.password(environment: context.environment) != nil)
            || StepFunSettingsReader.token(environment: context.environment) != nil
    }

    @MainActor
    func settingsSnapshot(context: ProviderSettingsSnapshotContext) -> ProviderSettingsSnapshotContribution? {
        .stepfun(context.settings.stepfunSettingsSnapshot(tokenOverride: context.tokenOverride))
    }

    @MainActor
    func tokenAccountsVisibility(context: ProviderSettingsContext, support: TokenAccountSupport) -> Bool {
        guard support.requiresManualCookieSource else { return true }
        if !context.settings.tokenAccounts(for: context.provider).isEmpty { return true }
        return context.settings.stepfunCookieSource == .manual
    }

    @MainActor
    func applyTokenAccountCookieSource(settings: SettingsStore) {
        if settings.stepfunCookieSource != .manual {
            settings.stepfunCookieSource = .manual
        }
    }

    // MARK: - Settings Pickers

    @MainActor
    func settingsPickers(context: ProviderSettingsContext) -> [ProviderSettingsPickerDescriptor] {
        [
            ProviderSettingsPickerDescriptor(
                id: "stepfun-region",
                title: "Gateway region",
                subtitle: "Use international or China mainland console gateways for quota fetches.",
                binding: context.rawValueBinding(\.stepfunRegion, fallback: .chinaMainland),
                options: StepFunRegion.allCases.map {
                    let name = $0 == .international ? L("International") : L("China mainland")
                    return ProviderSettingsPickerOption(
                        id: $0.rawValue, title: "\(name) (\($0.host))", localizesTitle: false)
                },
                isVisible: nil,
                onChange: nil),
            ProviderCookieSourceUI.picker(
                id: "stepfun-cookie-source",
                context: context,
                source: \.stepfunCookieSource,
                allowsOff: true,
                subtitles: {
                    .init(
                        auto: L("Uses username + password to login and obtain an %@ automatically.", "Oasis-Token"),
                        manual: L("Manually paste an %@ from a browser session.", "Oasis-Token"),
                        off: L("%@ authentication is disabled.", "StepFun"))
                },
                title: "Auth source",
                trailingText: {
                    ProviderCookieSourceUI.cachedTrailingText(
                        provider: .stepfun,
                        scope: context.settings.stepfunSettingsSnapshot(tokenOverride: nil).cacheScope)
                }),
        ]
    }

    // MARK: - Settings Fields

    @MainActor
    func settingsFields(context: ProviderSettingsContext) -> [ProviderSettingsFieldDescriptor] {
        [
            ProviderSettingsFieldDescriptor(
                id: "stepfun-username",
                title: "Username",
                subtitle: "StepFun platform account (phone number or email).",
                kind: .plain,
                placeholder: "user@example.com",
                binding: context.binding(\.stepfunUsername),
                actions: [],
                isVisible: { context.settings.stepfunCookieSource != .manual }),
            ProviderSettingsFieldDescriptor(
                id: "stepfun-password",
                title: "Password",
                subtitle: "Your StepFun platform password. Used to login and obtain a session token.",
                kind: .secure,
                placeholder: "Password",
                binding: context.binding(\.stepfunPassword),
                actions: [],
                isVisible: { context.settings.stepfunCookieSource != .manual }),
            ProviderSettingsFieldDescriptor(
                id: "stepfun-token",
                title: "Oasis-Token",
                subtitle: L("Paste the %@ value or a full Cookie header.", "Oasis-Token"),
                kind: .secure,
                placeholder: "Oasis-Token=…",
                binding: context.binding(\.stepfunToken),
                actions: [
                    ProviderSettingsActionDescriptor.openURL(
                        id: "stepfun-open-platform",
                        title: "Open StepFun Platform",
                        url: context.settings.stepfunRegion.dashboardURL),
                ],
                isVisible: { context.settings.stepfunCookieSource == .manual }),
        ]
    }
}
