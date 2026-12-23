import Foundation

public typealias ZoomMateProviderSettings = CookieHeaderProviderSettings<ZoomMateProviderSettingsKey>

public enum ZoomMateProviderSettingsKey: ProviderSettingsSectionKey {
    public static let providerID = ProviderInstanceID.zoommate
    public typealias Section = ZoomMateProviderSettings
}

extension ProviderSettingsSnapshot {
    public typealias ZoomMateProviderSettings = CodexBarCore.ZoomMateProviderSettings
    public var zoommate: ZoomMateProviderSettings? {
        self[ZoomMateProviderSettingsKey.self]
    }
}

extension ProviderSettingsSnapshotContribution {
    public static func zoommate(_ section: ZoomMateProviderSettings) -> Self {
        Self(section, for: ZoomMateProviderSettingsKey.self)
    }
}
