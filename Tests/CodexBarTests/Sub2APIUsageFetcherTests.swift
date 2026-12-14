import CodexBarCore
import Testing

struct Sub2APIUsageFetcherTests {
    @Test
    func `settings allow HTTPS and loopback HTTP only`() {
        #expect(Sub2APISettingsReader.baseURL(environment: [
            Sub2APISettingsReader.baseURLEnvironmentKey: "https://api.example.com",
        ]) != nil)
        #expect(Sub2APISettingsReader.baseURL(environment: [
            Sub2APISettingsReader.baseURLEnvironmentKey: "http://127.0.0.1:8080",
        ]) != nil)
        #expect(Sub2APISettingsReader.baseURL(environment: [
            Sub2APISettingsReader.baseURLEnvironmentKey: "http://api.example.com",
        ]) == nil)
        #expect(Sub2APISettingsReader.baseURL(environment: [
            Sub2APISettingsReader.baseURLEnvironmentKey: "https://user:pass@api.example.com",
        ]) == nil)
        #expect(Sub2APISettingsReader.baseURL(environment: [
            Sub2APISettingsReader.baseURLEnvironmentKey: "https://api.example.com?token=secret",
        ]) == nil)
        #expect(Sub2APISettingsReader.baseURL(environment: [
            Sub2APISettingsReader.baseURLEnvironmentKey: "https://api.example.com#fragment",
        ]) == nil)
    }

    @Test
    func `provider config projects API key and base URL`() {
        let config = ProviderConfig(
            id: .sub2api,
            apiKey: "sk-fallback",
            enterpriseHost: "https://api.example.com")
        let environment = ProviderConfigEnvironment.applyProviderConfigOverrides(
            base: [:],
            provider: .sub2api,
            config: config)

        #expect(environment[Sub2APISettingsReader.apiKeyEnvironmentKey] == "sk-fallback")
        #expect(environment[Sub2APISettingsReader.baseURLEnvironmentKey] == "https://api.example.com")
        #expect(ProviderConfigEnvironment.supportsAPIKeyOverride(for: .sub2api))
    }

    @Test
    func `supports labeled group API key accounts`() throws {
        let support = try #require(TokenAccountSupportCatalog.support(for: .sub2api))
        #expect(support.title == "Group API keys")
        #expect(TokenAccountSupportCatalog.envOverride(for: .sub2api, token: "sk-claude") == [
            Sub2APISettingsReader.apiKeyEnvironmentKey: "sk-claude",
        ])
    }
}
