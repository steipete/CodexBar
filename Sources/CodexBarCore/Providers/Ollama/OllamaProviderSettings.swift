import Foundation

public typealias OllamaProviderSettings = CookieHeaderProviderSettings<OllamaProviderSettingsKey>

public enum OllamaProviderSettingsKey: ProviderSettingsSectionKey {
    public static let providerID = ProviderInstanceID.ollama
    public typealias Section = OllamaProviderSettings
}

extension ProviderSettingsSnapshot {
    public var ollama: OllamaProviderSettings? {
        self[OllamaProviderSettingsKey.self]
    }

    public static func make(ollama: OllamaProviderSettings?) -> Self {
        self.make(ollama, for: OllamaProviderSettingsKey.self)
    }
}
