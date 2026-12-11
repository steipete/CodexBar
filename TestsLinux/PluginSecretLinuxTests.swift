import Commander
import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct PluginSecretLinuxTests {
    @Test
    func `secret command parses stdin input and rejects conflicting config saves`() throws {
        let program = Program(descriptors: CodexBarCLI.commandDescriptors(for: "plugin"))
        let invocation = try program.resolve(arguments: ["plugin", "secret", "set", "fixture", "TOKEN", "--json"])
        #expect(invocation.path == ["plugin", "secret", "set"])
        #expect(try CodexBarCLI.readPluginSecret(isTerminal: false) { Data("synthetic-secret\n".utf8) }
            == "synthetic-secret")
        #expect(throws: CLIArgumentError.self) {
            try CodexBarCLI.readPluginSecret(isTerminal: true) { Data() }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CodexBarConfigStore(fileURL: directory.appendingPathComponent("config.json"))
        let baseline = CodexBarConfig.makeDefault()
        try store.save(baseline)
        let snapshot = try store.loadSnapshot()
        var changed = baseline
        changed.shareUsageWithCLI = true
        try store.save(changed)
        #expect(throws: (any Error).self) { try store.save(baseline, ifUnchanged: snapshot.data) }
        #expect(try store.load()?.shareUsageWithCLI == true)
        try store.save(baseline, ifUnchanged: store.loadSnapshot().data)
        #expect(try store.load()?.shareUsageWithCLI == false)
    }
}
