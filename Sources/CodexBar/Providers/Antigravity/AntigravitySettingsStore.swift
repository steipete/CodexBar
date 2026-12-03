import CodexBarCore
import Foundation

extension SettingsStore {
    var antigravityAdditionalProfileHomes: [String] {
        get { self.configSnapshot.providerConfig(for: .antigravity)?.antigravityAdditionalProfileHomes ?? [] }
        set {
            self.updateProviderConfig(provider: .antigravity) { $0.antigravityAdditionalProfileHomes = newValue }
        }
    }

    var antigravityPrioritizeExhaustedQuotas: Bool {
        get {
            self.configSnapshot.providerConfig(for: .antigravity)?.antigravityPrioritizeExhaustedQuotas ?? false
        }
        set {
            self.updateProviderConfig(provider: .antigravity) { entry in
                entry.antigravityPrioritizeExhaustedQuotas = newValue
            }
            self.logProviderModeChange(
                provider: .antigravity,
                field: "prioritizeExhaustedQuotas",
                value: "\(newValue)")
        }
    }

    var antigravityUsageDataSource: AntigravityUsageDataSource {
        get {
            let config = self.configSnapshot.providerConfig(for: .antigravity)
            switch config?.source {
            case .cli: return config?.antigravityCLIReportOnly == true ? .officialCLI : .cli
            case .oauth: return .oauth
            default: return .auto
            }
        }
        set {
            self.updateProviderConfig(provider: .antigravity) { entry in
                entry.source = newValue.sourceMode
                entry.antigravityCLIReportOnly = newValue == .officialCLI ? true : nil
            }
            self.logProviderModeChange(provider: .antigravity, field: "usageSource", value: newValue.rawValue)
        }
    }

    func upsertAntigravityOAuthAccount(_ credentials: AntigravityOAuthCredentials) {
        guard let token = try? AntigravityOAuthCredentialsStore.tokenAccountValue(for: credentials) else { return }
        let trimmedEmail = credentials.email?.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = (trimmedEmail?.isEmpty == false) ? trimmedEmail : nil
        let data = self.tokenAccountsData(for: .antigravity)
        let label = email ?? "Google Account \((data?.accounts.count ?? 0) + 1)"
        if let email,
           let data,
           let index = data.accounts.firstIndex(where: { account in
               account.externalIdentifier == email
           })
        {
            let account = data.accounts[index]
            self.updateTokenAccount(
                provider: .antigravity,
                accountID: account.id,
                label: label,
                token: token,
                externalIdentifier: .some(email))
            self.setActiveTokenAccountIndex(index, for: .antigravity)
        } else {
            self.addTokenAccount(
                provider: .antigravity,
                label: label,
                token: token,
                externalIdentifier: email)
        }
    }
}
