import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct DashboardLocalPluginTests {
    @Test
    func `installed hetzner user plugins stay in dashboard snapshots`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("hetzner.js")
        try Data("""
        defineProvider({
          id: "hetzner",
          name: "Custom Hetzner",
          endpoints: ["https://example.test"],
          auth: { type: "bearer", secret: "TOKEN" },
          settings: [{ key: "TOKEN", title: "API token", type: "secure" }],
          async fetchUsage() { return { primary: { usedPercent: 11 } }; }
        });
        """.utf8).write(to: url)
        let loader = UserProviderPluginLoader(
            providersDirectory: root, cacheDirectory: root.appendingPathComponent("cache"))
        try await UserProviderPluginRegistry.$store.withValue(.init()) {
            let plugin = try #require(loader.discover().first?.plugin)
            _ = UserProviderPluginRegistry.refresh(loader: loader)
            let config = CodexBarConfig(providers: [
                ProviderConfig(id: plugin.manifest.id, enabled: true),
            ])
            let enabled = DashboardLocalPlugin.enabled(
                in: config, identityMode: .redacted, plugins: UserProviderPluginRegistry.all)
            #expect(enabled.count == 1)
            #expect(enabled[0].plugin.manifest.name == "Custom Hetzner")
        }
    }

    @Test
    func `sharing defaults off and includes only enabled installed plugins`() throws {
        let plugin = try self.fixture(mode: .redacted)
        var config = CodexBarConfig(providers: [plugin.config])
        #expect(DashboardLocalPlugin.enabled(in: config, identityMode: nil, plugins: [plugin.plugin]).isEmpty)
        let redacted = DashboardLocalPlugin.enabled(in: config, identityMode: .redacted, plugins: [plugin.plugin])
        let full = DashboardLocalPlugin.enabled(in: config, identityMode: .full, plugins: [plugin.plugin])
        #expect(redacted.count == 1)
        #expect(redacted.first?.id == full.first?.id)
        #expect(redacted.first?.row().name == "Plugin 1")
        #expect(full.first?.row().name == "Confidential workspace")
        config.providers[0].enabled = false
        #expect(DashboardLocalPlugin.enabled(in: config, identityMode: .full, plugins: [plugin.plugin]).isEmpty)
        #expect(DashboardLocalPlugin.enabled(in: config, identityMode: .full, plugins: []).isEmpty)
    }

    @Test
    func `dashboard fetching requires existing approval without prompting`() async throws {
        let plugin = try self.fixture(mode: .redacted)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let approvals = ProviderPluginApprovalStore(fileURL: root.appendingPathComponent("approvals.json"))
        let denied = await plugin.fetch(approvalStore: approvals)
        #expect(denied.error != nil)
        #expect(denied.windows.isEmpty)
        try approvals.record(plugin.plugin.approvalBinding(settings: [:]))
        let approved = await plugin.fetch(approvalStore: approvals)
        #expect(approved.error == nil)
        #expect(approved.windows.first?.usedPercent == 42)
    }

    @Test
    func `private plugin rows omit identifiers and preserve numerical detail`() throws {
        let row = try self.fixture(mode: .redacted).row(snapshot: self.snapshot())
        let json = try #require(CodexBarCLI.encodeJSON(row, pretty: false))
        #expect(!json.contains("private project"))
        #expect(!json.contains("fixture-secret"))
        #expect(!json.contains("private-row-id"))
        #expect(!json.contains("private-project"))
        #expect(!json.contains("Confidential workspace"))
        #expect(row.name == "Plugin 1")
        let shell = try #require(CodexBarCLI.encodeJSON(
            self.fixture(mode: .redacted).row(detail: .shell), pretty: false))
        #expect(!shell.contains("private-project"))
        #expect(!shell.contains("Confidential workspace"))
        #expect(row.windows.first?.label == "Usage 1")
        #expect(row.windows.first?.usedPercent == 42)
        #expect(row.pluginDetails?.first?.rows.first?.amount == 4.2)
        #expect(row.identity == nil)
    }

    @Test
    func `reset only windows never advertise measured quota`() throws {
        let row = try self.fixture(mode: .redacted).row(snapshot: self.snapshot())
        let json = try #require(CodexBarCLI.encodeJSON(row, pretty: false))
        let object = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let window = try #require((object["windows"] as? [[String: Any]])?.last)
        #expect(window["usedPercent"] is NSNull)
        #expect(window["remainingPercent"] is NSNull)
        #expect(window["resetAt"] != nil)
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
        defineProvider({ id: "private-project", name: "Confidential workspace", endpoints: ["https://example.test"],
            settings: [{key: "TOKEN", title: "Token", type: "secure"}],
            fetchUsage() { return {primary: {usedPercent: 42}}; } });
        """.utf8).write(to: url)
        let plugin = try UserProviderPluginLoader(
            providersDirectory: root, cacheDirectory: root.appendingPathComponent("cache")).load(fileURL: url)
        var config = ProviderConfig(id: plugin.manifest.id, enabled: true)
        config.pluginSecrets = ["TOKEN": "fixture-secret"]
        return DashboardLocalPlugin(plugin: plugin, config: config, sortKey: 0, identityMode: mode, number: 1)
    }

    private func snapshot() throws -> UsageSnapshot {
        try JSONDecoder().decode(UsageSnapshot.self, from: Data("""
        {
          "primary": {"usedPercent": 42, "title": "private project"},
          "extraRateWindows": [{"id": "private-quota", "title": "private quota", "usageKnown": false,
                                "window": {"usedPercent": 0, "resetsAt": 1000}}],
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
