import Foundation

public enum StepFunRegion: String, CaseIterable, Sendable, Equatable {
    case chinaMainland = "cn"
    case international

    public var displayName: String {
        switch self {
        case .chinaMainland: "China mainland (platform.stepfun.com)"
        case .international: "International (platform.stepfun.ai)"
        }
    }

    public var platformBaseURL: URL {
        switch self {
        case .chinaMainland: URL(string: "https://platform.stepfun.com")!
        case .international: URL(string: "https://platform.stepfun.ai")!
        }
    }

    public var apiBaseURL: URL {
        switch self {
        case .chinaMainland: URL(string: "https://api.stepfun.com")!
        case .international: URL(string: "https://api.stepfun.ai")!
        }
    }

    public var dashboardURL: URL {
        self.platformBaseURL.appendingPathComponent("account-overview")
    }

    public var cookieDomains: [String] {
        [self.platformBaseURL.host ?? ""]
    }

    public var usageURL: URL {
        self.platformBaseURL.appendingPathComponent(
            "api/step.openapi.devcenter.Dashboard/QueryStepPlanRateLimit")
    }

    public var planStatusURL: URL {
        self.platformBaseURL.appendingPathComponent(
            "api/step.openapi.devcenter.Dashboard/GetStepPlanStatus")
    }

    public var registerDeviceURL: URL {
        self.platformBaseURL.appendingPathComponent(
            "passport/proto.api.passport.v1.PassportService/RegisterDevice")
    }

    public var loginURL: URL {
        self.platformBaseURL.appendingPathComponent(
            "passport/proto.api.passport.v1.PassportService/SignInByPassword")
    }

    public var refreshTokenURL: URL {
        self.platformBaseURL.appendingPathComponent(
            "passport/proto.api.passport.v1.PassportService/RefreshToken")
    }

    public var stepPlanAPIURL: URL {
        self.apiBaseURL.appendingPathComponent("step_plan/v1")
    }

    /// China keeps the historical unscoped cache so existing upgrades retain their token.
    /// International sessions use a variant scope to prevent cross-region credential reuse.
    public var cookieCacheScope: CookieHeaderCache.Scope? {
        self == .chinaMainland ? nil : .providerVariant("stepfun-international")
    }
}
