import Foundation

public enum AlibabaTokenPlanAPIRegion: String, CaseIterable, Sendable {
    case international = "intl"
    case chinaMainland = "cn"
    case internationalPersonal = "intl-personal"
    case chinaMainlandPersonal = "cn-personal"

    public var displayName: String {
        switch self {
        case .international:
            "International — Team (modelstudio.console.alibabacloud.com)"
        case .chinaMainland:
            "China mainland — Team (bailian.console.aliyun.com)"
        case .internationalPersonal:
            "International — Personal/Solo (modelstudio.console.alibabacloud.com)"
        case .chinaMainlandPersonal:
            "China mainland — Personal/Solo (bailian.console.aliyun.com)"
        }
    }

    var gateway: AlibabaCodingPlanAPIRegion {
        switch self {
        case .international, .internationalPersonal: .international
        case .chinaMainland, .chinaMainlandPersonal: .chinaMainland
        }
    }

    public var gatewayBaseURLString: String {
        self.gateway.gatewayBaseURLString
    }

    public var quotaBaseURLString: String {
        self.usesPersonalTokenPlanAPI ? self.gateway.consoleRPCBaseURLString : self.gatewayBaseURLString
    }

    public var dashboardOriginURLString: String {
        self.gatewayBaseURLString
    }

    public var dashboardURL: URL {
        let path = self.currentRegionID + (self.gateway == .international ? "/" : "")
        let suffix = self.usesPersonalTokenPlanAPI ? "/personal" : ""
        return URL(string: "\(self.gatewayBaseURLString)/\(path)?tab=plan#/efm/subscription/token-plan\(suffix)")!
    }

    public var currentRegionID: String {
        self.gateway.currentRegionID
    }

    public var cliConsoleSite: String {
        self.gateway == .international ? "international" : "domestic"
    }

    public var tokenPlanProductCode: String {
        switch self {
        case .international:
            "sfm_tokenplanteams_dp_intl"
        case .chinaMainland:
            "sfm_tokenplanteams_dp_cn"
        case .internationalPersonal:
            "sfm_tokenplansolo_public_intl"
        case .chinaMainlandPersonal:
            "sfm_tokenplansolo_public_cn"
        }
    }

    var addOnCommodityCode: String {
        OneConsoleAddOn.commodityCode(mainland: self.gateway == .chinaMainland)
    }

    public var usesPersonalTokenPlanAPI: Bool {
        switch self {
        case .international, .chinaMainland:
            false
        case .internationalPersonal, .chinaMainlandPersonal:
            true
        }
    }

    public var personalAPIAction: String {
        self.gateway.consoleRPCAction
    }

    public var personalConsoleSite: String {
        switch self {
        case .international, .internationalPersonal:
            // This is Alibaba's live console contract, including its historical spelling.
            "MODELSTUDIO_ALBABACLOUD"
        case .chinaMainland, .chinaMainlandPersonal:
            "BAILIAN_ALIYUN"
        }
    }

    public var cookieCacheScope: CookieHeaderCache.Scope {
        // Older headers could come from endpoint overrides and no longer carry their original domains.
        .providerVariant("alibaba-token-plan.v2.\(self.rawValue)")
    }
}
