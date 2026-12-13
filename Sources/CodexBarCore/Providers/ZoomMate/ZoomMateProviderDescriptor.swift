import Foundation

public enum ZoomMateProviderDescriptor {
    public static let descriptor = Self.spec.makeDescriptor(
        fetchPlan: ProviderFetchPlan(
            sourceModes: [.auto, .web],
            pipeline: ProviderFetchPipeline(resolveStrategies: { context in
                [Self.webStrategy(timeout: context.webTimeout)]
            })))

    private static let displayName = "ZoomMate"
    private static let spec = PluginProviderSpec(
        id: .zoommate,
        displayName: Self.displayName,
        sessionLabel: "Credits",
        weeklyLabel: "Credits",
        supportsCredits: true,
        creditsHint: "Shows used/remaining credits against your ZoomMate budget cap.",
        debugLogUnavailableMessage: "\(Self.displayName) debug log not yet implemented",
        debugPane: ProviderDebugPaneCapabilities(errorSimulationOrder: 7),
        browserCookieOrder: ProviderBrowserCookieDefaults.defaultImportOrder,
        dashboardURL: "https://zoommate.zoom.us/#/?settings=credit-usage",
        statusPageURL: "https://www.zoomstatus.com/",
        statusComponentAllowlist: [
            "Zoom Meetings",
            "ZoomMate",
            "My Notes",
            "Zoom Workflows",
            "Zoom Developer Platform",
            "Zoom Support",
            "Zoom Website",
        ],
        // Zoom Brand Center "Visual identity > Color", retrieved 2026-07-18:
        // https://brand.zoom.com/document/1#/visual-identity/color
        // Bloom is primary; Dawn and Midnight are supporting core colors.
        color: ProviderColor(hex: 0x0B5CFF),
        confetti: [0x0B5CFF, 0xB4D0F8, 0x00053D],
        noDataMessage: "\(Self.displayName) cost summary is not supported.",
        settingsSection: .init(ZoomMateProviderSettingsKey.self, cookieSettings: ZoomMateProviderSettings.self))
}

extension ZoomMateProviderDescriptor {
    static let hosts = ["ai.zoom.us", "zoommate.zoom.us"]

    static func capture(_ raw: String?) -> (host: String, headers: [String: String])? {
        guard let raw, let url = CurlCaptureParser.requestURL(from: raw), let host = url.host?.lowercased(),
              hosts.contains(host), url.scheme?.lowercased() == "https", url.port == nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path == "/ai-computer/api/v1/credits/status" else { return nil }
        let fields = CurlCaptureParser.headerFields(from: raw)
        let names = [
            "authorization",
            "cookie",
            "user-agent",
            "accept",
            "accept-language",
            "sec-fetch-dest",
            "sec-fetch-mode",
            "sec-fetch-site",
        ]
        let headers = CurlCaptureParser.forwardedHeaders(
            from: fields, allowlist: Dictionary(uniqueKeysWithValues: names.map { ($0, $0) }))
        guard headers["authorization"]?.isEmpty == false else { return nil }
        return (host, headers)
    }

    static func webStrategy(
        timeout: TimeInterval = 15,
        transport: any ProviderHTTPTransport = ProviderHTTPClient.shared) -> ScriptFetchStrategy
    {
        ScriptFetchStrategy(
            id: "zoommate.web",
            provider: .zoommate,
            bundledPlugin: "zoommate",
            sourceLabel: "web",
            kind: .web,
            transport: transport,
            timeout: max(30, timeout * 4),
            validateContext: { context in
                if context.settings?.zoommate?.cookieSource == .manual,
                   Self.capture(context.settings?.zoommate?.manualCookieHeader) == nil
                {
                    throw ProviderFetchClassifiedError(
                        kind: .missingCredential,
                        message: "Paste a cURL capture of the HTTPS ZoomMate credits/status request.")
                }
            }, cookieSettings: { context in
                let settings = context.settings?.zoommate
                let capture = Self.capture(settings?.manualCookieHeader)
                return .init(
                    cookieSource: settings?.cookieSource ?? .auto,
                    manualCookieHeader: capture?.headers["cookie"],
                    manualCookieOrigin: capture.map { "https://\($0.host)" })
            }, resolveValues: { context in
                let settings = context.settings?.zoommate
                guard settings?.cookieSource != .off else { return nil }
                let capture = settings?.cookieSource == .manual ? Self.capture(settings?.manualCookieHeader) : nil
                var headers = capture?.headers ?? [:]
                let auth = headers.removeValue(forKey: "authorization")
                headers.removeValue(forKey: "cookie")
                let encoded = (try? JSONSerialization.data(withJSONObject: headers)) ?? Data("{}".utf8)
                return .init(
                    settings: ["HOST": capture?.host ?? ""],
                    secrets: [
                        "AUTHORIZATION": auth ?? "",
                        "HEADERS": String(data: encoded, encoding: .utf8) ?? "{}",
                    ])
            }, isEnabled: { _ in true })
    }
}
