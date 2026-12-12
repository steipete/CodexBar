import Foundation

public typealias VeniceProviderSettings = CookieHeaderProviderSettings<VeniceProviderSettingsKey>

public enum VeniceProviderSettingsKey: ProviderSettingsSectionKey {
    public static let providerID = ProviderInstanceID.venice
    public typealias Section = VeniceProviderSettings
}

extension ProviderSettingsSnapshot {
    public typealias VeniceProviderSettings = CodexBarCore.VeniceProviderSettings
    public var venice: VeniceProviderSettings? {
        self[VeniceProviderSettingsKey.self]
    }

    public static func make(venice: VeniceProviderSettings?) -> Self {
        self.make(venice, for: VeniceProviderSettingsKey.self)
    }
}

extension ProviderSettingsSnapshotContribution {
    public static func venice(_ section: VeniceProviderSettings) -> Self {
        Self(section, for: VeniceProviderSettingsKey.self)
    }
}
