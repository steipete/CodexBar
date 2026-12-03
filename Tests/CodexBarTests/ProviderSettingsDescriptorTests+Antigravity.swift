import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

extension ProviderSettingsDescriptorTests {
    @Test(arguments: [AntigravityUsageDataSource.auto, .cli, .oauth])
    func `existing Antigravity sources and accounts survive a report-only round trip`(
        oldSource: AntigravityUsageDataSource) throws
    {
        let suite = "antigravity-upgrade-" + oldSource.rawValue
        let disk = testConfigStore(suiteName: suite)
        if let root = ProcessInfo.processInfo.environment["CODEXBAR_ANTIGRAVITY_V085_FIXTURES"] {
            // Replay complete configs written by the released binary in a disposable copy.
            let input = URL(fileURLWithPath: root).appendingPathComponent(oldSource.rawValue)
                .appendingPathComponent("config.json")
            try FileManager.default.createDirectory(
                at: disk.fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: input, to: disk.fileURL)
        } else {
            let accounts = ["First", "Second"].map {
                ProviderTokenAccount(id: UUID(), label: $0, token: "fixture-" + $0, addedAt: 0, lastUsed: nil)
            }
            try disk.save(CodexBarConfig(providers: [ProviderConfig(
                id: .antigravity,
                source: oldSource == .auto ? nil : oldSource.sourceMode,
                tokenAccounts: ProviderTokenAccountData(version: 1, accounts: accounts, activeIndex: 1))]))
        }

        func savedAccounts() throws -> Data {
            let accounts = try #require(try disk.load()?.providerConfig(for: .antigravity)?.tokenAccounts)
            #expect(accounts.accounts.count == 2)
            #expect(accounts.activeIndex == 1)
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return try encoder.encode(accounts)
        }

        let original = try savedAccounts()
        let fixture = try self.makeSettingsFixture(suite: suite, resetConfig: false)
        #expect(fixture.settings.antigravityUsageDataSource == oldSource)
        #expect(fixture.settings.providerConfig(for: .antigravity)?.antigravityCLIReportOnly == nil)
        let picker = try #require(AntigravityProviderImplementation()
            .settingsPickers(context: fixture.settingsContext(provider: .antigravity))
            .first { $0.id == "antigravity-usage-source" })
        picker.binding.wrappedValue = AntigravityUsageDataSource.officialCLI.rawValue
        let saved = try #require(try disk.load()?.providerConfig(for: .antigravity))
        #expect(saved.source == .cli)
        #expect(saved.antigravityCLIReportOnly == true)
        #expect(try savedAccounts() == original)

        let reopened = try self.makeSettingsFixture(suite: suite, resetConfig: false).settings
        #expect(reopened.antigravityUsageDataSource == .officialCLI)
        #expect(reopened.effectiveSelectedTokenAccount(for: .antigravity) == nil)
        reopened.antigravityUsageDataSource = oldSource
        let restored = try self.makeSettingsFixture(suite: suite, resetConfig: false).settings
        #expect(restored.antigravityUsageDataSource == oldSource)
        #expect(restored.providerConfig(for: .antigravity)?.antigravityCLIReportOnly == nil)
        #expect(try savedAccounts() == original)
    }
}
