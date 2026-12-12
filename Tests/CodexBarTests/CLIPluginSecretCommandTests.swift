import CodexBarCore
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIPluginSecretCommandTests {
    @Test
    func `terminal input is rejected without attempting to read`() {
        var read = false
        #expect(throws: CLIArgumentError.self) {
            try CodexBarCLI.readPluginSecret(isTerminal: true) {
                read = true
                return Data("synthetic-secret".utf8)
            }
        }
        #expect(!read)
    }

    @Test
    func `stdin rotation and removal preserve other secrets settings and opaque providers`() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let set = try await fixture.run(["set", "fixture-plugin", "TOKEN"], input: "synthetic-new-secret\n")
        #expect(set.stdout.contains("\"ok\""))
        #expect(!set.stdout.contains("synthetic-new-secret"))
        #expect(!set.stderr.contains("synthetic-new-secret"))
        var providers = try fixture.providers()
        #expect(providers[0]["pluginSecrets"] as? [String: String]
            == ["TOKEN": "synthetic-new-secret", "OTHER": "synthetic-other"])
        #expect(providers[0]["pluginSettings"] as? [String: String] == ["scope": "fixture"])
        #expect(providers[1] as NSDictionary == fixture.opaqueProvider as NSDictionary)
        let mode = try FileManager.default.attributesOfItem(atPath: fixture.configURL.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let unset = try await fixture.run(["unset", "fixture-plugin", "TOKEN"])
        #expect(unset.stdout.contains("\"ok\""))
        providers = try fixture.providers()
        #expect(providers[0]["pluginSecrets"] as? [String: String] == ["OTHER": "synthetic-other"])
        #expect(providers[1] as NSDictionary == fixture.opaqueProvider as NSDictionary)
    }

    @Test
    func `invalid plugin key input and argv never write or echo a secret`() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let baseline = try Data(contentsOf: fixture.configURL)
        for (args, input) in [
            (["set", "absent", "TOKEN"], "synthetic-new-secret"),
            (["set", "fixture-plugin", "scope"], "synthetic-new-secret"),
            (["set", "fixture-plugin", "missing"], "synthetic-new-secret"),
            (["set", "fixture-plugin", "TOKEN"], " \n"),
            (["set", "fixture-plugin", "TOKEN", "synthetic-new-secret"], ""),
        ] {
            let result = try await fixture.run(args, input: input)
            #expect(result.stdout.contains("\"error\""))
            #expect(!result.stdout.contains("synthetic-new-secret"))
            #expect(!result.stderr.contains("synthetic-new-secret"))
            #expect(try Data(contentsOf: fixture.configURL) == baseline)
        }
    }

    @Test
    func `secret updates refuse unsupported config versions`() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.configURL))
            as? [String: Any])
        json["version"] = 2
        let changed = try JSONSerialization.data(withJSONObject: json)
        try changed.write(to: fixture.configURL)
        for action in ["set", "unset"] {
            let result = try await fixture.run([action, "fixture-plugin", "TOKEN"], input: "synthetic-new-secret")
            #expect(result.stdout.contains("\"error\""))
            #expect(try Data(contentsOf: fixture.configURL) == changed)
        }
    }

    @Test(arguments: [false, true])
    func `secret updates refuse duplicate target records`(_ opaque: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.configURL))
            as? [String: Any])
        var providers = try #require(json["providers"] as? [[String: Any]])
        var duplicate = providers[0]
        if opaque {
            duplicate["pluginSecrets"] = ["TOKEN": "synthetic-old", "invalid": 1] as [String: Any]
        }
        providers.append(duplicate)
        json["providers"] = providers
        let baseline = try JSONSerialization.data(withJSONObject: json)
        try baseline.write(to: fixture.configURL)
        for action in ["set", "unset"] {
            let result = try await fixture.run([action, "fixture-plugin", "TOKEN"], input: "synthetic-new-secret")
            #expect(result.stdout.contains("\"error\""))
            #expect(try Data(contentsOf: fixture.configURL) == baseline)
        }
    }

    @Test(arguments: [false, true])
    func `secret updates preserve unrelated raw configuration`(_ hasEntry: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let prefix = Data(#"""
        {"version":1,"futureTop":1e400,"providers":[
          {"id":"grok","quotaWarnings":{"weekly":{"future":1e400}}},
          {"id":"grok","apiKey":"synthetic-other"},
          {"id":"unavailable-fixture","future":1e400},
        """#.utf8)
        let record = Data(#"""
        {"id":"fixture-plugin","pluginSettings":{"scope":"fixture"},
         "pluginSecrets":{"TOKEN":"synthetic-old","OTHER":"synthetic-other"}}
        """#.utf8)
        let suffix = Data("]}".utf8)
        var original = prefix
        if hasEntry {
            original.append(record)
        } else {
            original.removeLast()
        }
        original.append(suffix)
        try original.write(to: fixture.configURL)
        for action in ["set", "unset"] {
            let result = try await fixture.run([action, "fixture-plugin", "TOKEN"], input: "synthetic-new-secret")
            #expect(result.stdout.contains("\"ok\""))
            let data = try Data(contentsOf: fixture.configURL)
            try #require(data.starts(with: prefix) && data.suffix(suffix.count) == suffix)
            let entry = try JSONDecoder().decode(
                ProviderConfig.self, from: data.subdata(in: prefix.count..<(data.count - suffix.count)))
            #expect(entry.pluginSecrets?["TOKEN"] == (action == "set" ? "synthetic-new-secret" : nil))
            #expect(entry.pluginSecrets?["OTHER"] == (hasEntry ? "synthetic-other" : nil))
            #expect(entry.pluginSettings?["scope"] == (hasEntry ? "fixture" : nil))
        }
    }

    @Test
    func `secret insertion preserves a readable trailing provider comma`() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let prefix = Data(#"{"version":1,"providers":[{"id":"grok"},"#.utf8)
        let suffix = Data(",]}".utf8)
        try (prefix.dropLast() + suffix).write(to: fixture.configURL)
        let result = try await fixture.run(["set", "fixture-plugin", "TOKEN"], input: "synthetic-new-secret")
        #expect(result.stdout.contains("\"ok\""))
        let data = try Data(contentsOf: fixture.configURL)
        _ = try CodexBarConfig.decode(from: data)
        try #require(data.starts(with: prefix) && data.suffix(suffix.count) == suffix)
        let entry = try JSONDecoder().decode(
            ProviderConfig.self, from: data.subdata(in: prefix.count..<(data.count - suffix.count)))
        #expect(entry.pluginSecrets?["TOKEN"] == "synthetic-new-secret")
    }

    @Test
    func `unset refuses an opaque record that retains an unreadable secret map`() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.configURL))
            as? [String: Any])
        var providers = try #require(json["providers"] as? [[String: Any]])
        providers[0]["pluginSecrets"] = ["TOKEN": "synthetic-old", "invalid": 1] as [String: Any]
        json["providers"] = providers
        let baseline = try JSONSerialization.data(withJSONObject: json)
        try baseline.write(to: fixture.configURL)
        let result = try await fixture.run(["unset", "fixture-plugin", "TOKEN"])
        #expect(result.stdout.contains("\"error\""))
        #expect(!result.stdout.contains("synthetic-old"))
        #expect(try Data(contentsOf: fixture.configURL) == baseline)
    }

    @Test
    func `config edits erased by normalization still reject a stale secret save`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = CodexBarConfigStore(fileURL: fixture.configURL)
        let snapshot = try store.loadSnapshot()
        let baseline = try #require(snapshot.config)
        var changed = try Data(contentsOf: fixture.configURL)
        let version = try #require(changed.range(of: Data("\"version\":1".utf8)))
        changed.replaceSubrange(version, with: Data("\"version\":2".utf8))
        try changed.write(to: fixture.configURL)
        #expect(throws: CodexBarConfigStoreError.self) { try store.save(baseline, ifUnchanged: snapshot.data) }
        #expect(try Data(contentsOf: fixture.configURL) == changed)
    }

    @Test
    func `optimistic secret save rejects an intervening app write`() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = CodexBarConfigStore(fileURL: fixture.configURL)
        let snapshot = try store.loadSnapshot()
        let baseline = try #require(snapshot.config)
        var appEdit = baseline
        appEdit.shareUsageWithCLI = true
        try store.save(appEdit)
        #expect(throws: (any Error).self) { try store.save(baseline, ifUnchanged: snapshot.data) }
        #expect(try store.load()?.shareUsageWithCLI == true)
        try store.save(appEdit, ifUnchanged: store.loadSnapshot().data)
    }

    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let opaqueProvider: [String: Any] = [
            "id": "unavailable-fixture", "enabled": true,
            "future": ["value": "retained"], "pluginSecrets": ["TOKEN": "synthetic-unavailable"],
        ]
        var configURL: URL {
            self.root.appendingPathComponent("config.json")
        }

        init() throws {
            let providers = self.root.appendingPathComponent(".config/codexbar/providers")
            try FileManager.default.createDirectory(at: providers, withIntermediateDirectories: true)
            try Data(#"""
            defineProvider({
              id: "fixture-plugin", name: "Fixture", endpoints: ["https://fixture.invalid"],
              settings: [{key: "TOKEN", title: "Token", type: "secure"},
                         {key: "OTHER", title: "Other", type: "secure"},
                         {key: "scope", title: "Scope", type: "plain"}],
              fetchUsage() { return {primary: {usedPercent: 1}}; }
            });
            """#.utf8).write(to: providers.appendingPathComponent("fixture.js"))
            let config: [String: Any] = ["version": 1, "providers": [
                [
                    "id": "fixture-plugin",
                    "enabled": true,
                    "pluginSettings": ["scope": "fixture"],
                    "pluginSecrets": ["TOKEN": "synthetic-old", "OTHER": "synthetic-other"],
                ], self.opaqueProvider,
            ]]
            try JSONSerialization.data(withJSONObject: config).write(to: self.configURL)
        }

        func remove() { try? FileManager.default.removeItem(at: self.root) }

        func providers() throws -> [[String: Any]] {
            let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: self.configURL))
                as? [String: Any])
            return try #require(json["providers"] as? [[String: Any]])
        }

        func run(_ args: [String], input: String = "") async throws -> SubprocessResult {
            let stdin = self.root.appendingPathComponent("stdin")
            try Data(input.utf8).write(to: stdin)
            let handle = try FileHandle(forReadingFrom: stdin)
            defer { try? handle.close() }
            return try await SubprocessRunner.run(
                binary: TestBuildProducts.executableURL(named: "CodexBarCLI").path,
                arguments: ["plugin", "secret"] + args + ["--json"],
                environment: [
                    "HOME": self.root.path,
                    "CFFIXED_USER_HOME": self.root.path,
                    "CODEXBAR_CONFIG": self.configURL.path,
                    "CODEXBAR_SUPPRESS_TEST_KEYCHAIN_ACCESS": "1",
                ],
                timeout: 15,
                standardInput: handle,
                acceptsNonZeroExit: true,
                label: "synthetic plugin secret")
        }
    }
}
