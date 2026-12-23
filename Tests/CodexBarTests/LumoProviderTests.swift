import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

struct LumoProviderTests {
    private static let account =
        #"{"store":"file","api_url":"https://lumo.proton.me/api","client_id":"linux-lumo-cli"}"#
    private static let credentials = """
    {"tokens":{"uid":"secretUID","access_token":"access-secret","refresh_token":"refresh-secret"},
     "master_key":"master-secret","api_key":{"key":"inference-secret"}}
    """

    private static func makeHome(
        account: String = Self.account,
        credentials: String = Self.credentials) throws -> URL
    {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = home.appendingPathComponent(".lumo")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(account.utf8).write(to: directory.appendingPathComponent("account.json"))
        try Data(credentials.utf8).write(to: directory.appendingPathComponent("credentials.json"))
        return home
    }

    @Test
    func `Linux preflight allows both explicit Lumo sessions without browser support`() async throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        for environment in [["HOME": home.path], ["LUMO_COOKIE": "AUTH-test=fixture"]] {
            for mode in [ProviderSourceMode.auto, .web] {
                let blocked = await CodexBarCLI.sourceModeRequiresWebSupport(
                    mode, provider: .lumo, environment: environment)
                #expect(!blocked)
            }
        }
    }

    @Test
    func `descriptor is an opt-in balance-only provider`() {
        let descriptor = LumoProviderDescriptor.descriptor
        #expect(descriptor.id == .lumo)
        #expect(descriptor.metadata.displayName == "Proton Lumo")
        #expect(!descriptor.metadata.defaultEnabled)
        #expect(descriptor.metadata.balanceOnly)
        #expect(descriptor.fetchPlan.sourceModes == [.auto, .web])
    }

    @Test
    func `file login projects only the session secrets and client to the bundled plugin`() async throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = home.appendingPathComponent(".lumo")
        let context = ProviderCutoverTestSupport.context(environment: ["LUMO_HOME": directory.path])
        let pipeline = LumoProviderDescriptor.descriptor.fetchPlan.pipeline
        let strategies = await pipeline.resolveStrategies(context)
        let strategy = try #require(strategies.first as? ScriptFetchStrategy)
        let values = try #require(strategy.resolveValues(context))
        #expect(values.secrets == ["UID": "secretUID", "TOKEN": "access-secret"])
        #expect(values.settings == ["CLIENT_ID": "linux-lumo-cli"])
        let file = directory.appendingPathComponent("credentials.json")
        #expect(try Data(contentsOf: file) == Data(Self.credentials.utf8))
        #expect(LumoSession.read(["LUMO_HOME": "relative", "HOME": home.path]) == nil)
        #expect(LumoSession.read([:]) == nil)
        try Data(repeating: 32, count: 65537).write(to: file)
        #expect(LumoSession.read(["HOME": home.path]) == nil)
    }

    @Test
    func `invalid Lumo Code logins are not discovered`() throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = home.appendingPathComponent(".lumo")
        let environment = ["HOME": home.path]
        for account in [
            Self.account.replacingOccurrences(of: "\"file\"", with: "\"keychain\""),
            Self.account.replacingOccurrences(of: "lumo.proton.me", with: "other.test"),
            Self.account.replacingOccurrences(of: "linux-lumo-cli", with: "other-client"),
            "{broken",
        ] {
            try Data(account.utf8).write(to: directory.appendingPathComponent("account.json"))
            #expect(LumoSession.read(environment) == nil)
        }
        try Data(Self.account.utf8).write(to: directory.appendingPathComponent("account.json"))
        for bad in ["env:ACCESS", "", "bad value", "=leading"] {
            let credentials = Self.credentials.replacingOccurrences(of: "access-secret", with: bad)
            try Data(credentials.utf8).write(to: directory.appendingPathComponent("credentials.json"))
            #expect(LumoSession.read(environment) == nil)
        }
        try FileManager.default.removeItem(at: directory.appendingPathComponent("credentials.json"))
        #expect(LumoSession.read(environment) == nil)
    }

    @Test
    func `only one AUTH cookie is accepted and a bad override never falls back to the file`() throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let credentials = try #require(LumoProviderDescriptor.descriptor.credentials)
        let base = ["HOME": home.path]
        #expect(LumoSession.read(base)?.clientID == "linux-lumo-cli")
        let environment = credentials.applyConfig(
            base: base, config: ProviderConfig(
                id: .lumo,
                cookieHeader: "Cookie: AUTH-test-user=fake.cookie_value-+/=~"))
        let session = try #require(LumoSession.read(environment))
        #expect(session.uid == "test-user")
        #expect(session.token == "fake.cookie_value-+/=~")
        #expect(session.clientID == nil)
        for value in [
            "sk-example", "AUTH-=token", "AUTH-user=", "REFRESH-user=secret", "AUTH-user=bad value",
            "AUTH-user=token; other=value", "AUTH-user=token\r\nX-Bad: true", "AUTH-us er=token",
            "session=AUTH-user=token",
        ] {
            #expect(LumoSession.read(["HOME": home.path, "LUMO_COOKIE": value]) == nil)
        }
    }

    @Test
    func `missing login reports setup guidance through the pipeline`() async {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let context = ProviderCutoverTestSupport.context(environment: ["HOME": home.path], runtime: .cli)
        let pipeline = LumoProviderDescriptor.descriptor.fetchPlan.pipeline
        let outcome = await pipeline.fetch(context: context, provider: .lumo)
        guard case let .failure(error) = outcome.result else {
            Issue.record("Expected a missing credential error")
            return
        }
        #expect((error as? ProviderFetchClassifiedError)?.kind == .missingCredential)
        #expect(error.localizedDescription.contains("Lumo Code"))
    }
}
