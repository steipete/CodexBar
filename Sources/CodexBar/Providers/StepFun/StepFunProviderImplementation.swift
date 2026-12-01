import AppKit
import CodexBarCore
import Foundation

struct StepFunProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .stepfun
    let supportsLoginFlow: Bool = true

    @MainActor
    func presentation(context _: ProviderPresentationContext) -> ProviderPresentation {
        ProviderPresentation { _ in "web" }
    }

    @MainActor
    func observeSettings(_ settings: SettingsStore) {
        _ = settings.stepfunCookieSource
        _ = settings.stepfunUsername
        _ = settings.stepfunPassword
        _ = settings.stepfunToken
        _ = settings.stepfunRegion
    }

    @MainActor
    func isAvailable(context: ProviderAvailabilityContext) -> Bool {
        switch context.settings.stepfunCookieSource {
        case .off:
            false
        case .manual:
            !context.settings.stepfunSettingsSnapshot(tokenOverride: nil).manualToken.isEmpty
        case .auto:
            // Auto can recover from environment credentials or a validated browser session.
            true
        }
    }

    @MainActor
    func settingsSnapshot(context: ProviderSettingsSnapshotContext) -> ProviderSettingsSnapshotContribution? {
        .stepfun(context.settings.stepfunSettingsSnapshot(tokenOverride: context.tokenOverride))
    }

    @MainActor
    func runLoginFlow(context: ProviderLoginContext) async -> Bool {
        NSWorkspace.shared.open(context.controller.settings.stepfunRegion.dashboardURL)
        return false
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
                title: "Region",
                subtitle: "",
                binding: context.rawValueBinding(\.stepfunRegion, fallback: .chinaMainland),
                options: StepFunRegion.allCases.map { .init(id: $0.rawValue, title: $0.displayName) },
                isVisible: nil,
                onChange: nil),
            ProviderCookieSourceUI.picker(
                id: "stepfun-cookie-source",
                context: context,
                source: \.stepfunCookieSource,
                allowsOff: true,
                subtitles: {
                    .init(
                        auto: L("Automatically imports browser session cookie."),
                        manual: L("Manually paste an %@ from a browser session.", "Oasis-Token"),
                        off: L("%@ authentication is disabled.", "StepFun"))
                },
                title: "Auth source",
                trailingText: {
                    ProviderCookieSourceUI.cachedTrailingText(
                        provider: .stepfun,
                        scope: context.settings.stepfunRegion.cookieCacheScope)
                }),
        ]
    }

    // MARK: - Settings Actions

    @MainActor
    func settingsActions(context: ProviderSettingsContext) -> [ProviderSettingsActionsDescriptor] {
        [
            ProviderSettingsActionsDescriptor(
                id: "stepfun-web-login",
                title: L("Open StepFun Platform"),
                subtitle: L("Automatically imports browser session cookie."),
                actions: [
                    ProviderSettingsActionDescriptor(
                        id: "stepfun-open-platform-auto",
                        title: L("Open StepFun Platform"),
                        style: .bordered,
                        isVisible: nil,
                        perform: {
                            await context.runLoginFlow()
                        }),
                ],
                isVisible: { context.settings.stepfunCookieSource == .auto }),
        ]
    }

    // MARK: - Settings Fields

    @MainActor
    func settingsFields(context: ProviderSettingsContext) -> [ProviderSettingsFieldDescriptor] {
        let platformHost = context.settings.stepfunRegion.platformBaseURL.host ?? "platform.stepfun.com"
        return [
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
                subtitle: "Paste the Oasis-Token from a logged-in browser session on \(platformHost).",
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
