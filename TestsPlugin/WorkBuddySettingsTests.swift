import Foundation
import Testing
@testable import CodexBarCore

struct WorkBuddySettingsTests {
    @Test
    func `descriptor uses Chrome cookies and the shared script strategy`() async throws {
        let descriptor = WorkBuddyProviderDescriptor.descriptor
        #expect(!descriptor.metadata.defaultEnabled)
        #expect(descriptor.fetchPlan.sourceModes == [.auto, .web])
        #expect(descriptor.metadata.usesDetailBackedWindow)
        #expect(descriptor.credentials?.tokenAccountSupport?.requiresManualCookieSource == true)
        let disabled = try #require(descriptor.settingsSection.credentialContribution(context: .init(
            config: .init(id: .workbuddy, cookieSource: .off),
            account: .init(id: UUID(), label: "Saved", token: "session=fixture", addedAt: 0, lastUsed: nil))))
        #expect(ProviderSettingsSnapshot(contributions: [disabled]).workbuddy?.cookies.cookieSource == .off)
        #if os(macOS)
        #expect(descriptor.metadata.browserCookieOrder == [.chrome])
        #endif
        for source in ProviderCookieSource.allCases {
            let context = ProviderFetchContext(
                runtime: .cli,
                sourceMode: .web,
                includeCredits: false,
                webTimeout: 22,
                webDebugDumpHTML: false,
                verbose: false,
                env: [:],
                settings: .make(workbuddy: .init(cookies: .init(cookieSource: source))),
                fetcher: UsageFetcher(environment: [:]),
                claudeFetcher: WorkBuddyUnusedClaudeFetcher(),
                browserDetection: BrowserDetection(
                    homeDirectory: "/nonexistent/workbuddy-fixture",
                    fileExists: { _ in false },
                    directoryContents: { _ in nil }))
            let strategy = try #require(await descriptor.fetchPlan.pipeline.resolveStrategies(context).first)
            #expect(strategy.id == "workbuddy.js")
            #expect(strategy.kind == .web)
            #expect(await strategy.isAvailable(context) == (source != .off))
        }
    }

    @Test(arguments: ProviderCookieSource.allCases)
    func `config preserves the manual user agent and projects it only in manual mode`(
        source: ProviderCookieSource) throws
    {
        var config = ProviderConfig(id: .workbuddy, cookieHeader: "session=fixture", cookieSource: source)
        config.workBuddyUserAgent = "Mozilla/5.0 Edge fixture"
        let restored = try JSONDecoder().decode(ProviderConfig.self, from: JSONEncoder().encode(config))
        let descriptor = WorkBuddyProviderDescriptor.descriptor
        let contribution = try #require(descriptor.settingsSection.credentialContribution(
            context: .init(config: restored, account: nil)))
        let settings = ProviderSettingsSnapshot(contributions: [contribution])
        #expect(settings.workbuddy?.manualUserAgent == config.workBuddyUserAgent)
        #expect(descriptor.settingsSection.cookieSettings(from: settings)?.cookieSource == source)

        let context = ProviderFetchContext(
            runtime: .cli, sourceMode: .web, includeCredits: false, webTimeout: 22,
            webDebugDumpHTML: false, verbose: false, env: [:], settings: settings,
            fetcher: UsageFetcher(environment: [:]), claudeFetcher: WorkBuddyUnusedClaudeFetcher(),
            browserDetection: BrowserDetection(
                homeDirectory: "/nonexistent/workbuddy-fixture",
                fileExists: { _ in false }, directoryContents: { _ in nil }))
        let web = try #require(WorkBuddyProviderDescriptor.spec.webSource)
        let values = web.resolveValues(context)
        #expect(values?.settings["manualUserAgent"] == (source == .manual ? config.workBuddyUserAgent : nil))
    }
}

struct WorkBuddyChromeVersionTests {
    @Test
    func `installed Chrome supplies its major version`() {
        #if os(macOS)
        let major = WorkBuddyChromeVersion.majorVersion(homeDirectory: "/Users/fixture") { path in
            path == "/Applications/Google Chrome.app/Contents/Info.plist"
                ? ["CFBundleShortVersionString": "154.0.8037.95"]
                : nil
        }
        #expect(major == 154)
        #endif
    }

    @Test
    func `user Applications Chrome is the fallback`() {
        #if os(macOS)
        let major = WorkBuddyChromeVersion.majorVersion(homeDirectory: "/Users/fixture") { path in
            path == "/Users/fixture/Applications/Google Chrome.app/Contents/Info.plist"
                ? ["CFBundleShortVersionString": "153.0.1.2"]
                : nil
        }
        #expect(major == 153)
        #endif
    }

    @Test(arguments: [nil, "", "beta", "1.0.0", "0.9"])
    func `missing or invalid versions are omitted`(version: String?) {
        let major = WorkBuddyChromeVersion.majorVersion(homeDirectory: "/Users/fixture") { _ in
            version.map { ["CFBundleShortVersionString": $0] }
        }
        #expect(major == nil)
    }
}

struct WorkBuddyUnusedClaudeFetcher: ClaudeUsageFetching {
    func detectVersion() -> String? { nil }
    func loadLatestUsage(model _: String) async throws -> ClaudeUsageSnapshot { throw CancellationError() }
    func debugRawProbe(model _: String) async -> String { "unused" }
}
