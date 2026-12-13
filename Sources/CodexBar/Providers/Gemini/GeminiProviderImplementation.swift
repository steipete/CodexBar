import AppKit
import CodexBarCore
import Foundation
import SweetCookieKit
import SwiftUI

struct GeminiProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .gemini
    let supportsLoginFlow: Bool = true

    @MainActor
    func presentation(context: ProviderPresentationContext) -> ProviderPresentation {
        let isWeb = context.settings.providerConfig(for: .gemini)?.source == .web
        return ProviderPresentation(showsVersionInSettings: !isWeb) { context in
            isWeb ? "Gemini app" : ProviderPresentation.standardDetailLine(context: context)
        }
    }

    @MainActor
    func sourceMode(context: ProviderSourceModeContext) -> ProviderSourceMode {
        context.settings.providerConfig(for: .gemini)?.source == .web ? .web : .api
    }

    @MainActor
    func settingsSnapshot(context: ProviderSettingsSnapshotContext) -> ProviderSettingsSnapshotContribution? {
        var settings: CookieProviderSettings = context.settings.resolvedCookieSettings(
            provider: .gemini, tokenOverride: context.tokenOverride)
        let config = context.settings.providerConfig(for: .gemini)
        settings.preferredBrowserID = config?.browserID
        settings.accountIndex = config?.geminiAccountIndex
        return .init(settings, for: GeminiProviderSettingsKey.self)
    }

    @MainActor
    func settingsPickers(context: ProviderSettingsContext) -> [ProviderSettingsPickerDescriptor] {
        var browserOptions = [ProviderSettingsPickerOption(id: "", title: L("Automatic (all browsers)"))]
        let supportedBrowsers = BrowserCookieImportSupport.importOrder(for: .gemini)
        browserOptions += supportedBrowsers.map {
            ProviderSettingsPickerOption(id: $0.rawValue, title: $0.displayName, localizesTitle: false)
        }
        if let savedBrowser = context.settings.providerConfig(for: .gemini)?.browserID,
           !savedBrowser.isEmpty,
           !supportedBrowsers.contains(where: { $0.rawValue == savedBrowser })
        {
            browserOptions.append(.init(id: savedBrowser, title: savedBrowser, localizesTitle: false))
        }
        return [
            ProviderSettingsPickerDescriptor(
                id: "gemini-usage-source",
                title: "Usage source",
                subtitle: "Gemini app limits use your browser account and are separate from Gemini CLI quotas.",
                binding: Binding(
                    get: { context.settings.providerConfig(for: .gemini)?.source == .web ? "web" : "api" },
                    set: { value in
                        let isWeb = value == "web"
                        guard isWeb != (context.settings.providerConfig(for: .gemini)?.source == .web) else { return }
                        context.store.clearProviderState(.gemini)
                        context.settings.updateProviderConfig(provider: .gemini) {
                            $0.source = isWeb ? .web : .api
                        }
                    }),
                options: [.init(id: "api", title: "Gemini CLI"), .init(id: "web", title: "Gemini app")],
                isVisible: nil,
                onChange: nil),
            ProviderCookieSourceUI.picker(
                id: "gemini-cookie-source",
                context: context,
                source: \.geminiCookieSource,
                allowsOff: true,
                subtitles: {
                    .init(
                        auto: L(
                            "Supported browsers: %@. Use Manual for other browsers.",
                            BrowserCookieImportSupport.browserNames(for: .gemini)),
                        manual: L("Paste a Cookie header from %@.", "gemini.google.com"),
                        off: L("%@ cookies are disabled.", "Gemini app"))
                },
                isVisible: { context.settings.providerConfig(for: .gemini)?.source == .web },
                trailingText: {
                    ProviderCookieRefreshAction.trailingText(
                        provider: .gemini, cookieSource: context.settings.geminiCookieSource, context: context)
                },
                trailingActions: [ProviderCookieRefreshAction.descriptor(
                    provider: .gemini,
                    cookieSource: { context.settings.geminiCookieSource },
                    expectedSourceLabel: "Gemini app",
                    context: context)]),
            ProviderSettingsPickerDescriptor(
                id: "gemini-browser",
                title: "Browser",
                subtitle: "Pin a specific browser (such as Firefox) or leave on Automatic.",
                binding: Binding(
                    get: { context.settings.providerConfig(for: .gemini)?.browserID ?? "" },
                    set: { value in
                        let normalized = value.isEmpty ? nil : value
                        guard normalized != context.settings.providerConfig(for: .gemini)?.browserID else { return }
                        context.store.clearProviderState(.gemini)
                        context.settings.updateProviderConfig(provider: .gemini) {
                            $0.browserID = normalized
                        }
                    }),
                options: browserOptions,
                isVisible: {
                    context.settings.providerConfig(for: .gemini)?.source == .web
                        && context.settings.geminiCookieSource == .auto
                },
                onChange: nil),
        ]
    }

    @MainActor
    func settingsFields(context: ProviderSettingsContext) -> [ProviderSettingsFieldDescriptor] {
        [
            .init(
                id: "gemini-account-index",
                title: "Google account index",
                subtitle: "Optional /u/N index from your Gemini usage URL. Leave blank for Automatic.",
                kind: .plain,
                placeholder: "Auto (e.g. 6)",
                binding: Binding(
                    get: { context.settings.providerConfig(for: .gemini)?.geminiAccountIndex ?? "" },
                    set: { value in
                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        let normalized = trimmed.isEmpty ? nil : trimmed
                        guard normalized != context.settings.providerConfig(for: .gemini)?.geminiAccountIndex else {
                            return
                        }
                        context.store.clearProviderState(.gemini)
                        context.settings.updateProviderConfig(provider: .gemini) {
                            $0.geminiAccountIndex = normalized
                        }
                    }),
                actions: [],
                isVisible: {
                    context.settings.providerConfig(for: .gemini)?.source == .web
                        && context.settings.geminiCookieSource != .off
                }),
            .init(
            id: "gemini-cookie",
            title: "Cookie header",
            subtitle: "",
            kind: .secure,
            placeholder: "Cookie: …",
            binding: context.binding(\.geminiCookieHeader),
            actions: [.openURL(
                id: "gemini-open-usage",
                title: "Open Usage Page",
                url: URL(string: "https://gemini.google.com/usage"))],
            isVisible: {
                context.settings.providerConfig(for: .gemini)?.source == .web
                    && context.settings.geminiCookieSource == .manual
            })]
    }

    @MainActor
    func settingsActions(context: ProviderSettingsContext) -> [ProviderSettingsActionsDescriptor] {
        guard Self.showsAntigravityMigrationAction(context: context) else { return [] }
        return [
            ProviderSettingsActionsDescriptor(
                id: "gemini-antigravity-migration",
                title: "Gemini CLI migration",
                subtitle: GeminiConsumerTierMigration.deprecationError,
                actions: [
                    ProviderSettingsActionDescriptor(
                        id: "gemini-enable-antigravity",
                        title: "Enable Antigravity provider",
                        style: .bordered,
                        isVisible: nil,
                        perform: {
                            // Provider-specific by design: Gemini migration explicitly enables its Antigravity
                            // successor.
                            context.settings.setProviderEnabled(
                                provider: .antigravity,
                                metadata: ProviderDescriptorRegistry.descriptor(for: .antigravity).metadata,
                                enabled: true)
                            await context.store.refreshProvider(.antigravity, allowDisabled: true)
                        }),
                ],
                isVisible: nil),
        ]
    }

    @MainActor
    func runLoginFlow(context: ProviderLoginContext) async -> Bool {
        if context.controller.settings.providerConfig(for: .gemini)?.source == .web {
            NSWorkspace.shared.open(URL(string: "https://gemini.google.com/usage")!)
            return false
        }
        await context.controller.runGeminiLoginFlow()
        return false
    }

    @MainActor
    private static func showsAntigravityMigrationAction(context: ProviderSettingsContext) -> Bool {
        context.store.geminiObservedConsumerTierDeprecation
            && context.settings.providerConfig(for: .gemini)?.source != .web
    }
}

extension SettingsStore {
    var geminiCookieSource: ProviderCookieSource {
        get { self.resolvedCookieSource(provider: .gemini, fallback: .auto) }
        set { self.setCookieSource(newValue, provider: .gemini) }
    }

    var geminiCookieHeader: String {
        get { self[providerConfig: .gemini, field: .cookieHeader] }
        set { self[providerConfig: .gemini, field: .cookieHeader] = newValue }
    }
}
