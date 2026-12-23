import CodexBarCore
import Foundation

extension UsageStore {
    func configuredAPIKeyDebugLine(for provider: UsageProvider) -> String? {
        guard let adapter = ProviderDescriptorRegistry.descriptor(for: provider).credentials,
              let label = adapter.apiKeyDebugLabel
        else { return nil }
        let config = self.settings.providerConfig(for: provider)
        let environment = adapter.applyConfig(base: self.environmentBase, config: config)
        return Self.apiKeyDebugLine(
            label: label,
            resolution: adapter.resolveToken(environment: environment),
            configToken: config?.sanitizedAPIKey,
            hasEnvToken: adapter.resolveToken(environment: self.environmentBase) != nil)
    }

    nonisolated static func apiKeyDebugLine(
        label: String,
        resolution: ProviderTokenResolution?,
        configToken: String? = nil,
        hasEnvToken: Bool = false,
        hasTokenAccount: Bool = false) -> String
    {
        let hasAny = resolution != nil
        let hasConfigToken = !(configToken?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let source: String = if resolution == nil {
            "none"
        } else if hasTokenAccount, hasEnvToken {
            "settings-token-account (overrides env)"
        } else if hasTokenAccount {
            "settings-token-account"
        } else if hasConfigToken, hasEnvToken {
            "settings-config (overrides env)"
        } else if hasConfigToken {
            "settings-config"
        } else {
            resolution?.source.rawValue ?? "environment"
        }
        return "\(label)=\(hasAny ? "present" : "missing") source=\(source)"
    }
}
