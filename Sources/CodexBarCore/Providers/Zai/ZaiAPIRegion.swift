import Foundation

public enum ZaiAPIRegion: String, CaseIterable, Sendable {
    case global
    case bigmodelCN = "bigmodel-cn"

    fileprivate static let quotaPath = "api/monitor/usage/quota/limit"
    fileprivate static let modelUsagePath = "api/monitor/usage/model-usage"

    static func matching(_ url: URL) -> Self? {
        let host = url.host?.lowercased()
        return Self.allCases.first { $0.quotaLimitURL.host?.lowercased() == host }
    }

    public var displayName: String {
        switch self {
        case .global:
            "Global (api.z.ai)"
        case .bigmodelCN:
            "BigModel CN (open.bigmodel.cn)"
        }
    }

    public var baseURLString: String {
        switch self {
        case .global:
            "https://api.z.ai"
        case .bigmodelCN:
            "https://open.bigmodel.cn"
        }
    }

    public var quotaLimitURL: URL {
        URL(string: self.baseURLString)!.appendingPathComponent(Self.quotaPath)
    }

    public var modelUsageURL: URL {
        URL(string: self.baseURLString)!.appendingPathComponent(Self.modelUsagePath)
    }

    public var dashboardURL: URL {
        switch self {
        case .global:
            URL(string: "https://z.ai/manage-apikey/coding-plan/personal/my-plan")!
        case .bigmodelCN:
            URL(string: "https://bigmodel.cn/coding-plan/personal/usage")!
        }
    }

    public var teamDashboardURL: URL {
        switch self {
        case .global:
            self.dashboardURL
        case .bigmodelCN:
            URL(string: "https://bigmodel.cn/coding-plan/team/usage-stats")!
        }
    }

    /// BigModel CN pay-as-you-go account balance. The endpoint lives on the
    /// `www.bigmodel.cn` console host (not the `open.` API host) and accepts both
    /// `Bearer <key>` and raw-key Authorization (verified 2026-08). z.ai global has
    /// no documented equivalent.
    public var balanceURL: URL? {
        switch self {
        case .global: nil
        case .bigmodelCN: URL(string: "https://www.bigmodel.cn/\(ZaiEndpointRouter.balancePath)")!
        }
    }
}

public enum ZaiEndpointRouter {
    public static let balancePath = "api/biz/account/query-customer-account-report"

    public static func resolveQuotaURL(
        region: ZaiAPIRegion,
        environment: [String: String] = ProcessInfo.processInfo.environment) -> URL
    {
        ZaiSettingsReader.quotaURL(environment: environment)
            ?? self.endpointURL(environment: environment, path: ZaiAPIRegion.quotaPath)
            ?? region.quotaLimitURL
    }

    public static func resolveModelUsageURL(
        region: ZaiAPIRegion,
        environment: [String: String] = ProcessInfo.processInfo.environment) -> URL
    {
        self.endpointURL(environment: environment, path: ZaiAPIRegion.modelUsagePath) ?? region.modelUsageURL
    }

    public static func resolveBalanceURL(
        region: ZaiAPIRegion,
        environment: [String: String] = ProcessInfo.processInfo.environment) -> URL?
    {
        ZaiSettingsReader.balanceURL(environment: environment) ?? region.balanceURL
    }

    public static func resolveDashboardURL(
        region: ZaiAPIRegion,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        usageScope: ZaiUsageScope = .personal) -> URL
    {
        let url = self.resolveQuotaURL(region: region, environment: environment)
        let dashboardRegion = ZaiAPIRegion.matching(url) ?? region
        return usageScope == .team ? dashboardRegion.teamDashboardURL : dashboardRegion.dashboardURL
    }

    private static func endpointURL(environment: [String: String], path: String) -> URL? {
        guard let cleaned = SettingsValue.cleaned(ZaiSettingsReader.apiHost(environment: environment)),
              let url = ProviderEndpointOverrideValidator.normalizedHTTPSURL(from: cleaned)
        else { return nil }
        if url.path.isEmpty || url.path == "/" {
            return url.appendingPathComponent(path)
        }
        return url
    }
}
