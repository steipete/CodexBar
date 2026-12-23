import Foundation

public struct KiloProviderSettings: Sendable {
    public let usageDataSource: KiloUsageDataSource
    public let extrasEnabled: Bool

    public init(usageDataSource: KiloUsageDataSource, extrasEnabled: Bool) {
        self.usageDataSource = usageDataSource
        self.extrasEnabled = extrasEnabled
    }
}

public enum KiloProviderSettingsKey: ProviderSettingsSectionKey {
    public static let providerID = ProviderInstanceID.kilo
    public typealias Section = KiloProviderSettings
}

extension ProviderSettingsSnapshotContribution {
    public static func kilo(_ section: KiloProviderSettings) -> Self {
        Self(section, for: KiloProviderSettingsKey.self)
    }
}
