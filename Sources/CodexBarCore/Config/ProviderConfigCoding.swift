import Foundation

extension ProviderConfig {
    private enum CodingKeys: String, CodingKey {
        case id
        case enabled
        case source
        case extrasEnabled
        case apiKey
        case secretKey
        case cookieHeader
        case cookieSource
        case region
        case workspaceID
        case enterpriseHost
        case tokenAccounts
        case quotaWarnings
        case accentColor
        case hiddenUsageItemIDs
        case modelRateLimits
        case pluginSettings
        case pluginSecrets
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(ProviderInstanceID.self, forKey: .id)
        self.enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled)
        self.source = try container.decodeIfPresent(ProviderSourceMode.self, forKey: .source)
        self.extrasEnabled = try container.decodeIfPresent(Bool.self, forKey: .extrasEnabled)
        self.apiKey = try container.decodeIfPresent(String.self, forKey: .apiKey)
        self.secretKey = try container.decodeIfPresent(String.self, forKey: .secretKey)
        self.cookieHeader = try container.decodeIfPresent(String.self, forKey: .cookieHeader)
        self.cookieSource = try container.decodeIfPresent(ProviderCookieSource.self, forKey: .cookieSource)
        self.region = try container.decodeIfPresent(String.self, forKey: .region)
        self.workspaceID = try container.decodeIfPresent(String.self, forKey: .workspaceID)
        self.enterpriseHost = try container.decodeIfPresent(String.self, forKey: .enterpriseHost)
        self.tokenAccounts = try container.decodeIfPresent(ProviderTokenAccountData.self, forKey: .tokenAccounts)
        self.quotaWarnings = try container.decodeIfPresent(QuotaWarningConfig.self, forKey: .quotaWarnings)
        self.accentColor = try container.decodeIfPresent(String.self, forKey: .accentColor)
        self.hiddenUsageItemIDs = try container.decodeIfPresent([String].self, forKey: .hiddenUsageItemIDs)
        self.modelRateLimits = try container.decodeIfPresent([ProviderModelRateLimit].self, forKey: .modelRateLimits)
            .map(ProviderModelRateLimit.validated)
        self.pluginSettings = try container.decodeIfPresent([String: String].self, forKey: .pluginSettings)
        self.pluginSecrets = try container.decodeIfPresent([String: String].self, forKey: .pluginSecrets)

        let extensions = try decoder.container(keyedBy: ProviderConfigCodingKey.self)
        self.extensionValues = try extensions.allKeys.reduce(into: [:]) { values, key in
            guard CodingKeys(stringValue: key.stringValue) == nil, try !extensions.decodeNil(forKey: key)
            else { return }
            values[key.stringValue] = try extensions.decode(ProviderConfigExtensionValue.self, forKey: key)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.id, forKey: .id)
        try container.encodeIfPresent(self.enabled, forKey: .enabled)
        try container.encodeIfPresent(self.source, forKey: .source)
        try container.encodeIfPresent(self.extrasEnabled, forKey: .extrasEnabled)
        try container.encodeIfPresent(self.apiKey, forKey: .apiKey)
        try container.encodeIfPresent(self.secretKey, forKey: .secretKey)
        try container.encodeIfPresent(self.cookieHeader, forKey: .cookieHeader)
        try container.encodeIfPresent(self.cookieSource, forKey: .cookieSource)
        try container.encodeIfPresent(self.region, forKey: .region)
        try container.encodeIfPresent(self.workspaceID, forKey: .workspaceID)
        try container.encodeIfPresent(self.enterpriseHost, forKey: .enterpriseHost)
        try container.encodeIfPresent(self.tokenAccounts, forKey: .tokenAccounts)
        try container.encodeIfPresent(self.quotaWarnings, forKey: .quotaWarnings)
        try container.encodeIfPresent(self.accentColor, forKey: .accentColor)
        try container.encodeIfPresent(self.hiddenUsageItemIDs, forKey: .hiddenUsageItemIDs)
        if let limits = self.modelRateLimits, !limits.isEmpty {
            try container.encode(limits, forKey: .modelRateLimits)
        }
        try container.encodeIfPresent(self.pluginSettings, forKey: .pluginSettings)
        try container.encodeIfPresent(self.pluginSecrets, forKey: .pluginSecrets)
        var extensions = encoder.container(keyedBy: ProviderConfigCodingKey.self)
        for (key, value) in self.extensionValues {
            try extensions.encode(value, forKey: .init(key))
        }
    }

    func extensionValue<Value: Codable>(_ type: Value.Type = Value.self, forKey key: String) -> Value? {
        guard let value = self.extensionValues[key],
              let data = try? JSONEncoder().encode(value)
        else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    mutating func setExtensionValue(_ value: (some Codable)?, forKey key: String) {
        precondition(CodingKeys(stringValue: key) == nil, "Provider extension key collides with a generic key")
        guard let value else {
            self.extensionValues[key] = nil
            return
        }
        guard let data = try? JSONEncoder().encode(value),
              let encoded = try? JSONDecoder().decode(ProviderConfigExtensionValue.self, from: data)
        else {
            assertionFailure("Provider config extension value must be JSON encodable")
            return
        }
        self.extensionValues[key] = encoded
    }
}

struct ProviderConfigCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil

    init(_ stringValue: String) {
        self.stringValue = stringValue
    }

    init?(stringValue: String) {
        self.init(stringValue)
    }

    init?(intValue: Int) {
        nil
    }
}

enum ProviderConfigExtensionValue: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case integer(Int64)
    case number(Double)
    case string(String)
    case array([Self])
    case object([String: Self])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .integer(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([Self].self) {
            self = .array(value)
        } else {
            self = try .object(container.decode([String: Self].self))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .bool(value): try container.encode(value)
        case let .integer(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .string(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        }
    }

    func requiringExactNumbers() throws -> Self {
        switch self {
        case .integer, .number:
            throw EncodingError.invalidValue("opaque number", .init(
                codingPath: [],
                debugDescription: "Use CodexBarConfig.decode(from:) and encodedData() for opaque JSON."))
        case let .array(values):
            _ = try values.map { try $0.requiringExactNumbers() }
        case let .object(values):
            _ = try values.mapValues { try $0.requiringExactNumbers() }
        default: break
        }
        return self
    }
}
