import Foundation

public typealias AugmentProviderSettings = CookieHeaderProviderSettings<AugmentProviderSettingsKey>

public enum AugmentProviderSettingsKey: ProviderSettingsSectionKey {
    public static let providerID = ProviderInstanceID.augment
    public typealias Section = AugmentProviderSettings
}

extension ProviderSettingsSnapshot {
    public typealias AugmentProviderSettings = CodexBarCore.AugmentProviderSettings
    public var augment: AugmentProviderSettings? {
        self[AugmentProviderSettingsKey.self]
    }

    public static func make(augment: AugmentProviderSettings?) -> Self {
        self.make(augment, for: AugmentProviderSettingsKey.self)
    }
}

extension ProviderSettingsSnapshotContribution {
    public static func augment(_ section: AugmentProviderSettings) -> Self {
        Self(section, for: AugmentProviderSettingsKey.self)
    }
}
