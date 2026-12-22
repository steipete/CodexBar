import Foundation
import Testing
@testable import CodexBarCore

struct MuseLoginUpgradeTests {
    @Test(arguments: [false, true], [false, true])
    func `existing login keeps its account across restarts with relocated paths`(
        customHome: Bool, customConfig: Bool) throws
    {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("original")
        let legacy = home.appendingPathComponent(".config/muse/auth.json")
        let moved = root.appendingPathComponent("new-home")
        let config = root.appendingPathComponent("custom-config")
        let original = Data(#"{"providers":{"meta":{"access_token":"dca:fixture-original"}}}"#.utf8)
        try FileManager.default.createDirectory(
            at: legacy.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try original.write(to: legacy)
        var env: [String: String] = [:]
        if customHome { env["HOME"] = moved.path }
        if customConfig { env["XDG_CONFIG_HOME"] = config.path }
        try KeychainAccessGate.withTaskOverrideForTesting(true) {
            for _ in 0..<2 {
                let token = try MuseCredentials.accessToken(environment: env, homeDirectory: home)
                #expect(token == "dca:fixture-original")
                #expect(MuseCredentials.hasLogin(environment: env, homeDirectory: home))
            }
            let other = config.appendingPathComponent("muse/auth.json")
            try FileManager.default.createDirectory(
                at: other.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try Data(#"{"providers":{"meta":{"access_token":"dca:fixture-new"}}}"#.utf8).write(to: other)
            let preserved = try MuseCredentials.accessToken(environment: env, homeDirectory: home)
            #expect(preserved == "dca:fixture-original")
            env["MUSE_AUTH_PATH"] = other.path
            let selected = try MuseCredentials.accessToken(environment: env, homeDirectory: home)
            #expect(selected == "dca:fixture-new")
        }
        #expect(try Data(contentsOf: legacy) == original)
        #expect(!FileManager.default.fileExists(atPath: moved.path))
    }
}
