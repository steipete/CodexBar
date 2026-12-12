import CodexBarCore
import SwiftUI

struct HiggsfieldProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .higgsfield

    @MainActor
    func isAvailable(context: ProviderAvailabilityContext) -> Bool {
        HiggsfieldProviderDescriptor.descriptor.credentials?.resolveToken(environment: context.environment) != nil
    }

    @MainActor
    func settingsSnapshot(context: ProviderSettingsSnapshotContext) -> ProviderSettingsSnapshotContribution? {
        .init(
            context.settings.providerConfig(for: self.id)?.higgsfieldCreditCycles ?? [:],
            for: HiggsfieldSettingsKey.self)
    }

    @MainActor
    func settingsFields(context: ProviderSettingsContext) -> [ProviderSettingsFieldDescriptor] {
        guard let workspaceKey = HiggsfieldCreditCycle.selectedKey(environment: context.store.environmentBase)
        else { return [] }
        let settings = context.settings
        func binding(_ path: WritableKeyPath<HiggsfieldCreditCycle, String>) -> Binding<String> {
            Binding(get: {
                settings.providerConfig(for: self.id)?.higgsfieldCreditCycles[workspaceKey]?[keyPath: path] ?? ""
            }, set: { value in
                settings.updateProviderConfig(provider: self.id) { entry in
                    var cycle = entry.higgsfieldCreditCycles[workspaceKey] ?? HiggsfieldCreditCycle()
                    cycle[keyPath: path] = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    entry.higgsfieldCreditCycles[workspaceKey] = cycle == HiggsfieldCreditCycle() ? nil : cycle
                }
            })
        }

        return [
            .init(
                id: "higgsfield-allowance",
                title: "Monthly credits",
                subtitle: "Optional. Fill in all three fields to estimate the percentage for this workspace.",
                kind: .plain,
                placeholder: nil,
                binding: binding(\.allowance),
                actions: [],
                isVisible: nil),
            .init(
                id: "higgsfield-extra",
                title: "Extra credits",
                subtitle: "Enter 0 if none. Update after top-ups or expirations.",
                kind: .plain,
                placeholder: nil,
                binding: binding(\.extraCredits),
                actions: [],
                isVisible: nil),
            .init(
                id: "higgsfield-reset",
                title: "Credit reset date",
                subtitle: "Use YYYY-MM-DD within 31 days. The estimate ends at local midnight on that date.",
                kind: .plain,
                placeholder: nil,
                binding: binding(\.resetDate),
                actions: [],
                isVisible: nil),
        ]
    }
}
