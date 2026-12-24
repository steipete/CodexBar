import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct AugmentSignInMenuTests {
    @Test(arguments: [
        (AugmentStatusProbeError.sessionExpired, true),
        (AugmentStatusProbeError.noSessionCookie, true),
        (AugmentStatusProbeError.networkError("HTTP 503"), false),
    ])
    func `menu offers the browser sign-in only when the session is missing or expired`(
        error: AugmentStatusProbeError,
        isOffered: Bool)
    {
        let settings = testSettingsStore(suiteName: "AugmentSignInMenuTests")
        settings.statusChecksEnabled = false
        let fetcher = UsageFetcher(environment: [:])
        let store = UsageStore(
            fetcher: fetcher,
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing)
        store._setErrorForTesting(error.localizedDescription, provider: .augment)

        let titles = MenuDescriptor.build(
            provider: .augment,
            store: store,
            account: fetcher.loadAccountInfo(),
            updateReady: false).sections.flatMap(\.entries).compactMap { entry -> String? in
            guard case let .action(title, _) = entry else { return nil }
            return title
        }

        #expect(titles.contains("Refresh Session"))
        #expect(titles.contains("Open Augment (Log Out & Back In)") == isOffered)
    }
}
