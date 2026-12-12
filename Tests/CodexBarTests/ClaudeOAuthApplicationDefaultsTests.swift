import Foundation
import Testing
@testable import CodexBarCore

struct ClaudeOAuthApplicationDefaultsTests {
    @Test(arguments: [
        (Optional("com.steipete.codexbar"), false, false),
        ("com.steipete.codexbar.widget", true, true),
        (nil, false, true),
    ])
    func `application defaults choose standard main suite or child fallback without extra factory calls`(
        bundleIdentifier: String?,
        returnsSuite: Bool,
        expectsFactoryCall: Bool) throws
    {
        let suite: UserDefaults? = returnsSuite
            ? try #require(UserDefaults(suiteName: "ClaudeOAuthApplicationDefaultsTests.\(UUID().uuidString)"))
            : nil
        var requestedDomains: [String] = []
        let defaults = ClaudeOAuthApplicationDefaults.resolve(
            domain: "com.steipete.codexbar",
            currentBundleIdentifier: bundleIdentifier,
            suiteFactory: { domain in
                requestedDomains.append(domain)
                return suite
            })

        #expect(defaults === (suite ?? UserDefaults.standard))
        #expect(requestedDomains == (expectsFactoryCall ? ["com.steipete.codexbar"] : []))
    }
}
