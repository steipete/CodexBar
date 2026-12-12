import Foundation

public typealias AmpProviderSettings = CookieHeaderProviderSettings<AmpProviderSettingsKey>

public enum AmpProviderSettingsKey: ProviderSettingsSectionKey {
    public static let providerID = ProviderInstanceID.amp
    public typealias Section = AmpProviderSettings
}

extension ProviderSettingsSnapshot {
    public typealias AmpProviderSettings = CodexBarCore.AmpProviderSettings
    public var amp: AmpProviderSettings? {
        self[AmpProviderSettingsKey.self]
    }

    public static func make(amp: AmpProviderSettings?) -> Self {
        self.make(amp, for: AmpProviderSettingsKey.self)
    }
}

extension ProviderSettingsSnapshotContribution {
    public static func amp(_ section: AmpProviderSettings) -> Self {
        Self(section, for: AmpProviderSettingsKey.self)
    }
}
