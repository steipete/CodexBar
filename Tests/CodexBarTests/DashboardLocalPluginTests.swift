import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct DashboardLocalPluginTests {
    @Test
    func `private plugin rows omit identifiers and preserve numerical detail`() throws {
        let row = try self.fixture(mode: .redacted).row(snapshot: self.snapshot())
        let json = try #require(CodexBarCLI.encodeJSON(row, pretty: false))
        #expect(!json.contains("private project"))
        #expect(!json.contains("fixture-secret"))
        #expect(!json.contains("private-row-id"))
        #expect(row.windows.first?.label == "Usage 1")
        #expect(row.windows.first?.usedPercent == 42)
        #expect(row.pluginDetails?.first?.rows.first?.amount == 4.2)
        #expect(row.identity == nil)
    }

    @Test
    func `full plugin labels redact known secrets and the shell carries only metadata`() throws {
        let plugin = try self.fixture(mode: .full)
        let row = try plugin.row(snapshot: self.snapshot())
        #expect(row.windows.first?.label == "private project")
        #expect(row.pluginDetails?.first?.rows.first?.value == "USD 4.20 [redacted]")
        let shell = try #require(CodexBarCLI.encodeJSON(plugin.row(detail: .shell), pretty: false))
        let keys = try #require(JSONSerialization.jsonObject(with: Data(shell.utf8)) as? [String: Any])
        #expect(Set(keys.keys) == ["id", "name", "enabled", "display"])
    }

    private func fixture(mode: DashboardIdentityMode) throws -> DashboardLocalPlugin {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("dashboard-fixture.js")
        try Data("""
        defineProvider({ id: "dashboard-fixture", name: "Dashboard fixture", endpoints: ["https://example.test"],
            fetchUsage() { return {primary: {usedPercent: 42}}; } });
        """.utf8).write(to: url)
        let plugin = try UserProviderPluginLoader(
            providersDirectory: root, cacheDirectory: root.appendingPathComponent("cache")).load(fileURL: url)
        var config = ProviderConfig(id: plugin.manifest.id, enabled: true)
        config.pluginSecrets = ["TOKEN": "fixture-secret"]
        return DashboardLocalPlugin(plugin: plugin, config: config, sortKey: 0, identityMode: mode)
    }

    private func snapshot() throws -> UsageSnapshot {
        try JSONDecoder().decode(UsageSnapshot.self, from: Data("""
        {
          "primary": {"usedPercent": 42, "title": "private project"},
          "details": [{
            "title": "private project",
            "rows": [{"id": "private-row-id", "label": "private project", "value": "USD 4.20 fixture-secret",
                      "usageValue": 4.2}]
          }],
          "updatedAt": 0
        }
        """.utf8))
    }
}
