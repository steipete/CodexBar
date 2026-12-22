import AppKit
import CodexBarCore
import Foundation
import SwiftUI

/// Settings UI context passed to provider implementations.
///
/// Providers use this to:
/// - bind to `SettingsStore` values
/// - read current provider state from `UsageStore`
/// - surface transient status text (e.g. "Importing cookies…")
/// - request a shared confirmation alert (no provider-specific UI)
@MainActor
struct ProviderSettingsContext {
    let provider: UsageProvider
    let settings: SettingsStore
    let store: UsageStore

    let statusText: (String) -> String?
    let setStatusText: (String, String?) -> Void

    let lastAppActiveRunAt: (String) -> Date?
    let setLastAppActiveRunAt: (String, Date?) -> Void

    let requestConfirmation: (ProviderSettingsConfirmation) -> Void
    private(set) var runLoginFlow: () async -> Void = {}

    func binding<Value>(_ keyPath: ReferenceWritableKeyPath<SettingsStore, Value>) -> Binding<Value> {
        let settings = self.settings
        return Binding(
            get: { settings[keyPath: keyPath] },
            set: { settings[keyPath: keyPath] = $0 })
    }

    func rawValueBinding<Value: RawRepresentable>(
        _ keyPath: ReferenceWritableKeyPath<SettingsStore, Value>,
        fallback: Value) -> Binding<Value.RawValue>
    {
        let settings = self.settings
        return Binding(
            get: { settings[keyPath: keyPath].rawValue },
            set: { settings[keyPath: keyPath] = Value(rawValue: $0) ?? fallback })
    }

    func providerConfigBinding(_ field: ProviderConfigStringField) -> Binding<String> {
        self.settings.providerConfigBinding(provider: self.provider, field: field)
    }

    func apiWebSourcePicker(apiTitle: String) -> ProviderSettingsPickerDescriptor {
        ProviderSettingsPickerDescriptor(
            id: "\(self.provider.rawValue)-usage-source",
            title: "Usage source",
            subtitle: "",
            binding: Binding(
                get: { self.store.sourceMode(for: self.provider).rawValue },
                set: { raw in
                    let mode = ProviderSourceMode(rawValue: raw) ?? .auto
                    guard mode != (self.settings.providerConfig(for: self.provider)?.source ?? .auto) else { return }
                    self.store.clearProviderState(self.provider)
                    self.settings.updateProviderConfig(provider: self.provider) { $0.source = mode }
                }),
            options: [
                .init(id: "auto", title: "Auto"),
                .init(id: "api", title: apiTitle),
                .init(id: "web", title: "Web"),
            ],
            isVisible: nil,
            onChange: nil)
    }

    func modelRateLimitsBinding(scope: ProviderModelRateLimitScope) -> Binding<[ProviderModelRateLimit]> {
        Binding(
            get: {
                self.settings.providerConfig(for: self.provider)?.modelRateLimits(for: scope) ?? []
            },
            set: { limits in
                self.settings.updateProviderConfig(provider: self.provider, affectsBackgroundWork: false) {
                    $0.setModelRateLimits(
                        ProviderModelRateLimit.validated(limits),
                        for: scope)
                }
            })
    }

    func providerConfigSecretBinding(key: String, logField: String) -> Binding<String> {
        self.settings.providerConfigSecretBinding(provider: self.provider, key: key, logField: logField)
    }
}

/// Shared confirmation alert descriptor.
///
/// Providers can request confirmations (e.g. permission prompts) without supplying custom UI.
@MainActor
struct ProviderSettingsConfirmation {
    let title: String
    let message: String
    let confirmTitle: String
    let onConfirm: () -> Void
}

/// Shared toggle descriptor rendered in the Providers settings pane.
@MainActor
struct ProviderSettingsToggleDescriptor: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let binding: Binding<Bool>

    /// Optional short status text shown under the toggle when enabled.
    let statusText: (() -> String?)?

    /// Optional actions shown under the toggle when enabled.
    let actions: [ProviderSettingsActionDescriptor]

    /// Optional text fields shown inline under the toggle when enabled.
    private(set) var inlineFields: [ProviderSettingsFieldDescriptor] = []

    /// Optional pickers shown inline under the toggle when enabled, above its inline fields.
    private(set) var inlinePickers: [ProviderSettingsPickerDescriptor] = []

    /// Optional runtime visibility gate.
    let isVisible: (() -> Bool)?

    /// Optional runtime enabled gate.
    private(set) var isEnabled: (() -> Bool)?

    /// Called whenever the toggle changes.
    let onChange: ((_ enabled: Bool) async -> Void)?

    /// Called when the app becomes active (used for "retry after permission grant" flows).
    let onAppDidBecomeActive: (() async -> Void)?

    /// Called when the view appears while the toggle is enabled.
    let onAppearWhenEnabled: (() async -> Void)?
}

/// Shared text field descriptor rendered in the Providers settings pane.
@MainActor
struct ProviderSettingsFieldDescriptor: Identifiable {
    enum Kind {
        case plain
        case secure
    }

    let id: String
    let title: String
    let subtitle: String
    var footerText: String?
    let kind: Kind
    let placeholder: String?
    let binding: Binding<String>
    let actions: [ProviderSettingsActionDescriptor]
    let isVisible: (() -> Bool)?
}

/// Shared opt-in directory list; provider implementations supply data, not custom views.
@MainActor
struct ProviderSettingsDirectoryListDescriptor: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let binding: Binding<[String]>
    var validationError: (([String]) -> String?)?
}

/// Shared per-model throughput editor; providers contribute only data and actions.
@MainActor
struct ProviderSettingsModelLimitsDescriptor: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let binding: Binding<[ProviderModelRateLimit]>
    let actions: [ProviderSettingsActionDescriptor]
    var scopeText: String?
    var scope: ProviderModelRateLimitScope?
}

/// Shared action row descriptor rendered in the Providers settings pane.
@MainActor
struct ProviderSettingsActionsDescriptor: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let actions: [ProviderSettingsActionDescriptor]
    let isVisible: (() -> Bool)?
}

/// Shared token account descriptor rendered in the Providers settings pane.
@MainActor
struct ProviderSettingsTokenAccountsDescriptor: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let placeholder: String
    let provider: UsageProvider
    let isVisible: (() -> Bool)?
    let accounts: () -> [ProviderTokenAccount]
    let activeIndex: () -> Int
    let setActiveIndex: (Int) -> Void
    let showsOrganizationField: Bool
    let showsTeamModeControls: Bool
    let addAccount: (
        _ label: String,
        _ token: String,
        _ usageScope: String?,
        _ organizationID: String?,
        _ workspaceID: String?,
        _ claudeConfigDirectory: String?) -> Void
    let updateAccount: (
        _ accountID: UUID,
        _ usageScope: String?,
        _ organizationID: String?,
        _ workspaceID: String?) -> Void
    let removeAccount: (_ accountID: UUID) -> Void
    let primaryAddActionTitle: String?
    let primaryAddAction: (() async -> Void)?
    let openConfigFile: () -> Void
    let reloadFromDisk: () -> Void
    var claudeConfigDirectory: ((UUID) -> Binding<String?>)?
    var editAccount: ((_ accountID: UUID, _ label: String, _ token: String?) -> Void)?
    var moveAccount: ((_ accountID: UUID, _ destination: Int) -> Void)?
}

/// Shared organizations descriptor rendered in the Providers settings pane.
///
/// Used by providers that let the user opt in to additional account scopes
/// (e.g. Kilo organizations) shown alongside the personal account.
@MainActor
struct ProviderSettingsOrganizationsDescriptor: Identifiable {
    struct Entry: Identifiable {
        let id: String
        let title: String
        let subtitle: String?
        private(set) var localizesTitle: Bool = true
        private(set) var localizesSubtitle: Bool = true
        let isEnabled: Bool
        let isLocked: Bool
    }

    struct RefreshOutcome {
        let success: Bool
        let errorMessage: String?
    }

    let id: String
    let title: String
    let subtitle: String?
    let entries: () -> [Entry]
    let onToggle: (String, Bool) -> Void
    let onRefresh: () async -> RefreshOutcome
    let canRefresh: () -> Bool
}

/// Shared picker descriptor rendered in the Providers settings pane.
enum ProviderSettingsPickerPlacement: Equatable {
    case menuBar
    case connection
}

@MainActor
struct ProviderSettingsPickerDescriptor: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    private(set) var placement: ProviderSettingsPickerPlacement = .connection
    private(set) var dynamicSubtitle: (() -> String?)?
    let binding: Binding<String>
    let options: [ProviderSettingsPickerOption]
    let isVisible: (() -> Bool)?
    private(set) var isEnabled: (() -> Bool)?
    let onChange: ((_ selection: String) async -> Void)?
    private(set) var trailingText: (() -> String?)?
    private(set) var trailingActions: [ProviderSettingsActionDescriptor] = []
}

struct ProviderSettingsPickerOption: Identifiable {
    let id: String
    let title: String
    var localizesTitle = true

    var displayTitle: String {
        self.localizesTitle ? L(self.title) : self.title
    }
}

/// Shared action descriptor rendered under a settings toggle.
@MainActor
struct ProviderSettingsActionDescriptor: Identifiable {
    static func openURL(
        id: String,
        title: String,
        url: @autoclosure @escaping () -> URL?) -> Self
    {
        Self(
            id: id,
            title: title,
            style: .link,
            isVisible: nil,
            perform: {
                guard let destination = url() else { return }
                NSWorkspace.shared.open(destination)
            })
    }

    enum Style {
        case bordered
        case link
    }

    let id: String
    let title: String
    let style: Style
    let isVisible: (() -> Bool)?
    let perform: () async -> Void
}
