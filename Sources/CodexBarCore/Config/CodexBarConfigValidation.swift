import Foundation

public enum CodexBarConfigIssueSeverity: String, Codable, Sendable {
    case warning
    case error
}

public struct CodexBarConfigIssue: Codable, Sendable, Equatable {
    public let severity: CodexBarConfigIssueSeverity
    public let provider: UsageProvider?
    public let field: String?
    public let code: String
    public let message: String

    public init(
        severity: CodexBarConfigIssueSeverity,
        provider: UsageProvider?,
        field: String?,
        code: String,
        message: String)
    {
        self.severity = severity
        self.provider = provider
        self.field = field
        self.code = code
        self.message = message
    }
}

public enum CodexBarConfigValidator {
    public static func validate(_ config: CodexBarConfig) -> [CodexBarConfigIssue] {
        var issues: [CodexBarConfigIssue] = []

        if config.version != CodexBarConfig.currentVersion {
            issues.append(CodexBarConfigIssue(
                severity: .error,
                provider: nil,
                field: "version",
                code: "version_mismatch",
                message: "Unsupported config version \(config.version)."))
        }

        for entry in config.providers {
            self.validateProvider(entry, issues: &issues)
        }
        self.validateHooks(config.hooks, issues: &issues)

        return issues
    }

    private static func validateHooks(_ hooks: HooksConfig?, issues: inout [CodexBarConfigIssue]) {
        guard let hooks else { return }
        func report(_ field: String, code: String, _ message: String) {
            issues.append(CodexBarConfigIssue(
                severity: .error,
                provider: nil,
                field: field,
                code: code,
                message: message))
        }

        if hooks.events.count > HooksConfig.maximumRuleCount {
            report(
                "hooks.events",
                code: "too_many_hook_rules",
                "Hooks support at most \(HooksConfig.maximumRuleCount) rules.")
        }

        var seenIDs: Set<String> = []
        for (index, rule) in hooks.events.enumerated() {
            let field = "hooks.events[\(index)]"
            if !seenIDs.insert(rule.id).inserted {
                report(field, code: "duplicate_hook_id", "Hook rule IDs must be unique.")
            }
            if !rule.hasValidExecutablePath {
                report(
                    "\(field).executable",
                    code: "invalid_hook_executable",
                    "Hook executables must use a non-empty absolute path.")
            }
            if !rule.hasKnownProvider {
                report(
                    "\(field).provider",
                    code: "invalid_hook_provider",
                    "Hook provider '\(rule.provider ?? "")' is not recognized.")
            }
            if !rule.hasValidThreshold {
                report(
                    "\(field).threshold",
                    code: "invalid_hook_threshold",
                    "Hook thresholds must be greater than 0 and at most 1.")
            }
            if !rule.hasValidTimeout {
                report(
                    "\(field).timeoutSeconds",
                    code: "invalid_hook_timeout",
                    "Hook timeouts must be between 0.1 and 300 seconds.")
            }
            if !rule.hasValidCommandShape {
                report(
                    field,
                    code: "invalid_hook_command_size",
                    "Hook IDs, arguments, or aggregate command size exceed supported limits.")
            }
        }
    }

    private static func validateProvider(_ entry: ProviderConfig, issues: inout [CodexBarConfigIssue]) {
        let provider = entry.id.firstPartyProvider
        func report(
            _ field: String,
            code: String,
            severity: CodexBarConfigIssueSeverity = .warning,
            _ message: String)
        {
            issues.append(CodexBarConfigIssue(
                severity: severity,
                provider: provider,
                field: field,
                code: code,
                message: message))
        }

        guard let provider else {
            report(
                "id",
                code: "unsupported_provider",
                severity: .error,
                "Provider \(entry.id.rawValue) has no first-party implementation.")
            return
        }
        let descriptor = ProviderDescriptorRegistry.descriptor(for: provider)
        let supportedSources = descriptor.fetchPlan.sourceModes
        let supportsWeb = supportedSources.contains(.auto) || supportedSources.contains(.web)
        let supportsAPI = supportedSources.contains(.api)
        let tokenField = descriptor.credentials?.manualTokenField

        if let source = entry.source, !supportedSources.contains(source) {
            report(
                "source",
                code: "unsupported_source",
                severity: .error,
                "Source \(source.rawValue) is not supported for \(provider.rawValue).")
        }
        if self.isSet(entry.apiKey), !supportsAPI, tokenField == nil {
            report(
                "apiKey",
                code: "api_key_unused",
                "apiKey is set but \(provider.rawValue) does not support api source.")
        }
        if entry.source == .api, !supportsAPI {
            report(
                "source",
                code: "api_source_unsupported",
                severity: .error,
                "Source api is not supported for \(provider.rawValue).")
        }
        if entry.source == .api, descriptor.credentials?.requiresAPIKeyForAPISource ?? true,
           !self.hasConfiguredAPICredential(entry, provider: provider)
        {
            report(
                "apiKey",
                code: "api_key_missing",
                "Source api is selected but apiKey is missing for \(provider.rawValue).")
        }
        if entry.cookieSource != nil, !supportsWeb {
            report(
                "cookieSource",
                code: "cookie_source_unused",
                "cookieSource is set but \(provider.rawValue) does not use web cookies.")
        }
        if self.isSet(entry.cookieHeader), !supportsWeb {
            report(
                "cookieHeader",
                code: "cookie_header_unused",
                "cookieHeader is set but \(provider.rawValue) does not use web cookies.")
        }
        let manualToken = entry[keyPath: tokenField ?? \ProviderConfig.cookieHeader]
        let hasManualToken = self.isSet(manualToken) || (provider == .stepfun && entry.stepfunLegacyToken != nil)
        if entry.cookieSource == .manual, !hasManualToken {
            report(
                "cookieHeader",
                code: "cookie_header_missing",
                "cookieSource manual is set but cookieHeader is missing for \(provider.rawValue).")
        }
        if self.isSet(entry.secretKey), descriptor.credentials?.usesSecretKey != true {
            report(
                "secretKey",
                code: "secret_key_unused",
                "secretKey is set but only bedrock and doubao use secretKey.")
        }

        issues.append(contentsOf: descriptor.credentials?.validateConfig(entry) ?? [])

        if self.isSet(entry.region), descriptor.credentials?.usesRegion != true, tokenField != \ProviderConfig.region {
            report(
                "region",
                code: "region_unused",
                "region is set but \(provider.rawValue) does not use regions.")
        }
        if self.isSet(entry.workspaceID), descriptor.config.workspaceIDValidationOrder == nil {
            report(
                "workspaceID",
                code: "workspace_unused",
                "workspaceID is set but only \(self.workspaceIDProviderList) support workspaceID.")
        }
        if self.isSet(entry.enterpriseHost), !descriptor.config.supportsEnterpriseHost {
            report(
                "enterpriseHost",
                code: "enterprise_host_unused",
                "enterpriseHost is set but only \(self.enterpriseHostProviderList) support enterpriseHost.")
        }
        if let tokenAccounts = entry.tokenAccounts, !tokenAccounts.accounts.isEmpty,
           TokenAccountSupportCatalog.support(for: provider) == nil
        {
            report(
                "tokenAccounts",
                code: "token_accounts_unused",
                "tokenAccounts are set but \(provider.rawValue) does not support token accounts.")
        }
    }

    private static func isSet(_ value: String?) -> Bool {
        value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    private static func hasConfiguredAPICredential(_ entry: ProviderConfig, provider: UsageProvider) -> Bool {
        self.isSet(entry.apiKey) || entry.tokenAccounts?.accounts.contains { account in
            let token = account.token.trimmingCharacters(in: .whitespacesAndNewlines)
            return !token.isEmpty
                && TokenAccountSupportCatalog.envOverride(for: provider, token: token)?.isEmpty == false
        } == true
    }

    private static var workspaceIDProviderList: String {
        let providers = ProviderDescriptorRegistry.all
            .compactMap { descriptor -> (UsageProvider, Int)? in
                guard let order = descriptor.config.workspaceIDValidationOrder else { return nil }
                return (descriptor.id, order)
            }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
        return self.formattedProviderList(providers)
    }

    private static var enterpriseHostProviderList: String {
        let providers = ProviderDescriptorRegistry.all
            .filter(\.config.supportsEnterpriseHost)
            .map(\.id)
            .sorted { $0.rawValue < $1.rawValue }
        return self.formattedProviderList(providers)
    }

    private static func formattedProviderList(_ providers: [UsageProvider]) -> String {
        let names = providers.map(\.rawValue)
        guard let last = names.last else { return "" }
        guard names.count > 1 else { return last }
        return "\(names.dropLast().joined(separator: ", ")), and \(last)"
    }
}
