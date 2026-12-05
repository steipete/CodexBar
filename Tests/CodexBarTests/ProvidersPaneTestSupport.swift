import CodexBarCore
import SwiftUI
@testable import CodexBar

extension ProvidersPane {
    func settingsPickersForTesting(for provider: UsageProvider) -> [ProviderSettingsPickerDescriptor] {
        guard let impl = ProviderCatalog.implementation(for: provider) else { return [] }
        var statusTextByID: [String: String] = [:]
        var lastAppActiveRunAtByID: [String: Date] = [:]
        let context = ProviderSettingsContext(
            provider: provider,
            settings: self.settings,
            store: self.store,
            statusText: { id in
                statusTextByID[id]
            },
            setStatusText: { id, text in
                if let text {
                    statusTextByID[id] = text
                } else {
                    statusTextByID.removeValue(forKey: id)
                }
            },
            lastAppActiveRunAt: { id in
                lastAppActiveRunAtByID[id]
            },
            setLastAppActiveRunAt: { id, date in
                if let date {
                    lastAppActiveRunAtByID[id] = date
                } else {
                    lastAppActiveRunAtByID.removeValue(forKey: id)
                }
            },
            requestConfirmation: { _ in },
            runLoginFlow: {})
        return impl.settingsPickers(context: context)
            .filter { $0.isVisible?() ?? true }
    }
}

@MainActor
enum ProvidersPaneTestHarness {
    static func exercise(settings: SettingsStore, store: UsageStore) {
        self.prepareTestState(settings: settings, store: store)
        let pane = ProvidersPane(settings: settings, store: store)
        self.exercisePaneBasics(pane: pane)

        let descriptors = self.makeDescriptors()
        self.exerciseDetailViews(store: store, descriptors: descriptors)
    }

    private static func prepareTestState(settings: SettingsStore, store: UsageStore) {
        store.versions[.codex] = "1.0.0"
        store.versions[.claude] = "2.0.0 (build 123)"
        store.versions[.cursor] = nil
        store._setSnapshotForTesting(
            UsageSnapshot(primary: nil, secondary: nil, updatedAt: Date()),
            provider: .codex)
        store._setSnapshotForTesting(
            UsageSnapshot(primary: nil, secondary: nil, updatedAt: Date()),
            provider: .minimax)
        store._setErrorForTesting(String(repeating: "x", count: 200), provider: .cursor)
        store.lastSourceLabels[.minimax] = "cookies"
        store.refreshingProviders.insert(.codex)

        settings.claudeCookieSource = .manual
        settings.cursorCookieSource = .manual
        settings.opencodeCookieSource = .manual
        settings.opencodegoCookieSource = .manual
        settings.factoryCookieSource = .manual
        settings.minimaxCookieSource = .manual
        settings.augmentCookieSource = .manual
    }

    private static func exercisePaneBasics(pane: ProvidersPane) {
        _ = pane.binding(for: .codex).wrappedValue
        for provider: UsageProvider in [
            .codex, .claude, .cursor, .opencode, .opencodego, .zai, .synthetic, .minimax, .kimi, .gemini,
        ] {
            _ = pane.providerSubtitle(provider)
        }

        if let descriptor = pane.tokenAccountDescriptor(for: .claude) {
            _ = descriptor.isVisible?()
            _ = descriptor.accounts()
        }
    }

    private static func exerciseDetailViews(store: UsageStore, descriptors: ProviderListTestDescriptors) {
        var isEnabled = true
        let enabledBinding = Binding(get: { isEnabled }, set: { isEnabled = $0 })
        let pane = ProvidersPane(settings: store.settings, store: store)
        let model = store.menuCardModel(for: .codex, context: .settings)
        var expanded = false
        let expandedBinding = Binding(get: { expanded }, set: { expanded = $0 })

        _ = ProviderDetailView(
            provider: .codex,
            store: store,
            isEnabled: enabledBinding,
            subtitle: "Subtitle",
            model: model,
            openAIWebDiagnostic: pane.openAIWebDiagnostic(for: .codex),
            settingsPickers: [descriptors.picker],
            settingsToggles: [descriptors.toggle],
            settingsFields: [descriptors.fieldPlain, descriptors.fieldSecure],
            settingsTokenAccounts: descriptors.tokenAccountsEmpty,
            errorDisplay: ProviderErrorDisplay(preview: "Preview", full: "Full"),
            isErrorExpanded: expandedBinding,
            onCopyError: { _ in },
            onRefresh: {},
            showsSupplementarySettingsContent: true,
            supplementarySettingsContent: {
                Section("Accounts") {
                    Text("Supplementary")
                }
            }).body
    }

    private static func makeDescriptors() -> ProviderListTestDescriptors {
        let toggleBinding = Binding(get: { true }, set: { _ in })
        let actionBordered = ProviderSettingsActionDescriptor(
            id: "action-bordered",
            title: "Bordered",
            style: .bordered,
            isVisible: { true },
            perform: { await Task.yield() })
        let actionLink = ProviderSettingsActionDescriptor(
            id: "action-link",
            title: "Link",
            style: .link,
            isVisible: { true },
            perform: { await Task.yield() })
        let toggle = ProviderSettingsToggleDescriptor(
            id: "toggle",
            title: "Toggle",
            subtitle: "Toggle subtitle",
            binding: toggleBinding,
            statusText: { "Status" },
            actions: [actionBordered, actionLink],
            isVisible: { true },
            onChange: nil,
            onAppDidBecomeActive: nil,
            onAppearWhenEnabled: nil)
        let picker = ProviderSettingsPickerDescriptor(
            id: "picker",
            title: "Picker",
            subtitle: "Picker subtitle",
            dynamicSubtitle: nil,
            binding: Binding(get: { "a" }, set: { _ in }),
            options: [
                ProviderSettingsPickerOption(id: "a", title: "Option A"),
                ProviderSettingsPickerOption(id: "b", title: "Option B"),
            ],
            isVisible: { true },
            onChange: nil,
            trailingText: { "Trailing" })
        let fieldPlain = ProviderSettingsFieldDescriptor(
            id: "plain",
            title: "Field",
            subtitle: "Field subtitle",
            kind: .plain,
            placeholder: "Placeholder",
            binding: Binding(get: { "" }, set: { _ in }),
            actions: [actionBordered],
            isVisible: { true })
        let fieldSecure = ProviderSettingsFieldDescriptor(
            id: "secure",
            title: "Secure",
            subtitle: "Secure subtitle",
            kind: .secure,
            placeholder: "Secure",
            binding: Binding(get: { "" }, set: { _ in }),
            actions: [actionLink],
            isVisible: { true })
        let tokenAccountsEmpty = ProviderSettingsTokenAccountsDescriptor(
            id: "accounts-empty",
            title: "Accounts",
            subtitle: "Accounts subtitle",
            placeholder: "Token",
            provider: .codex,
            isVisible: { true },
            accounts: { [] },
            activeIndex: { 0 },
            setActiveIndex: { _ in },
            showsOrganizationField: false,
            showsTeamModeControls: false,
            addAccount: { _, _, _, _, _, _ in },
            updateAccount: { _, _, _, _ in },
            removeAccount: { _ in },
            primaryAddActionTitle: nil,
            primaryAddAction: nil,
            openConfigFile: {},
            reloadFromDisk: {})

        return ProviderListTestDescriptors(
            toggle: toggle,
            picker: picker,
            fieldPlain: fieldPlain,
            fieldSecure: fieldSecure,
            tokenAccountsEmpty: tokenAccountsEmpty)
    }
}

private struct ProviderListTestDescriptors {
    let toggle: ProviderSettingsToggleDescriptor
    let picker: ProviderSettingsPickerDescriptor
    let fieldPlain: ProviderSettingsFieldDescriptor
    let fieldSecure: ProviderSettingsFieldDescriptor
    let tokenAccountsEmpty: ProviderSettingsTokenAccountsDescriptor
}
