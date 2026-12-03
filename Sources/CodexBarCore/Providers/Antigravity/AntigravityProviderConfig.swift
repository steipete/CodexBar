import Foundation

enum AntigravityCLIReportOnlyKey: ProviderSettingsSectionKey {
    static let providerID = ProviderInstanceID.antigravity
    typealias Section = Bool
}

extension ProviderConfig {
    /// The existing cli source includes local APIs. Only an explicit opt-in restricts it to public CLI commands.
    public var antigravityCLIReportOnly: Bool? {
        get { self.extensionValue(forKey: "antigravityCLIReportOnly") }
        set { self.setExtensionValue(newValue, forKey: "antigravityCLIReportOnly") }
    }

    public var antigravityAdditionalProfileHomes: [String]? {
        get { self.extensionValue(forKey: "antigravityAdditionalProfileHomes") }
        set { self.setExtensionValue(newValue, forKey: "antigravityAdditionalProfileHomes") }
    }

    public var antigravityPrioritizeExhaustedQuotas: Bool? {
        get { self.extensionValue(forKey: "antigravityPrioritizeExhaustedQuotas") }
        set { self.setExtensionValue(newValue, forKey: "antigravityPrioritizeExhaustedQuotas") }
    }
}
