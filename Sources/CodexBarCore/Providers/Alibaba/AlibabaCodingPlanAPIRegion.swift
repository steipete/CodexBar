import Foundation

public enum AlibabaCodingPlanAPIRegion: String, CaseIterable, Sendable {
    case international = "intl"
    case chinaMainland = "cn"

    private static let endpointPath = "data/api.json"

    public var displayName: String {
        switch self {
        case .international:
            "International (modelstudio.console.alibabacloud.com)"
        case .chinaMainland:
            "China mainland (bailian.console.aliyun.com)"
        }
    }

    public var gatewayBaseURLString: String {
        "https://\(self.consoleDomain)"
    }

    public var dashboardURL: URL {
        URL(string: self.consoleRefererURL.absoluteString + "#/efm/coding_plan")!
    }

    public var consoleDomain: String {
        switch self {
        case .international:
            "modelstudio.console.alibabacloud.com"
        case .chinaMainland:
            "bailian.console.aliyun.com"
        }
    }

    public var consoleSite: String {
        switch self {
        case .international:
            "MODELSTUDIO_ALIBABACLOUD"
        case .chinaMainland:
            "BAILIAN_ALIYUN"
        }
    }

    public var consoleRefererURL: URL {
        let tab = self == .international ? "coding-plan" : "model"
        return URL(string: "\(self.gatewayBaseURLString)/\(self.currentRegionID)/?tab=\(tab)")!
    }

    public var quotaURL: URL {
        var components = URLComponents(string: self.gatewayBaseURLString)!
        components.path = "/" + Self.endpointPath
        components.queryItems = [
            URLQueryItem(name: "action", value: self.consoleQuotaAPIName),
            URLQueryItem(name: "product", value: "broadscope-bailian"),
            URLQueryItem(name: "api", value: "queryCodingPlanInstanceInfoV2"),
            URLQueryItem(name: "currentRegionId", value: self.currentRegionID),
        ]
        return components.url!
    }

    public var consoleRPCBaseURLString: String {
        switch self {
        case .international:
            "https://bailian-singapore-cs.alibabacloud.com"
        case .chinaMainland:
            "https://bailian-cs.console.aliyun.com"
        }
    }

    public var consoleRPCURL: URL {
        var components = URLComponents(string: self.consoleRPCBaseURLString)!
        components.path = "/" + Self.endpointPath
        components.queryItems = [
            URLQueryItem(name: "action", value: self.consoleRPCAction),
            URLQueryItem(name: "product", value: self.consoleRPCProduct),
            URLQueryItem(name: "api", value: self.consoleQuotaAPIName),
            URLQueryItem(name: "_v", value: "undefined"),
        ]
        return components.url!
    }

    public var consoleRPCAction: String {
        switch self {
        case .international:
            "IntlBroadScopeAspnGateway"
        case .chinaMainland:
            "BroadScopeAspnGateway"
        }
    }

    public var consoleRPCProduct: String {
        "sfm_bailian"
    }

    public var consoleQuotaAPIName: String {
        "zeldaEasy.broadscope-bailian.codingPlan.queryCodingPlanInstanceInfoV2"
    }

    public var commodityCode: String {
        switch self {
        case .international:
            "sfm_codingplan_public_intl"
        case .chinaMainland:
            "sfm_codingplan_public_cn"
        }
    }

    public var currentRegionID: String {
        switch self {
        case .international:
            "ap-southeast-1"
        case .chinaMainland:
            "cn-beijing"
        }
    }

    public var cookieCacheScope: CookieHeaderCache.Scope {
        .providerVariant("alibaba.\(self.rawValue)")
    }
}

enum AlibabaConsoleURL {
    static func replacingHost(of target: URL, with host: String?) -> URL {
        guard let host, let base = ProviderEndpointOverrideValidator.normalizedHTTPSURL(from: host),
              var components = URLComponents(url: base, resolvingAgainstBaseURL: false),
              let route = URLComponents(url: target, resolvingAgainstBaseURL: false) else { return target }
        components.path = route.path
        components.percentEncodedQuery = route.percentEncodedQuery
        components.fragment = route.fragment
        return components.url ?? target
    }
}
