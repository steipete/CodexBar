import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct KimiLinuxSourceModeTests {
    private static let sampleJWT = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJmaXh0dXJlIn0.signature"

    @Test
    func `environment auth token and manual cookie pass the Linux web support gate`() async {
        let environments: [[String: String]] = [
            ["KIMI_AUTH_TOKEN": Self.sampleJWT],
            ["kimi_auth_token": Self.sampleJWT],
            ["KIMI_AUTH_TOKEN": "\"\(Self.sampleJWT)\""],
            ["KIMI_MANUAL_COOKIE": "kimi-auth=\(Self.sampleJWT)"],
        ]
        for env in environments {
            for mode: ProviderSourceMode in [.auto, .web] {
                #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
                    mode, provider: .kimi, environment: env))
            }
        }
        #expect(await CodexBarCLI.sourceModeRequiresWebSupport(
            .web, provider: .kimi, environment: [:]))
    }

    @Test
    func `cookie override honors lowercase kimi_auth_token and quoted JWT values`() {
        #expect(KimiCookieHeader.override(from: "\"\(Self.sampleJWT)\"")?.token == Self.sampleJWT)
        #expect(KimiCookieHeader.environmentCookieOverride(
            environment: ["kimi_auth_token": Self.sampleJWT])?.token == Self.sampleJWT)
        #expect(KimiCookieHeader.environmentCookieOverride(
            environment: ["KIMI_AUTH_TOKEN": "\"\(Self.sampleJWT)\""])?.token == Self.sampleJWT)
    }
}
