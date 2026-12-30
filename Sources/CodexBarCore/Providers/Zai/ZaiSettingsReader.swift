import Foundation

public struct ZaiSettingsReader: Sendable {
    public static let apiTokenKey = "Z_AI_API_KEY"
    public static let bigModelAPITokenKeys = [
        "BIGMODEL_API_KEY",
        "ZHIPU_API_KEY",
        "ZHIPUAI_API_KEY",
        "GLM_API_KEY",
    ]
    public static let bigModelAPIKeyRelativePaths = [
        ".coding-relay/glm-api-key",
        ".config/bigmodel/api_key",
        ".config/zhipu/api_key",
    ]
    public static let apiHostKey = "Z_AI_API_HOST"
    public static let quotaURLKey = "Z_AI_QUOTA_URL"
    public static let balanceURLKey = "Z_AI_BALANCE_URL"
    public static let bigModelOrganizationKey = "Z_AI_BIGMODEL_ORGANIZATION"
    public static let bigModelProjectKey = "Z_AI_BIGMODEL_PROJECT"

    public static func apiToken(
        environment: [String: String] = ProcessInfo.processInfo.environment) -> String?
    {
        self.apiToken(for: self.inferredRegion(environment: environment), environment: environment)
    }

    public static func apiToken(
        for region: ZaiAPIRegion,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> String?
    {
        if let token = SettingsValue.cleaned(environment[self.apiTokenKey]) {
            return token
        }
        guard region == .bigmodelCN else { return nil }
        if let token = SettingsValue.first(in: environment, keys: self.bigModelAPITokenKeys) {
            return token
        }
        for relativePath in self.bigModelAPIKeyRelativePaths {
            let url = homeDirectory.appendingPathComponent(relativePath, isDirectory: false)
            guard FileManager.default.isReadableFile(atPath: url.path),
                  let raw = try? String(contentsOf: url, encoding: .utf8),
                  let token = SettingsValue.cleaned(raw.split(whereSeparator: \.isNewline).first.map(String.init))
            else { continue }
            return token
        }
        return nil
    }

    public static func apiHost(
        environment: [String: String] = ProcessInfo.processInfo.environment) -> String?
    {
        SettingsValue.cleaned(environment[self.apiHostKey])
    }

    public static func quotaURL(
        environment: [String: String] = ProcessInfo.processInfo.environment) -> URL?
    {
        SettingsValue.cleaned(environment[self.quotaURLKey])
            .flatMap(ProviderEndpointOverrideValidator.normalizedHTTPSURL)
    }

    public static func balanceURL(
        environment: [String: String] = ProcessInfo.processInfo.environment) -> URL?
    {
        SettingsValue.cleaned(environment[self.balanceURLKey])
            .flatMap(ProviderEndpointOverrideValidator.normalizedHTTPSURL)
    }

    public static func validateEndpointOverrides(
        environment: [String: String] = ProcessInfo.processInfo.environment) throws
    {
        try self.validateOverrides([self.quotaURLKey, self.apiHostKey, self.balanceURLKey], environment: environment)
    }

    public static func validateEndpointOverrides(
        region: ZaiAPIRegion,
        environment: [String: String] = ProcessInfo.processInfo.environment) throws
    {
        try self.validateOverrides(
            [self.quotaURLKey, self.apiHostKey, self.balanceURLKey], region: region, environment: environment)
    }

    public static func validateQuotaEndpointOverride(
        environment: [String: String] = ProcessInfo.processInfo.environment) throws
    {
        try self.validateOverrides([self.quotaOverrideKey(environment)], environment: environment)
    }

    public static func validateQuotaEndpointOverride(
        region: ZaiAPIRegion,
        environment: [String: String] = ProcessInfo.processInfo.environment) throws
    {
        try self.validateOverrides([self.quotaOverrideKey(environment)], region: region, environment: environment)
    }

    public static func validateAPIHostEndpointOverride(
        environment: [String: String] = ProcessInfo.processInfo.environment) throws
    {
        try self.validateOverrides([self.apiHostKey], environment: environment)
    }

    public static func validateAPIHostEndpointOverride(
        region: ZaiAPIRegion,
        environment: [String: String] = ProcessInfo.processInfo.environment) throws
    {
        try self.validateOverrides([self.apiHostKey], region: region, environment: environment)
    }

    /// A full quota URL supersedes the host only for quota requests.
    private static func quotaOverrideKey(_ environment: [String: String]) -> String {
        SettingsValue.cleaned(environment[self.quotaURLKey]) == nil ? self.apiHostKey : self.quotaURLKey
    }

    private static func validateOverrides(
        _ keys: [String], region: ZaiAPIRegion? = nil, environment: [String: String]) throws
    {
        for key in keys {
            guard let raw = SettingsValue.cleaned(environment[key]) else { continue }
            guard let url = ProviderEndpointOverrideValidator.normalizedHTTPSURL(from: raw) else {
                throw ZaiSettingsError.invalidEndpointOverride(key)
            }
            if key != self.balanceURLKey, let region, let known = ZaiAPIRegion.matching(url), known != region {
                throw ZaiSettingsError.endpointRegionMismatch(key, region)
            }
        }
    }

    public static func inferredRegion(
        environment: [String: String] = ProcessInfo.processInfo.environment) -> ZaiAPIRegion
    {
        let url = self.quotaURL(environment: environment)
            ?? self.apiHost(environment: environment).flatMap(ProviderEndpointOverrideValidator.normalizedHTTPSURL)
        return url.flatMap(ZaiAPIRegion.matching) ?? .global
    }
}

public enum ZaiSettingsError: LocalizedError, Sendable, Equatable {
    case missingToken
    case invalidEndpointOverride(String)
    case endpointRegionMismatch(String, ZaiAPIRegion)

    public var errorDescription: String? {
        switch self {
        case .missingToken:
            "z.ai API token not found. Set apiKey in ~/.codexbar/config.json or Z_AI_API_KEY."
        case let .invalidEndpointOverride(key):
            "z.ai endpoint override \(key) must use HTTPS or a bare host."
        case let .endpointRegionMismatch(key, region):
            "z.ai endpoint override \(key) does not match the selected \(region.displayName) region."
        }
    }
}
