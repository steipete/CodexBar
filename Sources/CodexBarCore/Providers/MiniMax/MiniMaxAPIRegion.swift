import Foundation

public enum MiniMaxAPIRegion: String, CaseIterable, Sendable {
    case global
    case chinaMainland = "cn"

    static let codingPlanPath = "user-center/payment/coding-plan"
    static let codingPlanQuery = "cycle_type=3"
    static let remainsPath = "v1/api/openplatform/coding_plan/remains"
    private static let tokenPlanRemainsPath = "v1/token_plan/remains"
    static let billingHistoryPath = "account/amount"

    public var displayName: String {
        switch self {
        case .global:
            "Global (platform.minimax.io)"
        case .chinaMainland:
            "China mainland (platform.minimaxi.com)"
        }
    }

    public var baseURLString: String {
        switch self {
        case .global:
            "https://platform.minimax.io"
        case .chinaMainland:
            "https://platform.minimaxi.com"
        }
    }

    public var apiBaseURLString: String {
        switch self {
        case .global:
            "https://api.minimax.io"
        case .chinaMainland:
            "https://api.minimaxi.com"
        }
    }

    var webBaseURLString: String {
        switch self {
        case .global: "https://www.minimax.io"
        case .chinaMainland: "https://www.minimaxi.com"
        }
    }

    public var codingPlanURL: URL {
        if self == .chinaMainland { return URL(string: "https://platform.minimax.cn/console/usage")! }
        var components = URLComponents(string: self.baseURLString)!
        components.path = "/" + Self.codingPlanPath
        components.query = Self.codingPlanQuery
        return components.url!
    }

    public var remainsURL: URL {
        URL(string: self.baseURLString)!.appendingPathComponent(Self.remainsPath)
    }

    public var apiRemainsURL: URL {
        URL(string: self.apiBaseURLString)!.appendingPathComponent(Self.remainsPath)
    }

    public var tokenPlanRemainsURL: URL {
        URL(string: self.apiBaseURLString)!.appendingPathComponent(Self.tokenPlanRemainsPath)
    }

    public var dashboardURL: URL {
        self.codingPlanURL
    }

    public var cookieCacheScope: CookieHeaderCache.Scope? {
        switch self {
        case .global:
            nil
        case .chinaMainland:
            .providerVariant("minimax.cn")
        }
    }

    public var cookieDomains: [String] {
        switch self {
        case .global:
            [
                "platform.minimax.io",
                "openplatform.minimax.io",
                "account.minimax.io",
                "www.minimax.io",
                "minimax.io",
            ]
        case .chinaMainland:
            [
                "platform.minimax.cn",
                "account.minimax.cn",
                "www.minimax.cn",
                "minimax.cn",
                "platform.minimaxi.com",
                "openplatform.minimaxi.com",
                "account.minimaxi.com",
                "www.minimaxi.com",
                "minimaxi.com",
            ]
        }
    }

    public var localStorageOrigins: [String] {
        switch self {
        case .global:
            [
                "https://platform.minimax.io",
                "https://www.minimax.io",
                "https://minimax.io",
            ]
        case .chinaMainland:
            [
                "https://platform.minimax.cn",
                "https://www.minimax.cn",
                "https://minimax.cn",
                "https://platform.minimaxi.com",
                "https://www.minimaxi.com",
                "https://minimaxi.com",
            ]
        }
    }

    var localStorageDomainTokens: [String] {
        switch self {
        case .global:
            ["minimax.io"]
        case .chinaMainland:
            ["minimaxi.com", "minimax.cn"]
        }
    }

    public static func matching(host: String) -> MiniMaxAPIRegion? {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let extractedHost = URL(string: "https://\(trimmed)")?.host ?? trimmed
        let normalized = extractedHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if normalized == "minimaxi.com" || normalized.hasSuffix(".minimaxi.com") ||
            normalized == "minimax.cn" || normalized.hasSuffix(".minimax.cn")
        {
            return .chinaMainland
        }
        if normalized == "minimax.io" || normalized.hasSuffix(".minimax.io") {
            return .global
        }
        return nil
    }

    public static func matching(_ url: URL) -> MiniMaxAPIRegion? {
        guard let host = url.host else { return nil }
        return self.matching(host: host)
    }

    public func billingHistoryURL(page: Int, limit: Int) -> URL {
        var components = URLComponents(string: self.baseURLString)!
        components.path = "/" + Self.billingHistoryPath
        components.queryItems = [
            URLQueryItem(name: "page", value: "\(page)"),
            URLQueryItem(name: "limit", value: "\(limit)"),
            URLQueryItem(name: "aggregate", value: "false"),
        ]
        return components.url!
    }
}
