import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@Suite(.serialized)
@MainActor
struct BedrockSettingsFlowTests {
    @Test
    func `settings store maps Bedrock credentials into provider environment`() throws {
        let settings = testSettingsStore(suiteName: "BedrockSettingsFlowTests-settings")

        settings.bedrockAccessKeyID = "AKIATEST"
        settings.bedrockSecretAccessKey = "secret"
        settings.bedrockRegion = "us-west-2"

        let config = try #require(settings.providerConfig(for: .bedrock))
        #expect(config.sanitizedAPIKey == "AKIATEST")
        #expect(config.sanitizedSecretKey == "secret")
        #expect(config.sanitizedCookieHeader == nil)
        #expect(config.sanitizedRegion == "us-west-2")

        let env = ProviderRegistry.makeEnvironment(
            base: [:],
            provider: .bedrock,
            settings: settings,
            tokenOverride: nil)

        #expect(env[BedrockSettingsReader.accessKeyIDKey] == "AKIATEST")
        #expect(env[BedrockSettingsReader.secretAccessKeyKey] == "secret")
        #expect(env[BedrockSettingsReader.regionKeys[0]] == "us-west-2")
        #expect(BedrockSettingsReader.hasCredentials(environment: env))
        #expect(BedrockProviderImplementation().isAvailable(context: ProviderAvailabilityContext(
            provider: .bedrock,
            settings: settings,
            environment: env)))
    }

    @Test
    func `bedrock availability requires secret access key`() {
        let settings = testSettingsStore(suiteName: "BedrockSettingsFlowTests-missing-secret")

        settings.bedrockAccessKeyID = "AKIATEST"

        let env = ProviderRegistry.makeEnvironment(
            base: [:],
            provider: .bedrock,
            settings: settings,
            tokenOverride: nil)

        #expect(env[BedrockSettingsReader.accessKeyIDKey] == "AKIATEST")
        #expect(env[BedrockSettingsReader.secretAccessKeyKey] == nil)
        #expect(!BedrockProviderImplementation().isAvailable(context: ProviderAvailabilityContext(
            provider: .bedrock,
            settings: settings,
            environment: env)))
    }

    @Test
    func `profile mode maps profile into provider environment and is available`() throws {
        let settings = testSettingsStore(suiteName: "BedrockSettingsFlowTests-profile")

        settings.bedrockAuthMode = BedrockAuthMode.profile.rawValue
        settings.bedrockProfile = "work"

        let config = try #require(settings.providerConfig(for: .bedrock))
        #expect(config.sanitizedAWSAuthMode == "profile")
        #expect(config.sanitizedAWSProfile == "work")

        let env = ProviderRegistry.makeEnvironment(
            base: [:],
            provider: .bedrock,
            settings: settings,
            tokenOverride: nil)

        #expect(env[BedrockSettingsReader.authModeKey] == "profile")
        #expect(env[BedrockSettingsReader.profileKey] == "work")
        #expect(env[BedrockSettingsReader.accessKeyIDKey] == nil)
        #expect(BedrockSettingsReader.hasCredentials(environment: env))
    }
}
