import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct MiMoLinuxTests {
    private let env = ["MIMO_LOCAL_USAGE_PATH": FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString).path]

    @Test
    func `valid manual cookie header passes the Linux web support gate`() async {
        let manual = ProviderSettingsSnapshot.make(
            mimo: .init(
                cookieSource: .manual,
                manualCookieHeader: "mimo-mi-st_serviceToken=fixture-token; userId=12345"))
        for mode: ProviderSourceMode in [.auto, .web] {
            #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
                mode, provider: .mimo, environment: self.env, settings: manual))
            #expect(await CodexBarCLI.sourceModeRequiresWebSupport(
                mode,
                provider: .mimo,
                environment: self.env,
                settings: .make(mimo: .init(cookieSource: .off, manualCookieHeader: manual.mimo?.manualCookieHeader))))
        }
    }

    @Test
    func `incomplete manual cookie or auto mode without cache still requires web support`() async {
        let incomplete = ProviderSettingsSnapshot.make(
            mimo: .init(cookieSource: .manual, manualCookieHeader: "unrelated=fixture"))
        for mode: ProviderSourceMode in [.auto, .web] {
            #expect(await CodexBarCLI.sourceModeRequiresWebSupport(
                mode, provider: .mimo, environment: self.env, settings: incomplete))
            #expect(await CodexBarCLI.sourceModeRequiresWebSupport(
                mode, provider: .mimo, environment: self.env))
        }
    }
}
