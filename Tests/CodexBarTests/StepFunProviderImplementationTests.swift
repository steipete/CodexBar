import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct StepFunProviderImplementationTests {
    @Test
    func `auto mode stays available for browser session recovery`() {
        let settings = testSettingsStore(
            suiteName: "StepFunProviderImplementationTests-auto",
            userDefaults: InMemoryUserDefaults())
        settings.stepfunCookieSource = .auto

        #expect(StepFunProviderImplementation().isAvailable(context: Self.context(settings: settings)))
    }

    @Test
    func `manual mode requires a token`() {
        let settings = testSettingsStore(
            suiteName: "StepFunProviderImplementationTests-manual",
            userDefaults: InMemoryUserDefaults())
        settings.stepfunCookieSource = .manual

        #expect(!StepFunProviderImplementation().isAvailable(context: Self.context(settings: settings)))

        settings.stepfunToken = "manual-token"
        #expect(StepFunProviderImplementation().isAvailable(context: Self.context(settings: settings)))
    }

    @Test
    func `manual mode resolves the selected token account`() {
        let settings = testSettingsStore(
            suiteName: "StepFunProviderImplementationTests-manual-account",
            userDefaults: InMemoryUserDefaults())
        settings.stepfunCookieSource = .manual
        settings.stepfunToken = ""
        settings.addTokenAccount(provider: .stepfun, label: "Saved session", token: "saved-account-token")

        #expect(settings.stepfunToken.isEmpty)
        #expect(settings.stepfunSettingsSnapshot(tokenOverride: nil).manualToken == "saved-account-token")
        #expect(StepFunProviderImplementation().isAvailable(context: Self.context(settings: settings)))
    }

    @Test
    func `off mode stays unavailable`() {
        let settings = testSettingsStore(
            suiteName: "StepFunProviderImplementationTests-off",
            userDefaults: InMemoryUserDefaults())
        settings.stepfunCookieSource = .off

        #expect(!StepFunProviderImplementation().isAvailable(context: Self.context(settings: settings)))
    }

    @Test
    func `auto mode shows web login action and keeps legacy credential fields`() async throws {
        let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(suite: #function)
        fixture.settings.stepfunCookieSource = .auto
        let loginCalls = LockIsolated(0)
        let context = fixture.settingsContext(provider: .stepfun, runLoginFlow: {
            loginCalls.setValue(loginCalls.value + 1)
        })
        let implementation = StepFunProviderImplementation()

        let actions = implementation.settingsActions(context: context)
        let action = try #require(actions.first)
        #expect(action.id == "stepfun-web-login")
        #expect(action.isVisible?() == true)
        #expect(action.actions.first?.id == "stepfun-open-platform-auto")

        await action.actions.first?.perform()
        #expect(loginCalls.value == 1)

        let visibleFields = implementation.settingsFields(context: context).filter { $0.isVisible?() ?? true }
        #expect(visibleFields.map(\.id) == ["stepfun-username", "stepfun-password"])
    }

    @Test
    func `manual mode hides web login action and shows token field`() throws {
        let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(suite: #function)
        fixture.settings.stepfunCookieSource = .manual
        let context = fixture.settingsContext(provider: .stepfun)
        let implementation = StepFunProviderImplementation()

        let action = try #require(implementation.settingsActions(context: context).first)
        #expect(action.isVisible?() == false)

        let visibleFields = implementation.settingsFields(context: context).filter { $0.isVisible?() ?? true }
        #expect(visibleFields.map(\.id) == ["stepfun-token"])
    }

    @Test
    func `legacy credentials remain editable after browser onboarding is added`() throws {
        let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(suite: #function)
        fixture.settings.stepfunCookieSource = .auto
        fixture.settings.stepfunUsername = "legacy@example.com"
        fixture.settings.stepfunPassword = "legacy-password"
        let context = fixture.settingsContext(provider: .stepfun)
        let implementation = StepFunProviderImplementation()

        let snapshot = fixture.settings.stepfunSettingsSnapshot(tokenOverride: nil)
        #expect(snapshot.username == "legacy@example.com")
        #expect(snapshot.password == "legacy-password")

        let usernameField = try #require(implementation.settingsFields(context: context)
            .first { $0.id == "stepfun-username" })
        usernameField.binding.wrappedValue = "updated@example.com"
        #expect(fixture.settings.stepfunUsername == "updated@example.com")
    }

    @Test
    func `region picker switches settings and dashboard routing`() throws {
        let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(suite: #function)
        fixture.settings.stepfunCookieSource = .manual
        let context = fixture.settingsContext(provider: .stepfun)
        let implementation = StepFunProviderImplementation()
        let picker = try #require(implementation.settingsPickers(context: context)
            .first { $0.id == "stepfun-region" })

        #expect(picker.options.map(\.id) == ["cn", "international"])
        picker.binding.wrappedValue = "international"

        #expect(fixture.settings.stepfunRegion == .international)
        #expect(fixture.settings.stepfunSettingsSnapshot(tokenOverride: nil).region == .international)
        let tokenField = try #require(implementation.settingsFields(context: context)
            .first { $0.id == "stepfun-token" })
        #expect(tokenField.subtitle.contains("platform.stepfun.ai"))
    }

    @Test
    func `dashboard URL points to the account overview page`() {
        #expect(StepFunProviderDescriptor.dashboardURLString == "https://platform.stepfun.com/account-overview")
        #expect(ProviderDescriptorRegistry.descriptor(for: .stepfun).metadata.dashboardURL ==
            "https://platform.stepfun.com/account-overview")
    }

    private static func context(settings: SettingsStore) -> ProviderAvailabilityContext {
        ProviderAvailabilityContext(
            provider: .stepfun,
            settings: settings,
            environment: [:])
    }
}
