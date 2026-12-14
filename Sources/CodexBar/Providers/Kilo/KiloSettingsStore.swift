import CodexBarCore
import Foundation

extension SettingsStore {
    var kiloUsageDataSource: KiloUsageDataSource {
        get {
            KiloUsageDataSource(source: self.configSnapshot.providerConfig(for: .kilo)?.source)
        }
        set {
            self.updateProviderConfig(provider: .kilo) { entry in
                entry.source = newValue.sourceMode
            }
            self.logProviderModeChange(provider: .kilo, field: "usageSource", value: newValue.rawValue)
        }
    }

    var kiloExtrasEnabled: Bool {
        get {
            guard self.kiloUsageDataSource == .auto else { return false }
            return self.configSnapshot.providerConfig(for: .kilo)?.extrasEnabled ?? false
        }
        set {
            self.updateProviderConfig(provider: .kilo) { entry in
                entry.extrasEnabled = newValue
            }
            self.logProviderModeChange(
                provider: .kilo,
                field: "extrasEnabled",
                value: newValue ? "1" : "0")
        }
    }

    var kiloAPIToken: String {
        get { self[providerConfig: .kilo, field: .apiKey] }
        set { self[providerConfig: .kilo, field: .apiKey] = newValue }
    }

    func resolveKiloToken(environment: [String: String]) throws -> KiloResolvedBearerToken {
        try KiloBearerTokenResolver.resolve(
            source: self.kiloUsageDataSource,
            apiKey: self.configSnapshot.providerConfig(for: .kilo)?.sanitizedAPIKey,
            environment: environment)
    }

    var kiloKnownOrganizations: [KiloOrganization] {
        get { self.configSnapshot.providerConfig(for: .kilo)?.kiloKnownOrganizations ?? [] }
        set {
            self.updateProviderConfig(provider: .kilo) { entry in
                entry.kiloKnownOrganizations = newValue.isEmpty ? nil : newValue
            }
        }
    }

    var kiloEnabledOrganizationIDs: [String] {
        get { self.configSnapshot.providerConfig(for: .kilo)?.kiloEnabledOrganizationIDs ?? [] }
        set {
            var seen: Set<String> = []
            let cleaned = newValue
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && seen.insert($0).inserted }
            self.updateProviderConfig(provider: .kilo) { entry in
                entry.kiloEnabledOrganizationIDs = cleaned.isEmpty ? nil : cleaned
            }
            self.logProviderModeChange(
                provider: .kilo,
                field: "enabledOrganizations",
                value: cleaned.joined(separator: ","))
        }
    }

    func setKiloKnownOrganizationsPruningEnabled(_ orgs: [KiloOrganization]) {
        self.kiloKnownOrganizations = orgs
        let validIDs = Set(orgs.map(\.id))
        let enabled = self.kiloEnabledOrganizationIDs
        let pruned = enabled.filter(validIDs.contains)
        if pruned != enabled {
            self.kiloEnabledOrganizationIDs = pruned
        }
    }

    func setKiloOrganization(_ orgID: String, enabled: Bool) {
        var current = self.kiloEnabledOrganizationIDs
        if enabled {
            guard !current.contains(orgID) else { return }
            current.append(orgID)
        } else {
            current.removeAll { $0 == orgID }
        }
        self.kiloEnabledOrganizationIDs = current
    }
}
