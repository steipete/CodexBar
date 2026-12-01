import Foundation
import Testing
@testable import CodexBarCore

struct StepFunRegionTests {
    @Test
    func `china and international map to separate platform and API hosts`() {
        #expect(StepFunRegion.chinaMainland.platformBaseURL.absoluteString == "https://platform.stepfun.com")
        #expect(StepFunRegion.chinaMainland.apiBaseURL.absoluteString == "https://api.stepfun.com")
        #expect(StepFunRegion.chinaMainland.stepPlanAPIURL.absoluteString ==
            "https://api.stepfun.com/step_plan/v1")
        #expect(StepFunRegion.international.platformBaseURL.absoluteString == "https://platform.stepfun.ai")
        #expect(StepFunRegion.international.apiBaseURL.absoluteString == "https://api.stepfun.ai")
        #expect(StepFunRegion.international.stepPlanAPIURL.absoluteString ==
            "https://api.stepfun.ai/step_plan/v1")
    }

    @Test
    func `web endpoints follow the selected region`() {
        #expect(StepFunRegion.chinaMainland.dashboardURL.absoluteString ==
            "https://platform.stepfun.com/account-overview")
        #expect(StepFunRegion.international.dashboardURL.absoluteString ==
            "https://platform.stepfun.ai/account-overview")
        #expect(StepFunRegion.international.usageURL.host == "platform.stepfun.ai")
        #expect(StepFunRegion.international.planStatusURL.host == "platform.stepfun.ai")
        #expect(StepFunRegion.international.loginURL.host == "platform.stepfun.ai")
        #expect(StepFunRegion.international.refreshTokenURL.host == "platform.stepfun.ai")
    }

    @Test
    func `international cookie cache is isolated from the legacy china cache`() {
        #expect(StepFunRegion.chinaMainland.cookieCacheScope == nil)
        #expect(StepFunRegion.international.cookieCacheScope ==
            .providerVariant("stepfun-international"))
    }

    @Test
    func `legacy manual token migrates from region to redacted secret storage`() {
        var config = ProviderConfig(id: .stepfun, region: "legacy-access...legacy-refresh")

        #expect(config.stepfunManualToken == "legacy-access...legacy-refresh")
        config.migrateStepFunLegacyTokenIfNeeded()

        #expect(config.region == "cn")
        #expect(config.secretKey == "legacy-access...legacy-refresh")
        #expect(config.sanitizedForDump().secretKey == "[REDACTED]")
    }

    @Test
    func `migration preserves an explicit international region and manual token`() {
        var config = ProviderConfig(id: .stepfun, region: "international")
        config.stepfunManualToken = "international-token"

        config.migrateStepFunLegacyTokenIfNeeded()
        config.migrateStepFunLegacyTokenIfNeeded()

        #expect(config.stepfunRegion == .international)
        #expect(config.stepfunManualToken == "international-token")
        #expect(config.region == "international")
    }

    @Test
    func `config normalization migrates legacy stepfun token storage`() {
        let config = CodexBarConfig(providers: [
            ProviderConfig(id: .stepfun, region: "legacy-token"),
        ]).normalized()
        let stepfun = config.providerConfig(for: .stepfun)

        #expect(stepfun?.region == "cn")
        #expect(stepfun?.secretKey == "legacy-token")
    }

    @Test
    func `persisted v0.85.0 manual token survives save and relaunch`() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let fileURL = temp.appendingPathComponent("config.json")
        let legacyJSON = """
        {"version":1,"providers":[{"id":"stepfun","region":"legacy-access...legacy-refresh"}]}
        """
        try Data(legacyJSON.utf8).write(to: fileURL)

        let store = CodexBarConfigStore(fileURL: fileURL)
        let loaded = try store.load()
        let upgraded = try #require(loaded)
        #expect(upgraded.providerConfig(for: .stepfun)?.region == "cn")
        #expect(upgraded.providerConfig(for: .stepfun)?.secretKey == "legacy-access...legacy-refresh")
        #expect(upgraded.providerConfig(for: .stepfun)?.stepfunLegacyTokenMigrated == true)
        try store.save(upgraded)

        let reloaded = try CodexBarConfigStore(fileURL: fileURL).load()
        let relaunched = try #require(reloaded)
        #expect(relaunched.providerConfig(for: .stepfun)?.region == "cn")
        #expect(relaunched.providerConfig(for: .stepfun)?.stepfunManualToken ==
            "legacy-access...legacy-refresh")
        #expect(relaunched.sanitizedForDump().providerConfig(for: .stepfun)?.secretKey == "[REDACTED]")
    }

    @Test
    func `stepfun declares region and secret key credential capabilities`() {
        let config = CodexBarConfig(providers: [
            ProviderConfig(id: .stepfun, secretKey: "manual-token", region: "international"),
        ])
        let issues = CodexBarConfigValidator.validate(config)

        #expect(!issues.contains { $0.provider == UsageProvider.stepfun && $0.code == "region_unused" })
        #expect(!issues.contains { $0.provider == UsageProvider.stepfun && $0.code == "secret_key_unused" })
    }
}
