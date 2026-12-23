import Testing
@testable import CodexBar
@testable import CodexBarCore

extension ProviderSettingsDescriptorTests {
    @Test(StepFunCacheFixtures())
    func `StepFun region preserves the manual token and isolates the saved password`() throws {
        let fixture = try self.makeSettingsFixture(suite: "ProviderSettingsDescriptorTests-stepfun-region")
        let settings = fixture.settings
        settings.stepfunUsername = "user@example.invalid"
        settings.stepfunPassword = "fixture-password"
        settings.stepfunToken = "fixture-token"
        let context = fixture.settingsContext(provider: .stepfun)
        let picker = try #require(StepFunProviderImplementation().settingsPickers(context: context).first {
            $0.id == "stepfun-region"
        })
        #expect(picker.binding.wrappedValue == "cn")
        picker.binding.wrappedValue = "intl"
        #expect(settings.stepfunPassword.isEmpty)
        let snapshot = settings.stepfunSettingsSnapshot(tokenOverride: nil)
        #expect(snapshot.region.dashboardURL.absoluteString == "https://platform.stepfun.ai/plan-usage")
        #expect(snapshot.manualToken == "fixture-token")
        #expect(snapshot.password.isEmpty)
        picker.binding.wrappedValue = "cn"
        #expect(settings.stepfunPassword == "fixture-password")
    }

    @Test
    func `Future AGI keeps both credentials masked and projects them independently`() throws {
        let fixture = try self.makeSettingsFixture(suite: "ProviderSettingsDescriptorTests-futureagi")
        let provider = UsageProvider.futureagi
        let implementation = try #require(ProviderCatalog.implementation(for: provider))
        let fields = implementation.settingsFields(context: fixture.settingsContext(provider: provider))
        #expect(fields.map(\.kind) == [.secure, .secure])
        fields[0].binding.wrappedValue = "fixture-key"
        fields[1].binding.wrappedValue = "fixture-secret"
        let config = try #require(fixture.settings.providerConfig(for: provider))
        let descriptor = ProviderDescriptorRegistry.descriptor(for: provider)
        let credentials = try #require(descriptor.credentials)
        let environment = credentials.applyConfig(base: ["FI_SECRET_KEY": "environment-secret"], config: config)
        #expect(environment["FI_API_KEY"] == "fixture-key")
        #expect(environment["FI_SECRET_KEY"] == "fixture-secret")
        #expect(!descriptor.metadata.defaultEnabled)
    }

    @Test
    func `account API providers keep credentials and project scope separate`() throws {
        let fixture = try self.makeSettingsFixture(suite: "ProviderSettingsDescriptorTests-accountAPIs")
        let providers: [(UsageProvider, String)] = [
            (.cosmic, "COSMIC_TOKEN"), (.aerostack, "AEROSTACK_TOKEN"),
            (.sailresearch, "SAIL_API_KEY"), (.sofya, "SOFYA_API_KEY"),
        ]
        for (provider, environmentKey) in providers {
            let descriptor = ProviderDescriptorRegistry.descriptor(for: provider)
            let implementation = try #require(ProviderCatalog.implementation(for: provider))
            let fields = implementation.settingsFields(context: fixture.settingsContext(provider: provider))
            #expect(fields.map(\.kind) == (provider == .cosmic ? [.secure, .plain] : [.secure]))
            fields[0].binding.wrappedValue = "fixture-\(provider.rawValue)"
            if provider == .cosmic { fields[1].binding.wrappedValue = "project-fixture" }
            let config = try #require(fixture.settings.providerConfig(for: provider))
            #expect(config.apiKey == "fixture-\(provider.rawValue)")
            let credentials = try #require(descriptor.credentials)
            let environment = credentials.applyConfig(base: [:], config: config)
            #expect(environment[environmentKey] == config.apiKey)
            #expect(environment["COSMIC_PROJECT_ID"] == (provider == .cosmic ? "project-fixture" : nil))
            #expect(credentials.resolveToken(environment: environment)?.token == config.apiKey)
            #expect(credentials.resolveToken(environment: ["UNRELATED_TOKEN": "fixture"])?.token == nil)
            #expect(!descriptor.metadata.defaultEnabled)
            #expect(descriptor.fetchPlan.sourceModes == [.auto, .api])
        }
    }
}

extension ProviderSettingsDescriptorTests {
    @Test
    func `MiniMax keeps the cookie picker available to return to Automatic with a key`() throws {
        let fixture = try self.makeSettingsFixture(suite: #function)
        let settings = fixture.settings
        settings.minimaxAPIToken = "sk-cp-synthetic"
        let pickers = MiniMaxProviderImplementation()
            .settingsPickers(context: fixture.settingsContext(provider: .minimax))
        let source = try #require(pickers.first { $0.id == "minimax-cookie-source" })
        #expect(source.isVisible?() == false)
        settings.addTokenAccount(provider: .minimax, label: "Example", token: "session=fixture")
        #expect(source.isVisible?() == true)
        source.binding.wrappedValue = "auto"
        #expect(settings.effectiveSelectedTokenAccount(for: .minimax) == nil)
    }
}
