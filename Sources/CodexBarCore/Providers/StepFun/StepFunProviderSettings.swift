import Foundation

public enum StepFunRegion: String, Codable, CaseIterable, Sendable {
    case chinaMainland = "cn"
    case international = "intl"

    public var host: String {
        self == .international ? "platform.stepfun.ai" : "platform.stepfun.com"
    }

    var platformURL: URL {
        URL(string: "https://\(self.host)")!
    }

    public var dashboardURL: URL {
        self.platformURL.appendingPathComponent("plan-usage")
    }

    var appID: String {
        self == .international ? "20700" : "10300"
    }

    /// The original unscoped login cache belongs exclusively to the mainland platform.
    public var cookieCacheScope: CookieHeaderCache.Scope? {
        self == .international ? .providerVariant("stepfun.intl") : nil
    }
}

extension ProviderConfig {
    /// StepFun already stores its manual Oasis-Token in the generic region field.
    public var stepfunRegion: StepFunRegion {
        get { self.extensionValue(forKey: "stepfunRegion") ?? .chinaMainland }
        set { self.setExtensionValue(newValue, forKey: "stepfunRegion") }
    }

    package func stepfunCacheScope(for region: StepFunRegion) -> CookieHeaderCache.Scope? {
        guard let id = self.extensionValue(UUID.self, forKey: "stepfunSession-\(region.rawValue)") else {
            return region.cookieCacheScope
        }
        return .providerVariant("stepfun.\(region.rawValue).\(id)")
    }

    /// An older in-flight login can still write to its old scope after deletion.
    package mutating func invalidateStepFunSession(for region: StepFunRegion) {
        CookieHeaderCache.clear(provider: .stepfun, scope: self.stepfunCacheScope(for: region))
        self.rotateStepFunSessionScope(for: region)
    }

    package mutating func rotateStepFunSessionScope(for region: StepFunRegion) {
        self.setExtensionValue(UUID(), forKey: "stepfunSession-\(region.rawValue)")
    }

    package var stepfunPasswordOwnerRegion: StepFunRegion? {
        if let storedOwner = self.extensionValue(StepFunRegion.self, forKey: "stepfunPasswordRegion") {
            return storedOwner
        }
        guard self.sanitizedCookieHeader != nil, self.sanitizedAPIKey != nil else { return nil }
        return .chinaMainland
    }

    /// Only the old CLI stored a manual token in the password slot.
    package var stepfunLegacyToken: String? {
        guard self.cookieSource == .manual, self.sanitizedAPIKey == nil,
              self.extensionValues["stepfunPasswordRegion"] == nil else { return nil }
        return self.sanitizedCookieHeader
    }

    public var stepfunPassword: String? {
        get {
            let storedOwner = self.extensionValue(StepFunRegion.self, forKey: "stepfunPasswordRegion")
            guard storedOwner != nil || self.sanitizedAPIKey != nil else { return nil }
            // Before regional selection, every saved password belonged to the mainland gateway.
            let owner = storedOwner ?? .chinaMainland
            guard owner == self.stepfunRegion else { return nil }
            return self.sanitizedCookieHeader
        }
        set {
            self.cookieHeader = newValue
            self.setExtensionValue(newValue == nil ? nil : self.stepfunRegion, forKey: "stepfunPasswordRegion")
        }
    }
}

public struct StepFunProviderSettings: Sendable {
    public let region: StepFunRegion
    public let cookieSource: ProviderCookieSource
    public let manualToken: String
    public let username: String
    public let password: String
    package internal(set) var cacheScope: CookieHeaderCache.Scope?

    public init(
        region: StepFunRegion = .chinaMainland,
        cookieSource: ProviderCookieSource = .auto,
        manualToken: String = "",
        username: String = "",
        password: String = "")
    {
        self.region = region
        self.cookieSource = cookieSource
        self.manualToken = manualToken
        self.username = username
        self.password = password
        self.cacheScope = region.cookieCacheScope
    }
}

public enum StepFunProviderSettingsKey: ProviderSettingsSectionKey {
    public static let providerID = ProviderInstanceID.stepfun
    public typealias Section = StepFunProviderSettings
}

extension ProviderSettingsSnapshot {
    public typealias StepFunProviderSettings = CodexBarCore.StepFunProviderSettings
    public var stepfun: StepFunProviderSettings? {
        self[StepFunProviderSettingsKey.self]
    }

    public static func make(stepfun: StepFunProviderSettings?) -> Self {
        self.make(stepfun, for: StepFunProviderSettingsKey.self)
    }
}

extension ProviderSettingsSnapshotContribution {
    public static func stepfun(_ section: StepFunProviderSettings) -> Self {
        Self(section, for: StepFunProviderSettingsKey.self)
    }
}
