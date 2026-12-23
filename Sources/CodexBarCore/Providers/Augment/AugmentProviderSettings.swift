import Foundation

public typealias AugmentProviderSettings = CookieHeaderProviderSettings<AugmentProviderSettingsKey>

public enum AugmentProviderSettingsKey: ProviderSettingsSectionKey {
    public static let providerID = ProviderInstanceID.augment
    public typealias Section = AugmentProviderSettings
}

extension ProviderSettingsSnapshot {
    public var augment: AugmentProviderSettings? {
        self[AugmentProviderSettingsKey.self]
    }
}
