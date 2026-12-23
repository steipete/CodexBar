import CodexBarCore
import Foundation

struct CursorProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .cursor
    let supportsLoginFlow: Bool = true

    @MainActor
    func presentation(context _: ProviderPresentationContext) -> ProviderPresentation {
        // Cursor's source is always its web dashboard (versionDetector: nil), so a Version row could
        // only ever read "not detected" and suggest a detection that never ran (#4769).
        ProviderPresentation(showsVersionInSettings: false) { _ in "web" }
    }

    @MainActor
    func tokenAccountsVisibility(context: ProviderSettingsContext, support: TokenAccountSupport) -> Bool {
        !support.requiresManualCookieSource || !context.settings.tokenAccounts(for: context.provider).isEmpty
            || context.settings.cursorCookieSource == .manual
    }

    @MainActor
    func applyTokenAccountCookieSource(settings: SettingsStore) {
        if settings.cursorCookieSource != .manual {
            settings.cursorCookieSource = .manual
        }
    }

    @MainActor
    func settingsPickers(context: ProviderSettingsContext) -> [ProviderSettingsPickerDescriptor] {
        [
            ProviderCookieSourceUI.picker(
                id: "cursor-cookie-source",
                context: context,
                source: \.cursorCookieSource,
                allowsOff: false,
                subtitles: {
                    .init(
                        auto: L("Automatic imports browser cookies or stored sessions."),
                        manual: L("Paste a Cookie header from %@.", "a cursor.com request"),
                        off: L("%@ cookies are disabled.", "Grok Build"))
                },
                trailingText: {
                    ProviderCookieSourceUI.cachedTrailingText(provider: .cursor)
                }),
        ]
    }

    @MainActor
    func runLoginFlow(context: ProviderLoginContext) async -> Bool {
        await context.controller.runCursorLoginFlow()
    }
}
