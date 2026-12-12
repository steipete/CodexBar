import Foundation

public typealias QwenCloudProviderSettings = CookieHeaderProviderSettings<QwenCloudProviderSettingsKey>

public enum QwenCloudProviderSettingsKey: ProviderSettingsSectionKey {
    public static let providerID = ProviderInstanceID.qwencloud
    public typealias Section = QwenCloudProviderSettings
}

extension ProviderSettingsSnapshot {
    public typealias QwenCloudProviderSettings = CodexBarCore.QwenCloudProviderSettings
    public var qwenCloud: QwenCloudProviderSettings? {
        self[QwenCloudProviderSettingsKey.self]
    }

    public static func make(qwenCloud: QwenCloudProviderSettings?) -> Self {
        self.make(qwenCloud, for: QwenCloudProviderSettingsKey.self)
    }
}

extension ProviderSettingsSnapshotContribution {
    public static func qwenCloud(_ section: QwenCloudProviderSettings) -> Self {
        Self(section, for: QwenCloudProviderSettingsKey.self)
    }
}
