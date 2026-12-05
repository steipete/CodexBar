import CodexBarCore
import Foundation

/// Token refreshes keep the same identity, so the file is only re-read on sign-in and sign-out.
@MainActor
@Observable
final class RaycastAccountSession {
    enum State: Equatable {
        case signedOut
        case signedIn(identity: String?)
    }

    static let shared = RaycastAccountSession(store: RaycastAccountSession.defaultStore())

    @ObservationIgnored let store: RaycastOAuthCredentialsStore
    private(set) var state: State

    init(store: RaycastOAuthCredentialsStore) {
        self.store = store
        self.state = Self.loadState(from: store)
    }

    func reload() {
        self.state = Self.loadState(from: self.store)
    }

    /// Locked so an in-flight refresh can't recreate the file.
    func signOut() async throws {
        try await self.store.lockedDeleteIfPresent()
        self.state = .signedOut
    }

    private static func loadState(from store: RaycastOAuthCredentialsStore) -> State {
        guard let credentials = try? store.load(),
              credentials.hasAccessToken
        else { return .signedOut }
        return .signedIn(identity: credentials.displayIdentity)
    }

    private static func defaultStore() -> RaycastOAuthCredentialsStore {
        guard TestProcessSafety.isRunning else {
            return RaycastOAuthCredentialsStore.store(environment: ProcessInfo.processInfo.environment)
        }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-raycast-session-\(ProcessInfo.processInfo.processIdentifier)")
        return RaycastOAuthCredentialsStore(fileURL: root.appendingPathComponent("oauth_creds.json"))
    }
}

struct RaycastProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .raycast
    let supportsLoginFlow: Bool = true

    private let cookies: PluginCookieProviderImplementation
    private let sessionOverride: RaycastAccountSession?

    init(session: RaycastAccountSession? = nil) {
        var cookies = PluginCookieProviderImplementation(spec: RaycastProviderDescriptor.spec)
        cookies.cookieControlsVisible = { context in
            Self.showsCookieControls(
                usageSource: context.settings.raycastUsageDataSource,
                state: (session ?? .shared).state)
        }
        self.cookies = cookies
        self.sessionOverride = session
    }

    @MainActor
    static func showsCookieControls(
        usageSource: RaycastUsageDataSource,
        state: RaycastAccountSession.State) -> Bool
    {
        switch usageSource {
        case .web: true
        case .oauth: false
        case .auto: state == .signedOut
        }
    }

    @MainActor
    private var session: RaycastAccountSession {
        self.sessionOverride ?? .shared
    }

    /// Shows the source that last fetched (`oauth` or `web`) instead of the cookie spec's fixed "web".
    @MainActor
    func presentation(context _: ProviderPresentationContext) -> ProviderPresentation {
        ProviderPresentation(showsVersionInSettings: false) { context in
            context.store.sourceLabel(for: context.provider)
        }
    }

    @MainActor
    func defaultSourceLabel(context: ProviderSourceLabelContext) -> String? {
        switch context.settings.raycastUsageDataSource {
        case .oauth: return "oauth"
        case .web: return "web"
        case .auto: break
        }
        switch self.session.state {
        case .signedIn: return "oauth"
        case .signedOut: return "web"
        }
    }

    /// Cookie Refresh always runs the web source, so it re-imports cookies even when signed in.
    @MainActor
    func sourceMode(context: ProviderSourceModeContext) -> ProviderSourceMode {
        if ProviderCookieRefreshScope.provider == .raycast { return .web }
        return context.settings.raycastUsageDataSource.sourceMode
    }

    @MainActor
    func observeSettings(_ settings: SettingsStore) {
        _ = settings.raycastUsageDataSource
        self.cookies.observeSettings(settings)
    }

    @MainActor
    func settingsSnapshot(context: ProviderSettingsSnapshotContext) -> ProviderSettingsSnapshotContribution? {
        self.cookies.settingsSnapshot(context: context)
    }

    @MainActor
    func isAvailable(context: ProviderAvailabilityContext) -> Bool {
        self.cookies.isAvailable(context: context)
    }

    @MainActor
    func tokenAccountsVisibility(context: ProviderSettingsContext, support: TokenAccountSupport) -> Bool {
        self.cookies.tokenAccountsVisibility(context: context, support: support)
    }

    @MainActor
    func applyTokenAccountCookieSource(settings: SettingsStore) {
        self.cookies.applyTokenAccountCookieSource(settings: settings)
    }

    @MainActor
    func settingsPickers(context: ProviderSettingsContext) -> [ProviderSettingsPickerDescriptor] {
        let usageSource = ProviderSettingsPickerDescriptor(
            id: "raycast-usage-source",
            title: "Usage source",
            subtitle: "Auto uses your Raycast account when you are signed in, otherwise browser cookies.",
            binding: context.rawValueBinding(\.raycastUsageDataSource, fallback: .auto),
            options: RaycastUsageDataSource.allCases.map {
                ProviderSettingsPickerOption(id: $0.rawValue, title: $0.displayName)
            },
            isVisible: nil,
            onChange: nil,
            trailingText: {
                guard context.settings.raycastUsageDataSource == .auto else { return nil }
                let label = context.store.sourceLabel(for: .raycast)
                return label == "auto" ? nil : label
            })
        return [usageSource] + self.cookies.settingsPickers(context: context)
    }

    @MainActor
    func settingsFields(context: ProviderSettingsContext) -> [ProviderSettingsFieldDescriptor] {
        self.cookies.settingsFields(context: context)
    }

    /// A single sign-in, not an account list, so "Switch Account..." doesn't fit.
    @MainActor
    func loginMenuAction(context _: ProviderMenuLoginContext) -> (label: String, action: MenuDescriptor.MenuAction)? {
        let label = switch self.session.state {
        case .signedOut:
            "Sign in with Raycast"
        case .signedIn:
            "Sign in again"
        }
        return (label, .switchAccount(.raycast))
    }

    @MainActor
    func runLoginFlow(context: ProviderLoginContext) async -> Bool {
        await context.controller.runRaycastLoginFlow(session: self.session)
        return false
    }

    @MainActor
    func settingsActions(context: ProviderSettingsContext) -> [ProviderSettingsActionsDescriptor] {
        let signedIn: Bool
        let subtitle: String
        let signInTitle: String
        switch self.session.state {
        case .signedOut:
            signedIn = false
            signInTitle = "Sign in with Raycast"
            subtitle = "Sign in to read AI credits without importing browser cookies."
        case let .signedIn(identity):
            signedIn = true
            signInTitle = "Sign in again"
            subtitle = Self.signedInSubtitle(identity: identity, usageSource: context.settings.raycastUsageDataSource)
        }
        return [
            ProviderSettingsActionsDescriptor(
                id: "raycast-account",
                title: "Raycast account",
                subtitle: subtitle,
                actions: [
                    ProviderSettingsActionDescriptor(
                        id: "raycast-oauth-sign-in",
                        title: signInTitle,
                        style: .bordered,
                        isVisible: nil,
                        perform: {
                            await context.runLoginFlow()
                            if case .signedIn = self.session.state {
                                ProviderCookieRefreshAction.clearStatus(provider: .raycast, context: context)
                            }
                        }),
                    ProviderSettingsActionDescriptor(
                        id: "raycast-oauth-sign-out",
                        title: "Sign out",
                        style: .bordered,
                        isVisible: { signedIn },
                        perform: {
                            await self.signOut(context: context)
                        }),
                ],
                isVisible: nil),
        ]
    }

    static func signedInSubtitle(identity: String?, usageSource: RaycastUsageDataSource) -> String {
        guard let identity else {
            return switch usageSource {
            case .auto: "Signed in. Auto uses this account before browser cookies."
            case .oauth: "Signed in."
            case .web: "Signed in. Usage source is set to browser cookies."
            }
        }
        let format = switch usageSource {
        case .auto: L("Signed in as %@. Auto uses this account before browser cookies.")
        case .oauth: L("Signed in as %@.")
        case .web: L("Signed in as %@. Usage source is set to browser cookies.")
        }
        return String(format: format, identity)
    }

    @MainActor
    private func signOut(context: ProviderSettingsContext) async {
        do {
            try await self.session.signOut()
        } catch {
            CodexBarLog.logger(LogCategories.login).error("Raycast sign-out failed to remove credentials")
            return
        }
        ProviderCookieRefreshAction.clearStatus(provider: .raycast, context: context)
        await ProviderInteractionContext.$current.withValue(.userInitiated) {
            await context.store.refreshProvider(.raycast, allowDisabled: true)
        }
    }
}
