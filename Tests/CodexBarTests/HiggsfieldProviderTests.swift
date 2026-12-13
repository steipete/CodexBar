import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct HiggsfieldProviderTests {
    @Test
    func `missing CLI session explains how to sign in without making a request`() async {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let context = ProviderCutoverTestSupport.context(environment: ["HOME": home.path], runtime: .cli)
        let pipeline = HiggsfieldProviderDescriptor.descriptor.fetchPlan.pipeline
        let outcome = await pipeline.fetch(context: context, provider: .higgsfield)
        guard case let .failure(error) = outcome.result else {
            Issue.record("Expected a missing credential error")
            return
        }
        #expect((error as? ProviderFetchClassifiedError)?.kind == .missingCredential)
        #expect(error.localizedDescription.contains("higgsfield auth login"))
        #expect(error.localizedDescription.contains("higgsfield workspace set"))
    }

    @Test
    func `the bundled OAuth strategy reads only the current CLI session and workspace`() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = home.appendingPathComponent(".config/higgsfield")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let environment = ["HOME": home.path]
        let context = ProviderCutoverTestSupport.context(environment: environment)
        let descriptor = HiggsfieldProviderDescriptor.descriptor
        #expect(!descriptor.metadata.defaultEnabled)
        #expect(descriptor.metadata.balanceOnly)
        #expect(descriptor.fetchPlan.sourceModes == [.auto, .oauth])
        #expect(descriptor.credentials?.supportsAPIKeyOverride == false)
        let strategies = await descriptor.fetchPlan.pipeline.resolveStrategies(context)
        let strategy = try #require(strategies.first as? ScriptFetchStrategy)
        #expect(await !strategy.isAvailable(context))
        let credentials = directory.appendingPathComponent("credentials.json")
        let config = directory.appendingPathComponent("config.json")
        let valid = """
        {"access_token":"fixture","expires_at":4102444800,"token_type":"bearer","refresh_token":"private-marker"}
        """
        try Data(valid.utf8).write(to: credentials)
        #expect(await !strategy.isAvailable(context))
        try Data(#"{"workspace_id":"invalid"}"#.utf8).write(to: config)
        #expect(await !strategy.isAvailable(context))
        let workspace = UUID().uuidString.lowercased()
        try Data(#"{"workspace_id":"\#(workspace)"}"#.utf8).write(to: config)
        #expect(await strategy.isAvailable(context))
        let values = try #require(strategy.resolveValues(context))
        #expect(values.secrets == ["ACCESS_TOKEN": "fixture"])
        #expect(values.settings["WORKSPACE_ID"] == workspace)
        #expect(values.settings.values.allSatisfy { !$0.contains("fixture") && !$0.contains("private-marker") })
        #expect(descriptor.credentials?.resolveToken(environment: environment)?.source == .authFile)
        #expect(try Data(contentsOf: credentials) == Data(valid.utf8))
        #expect(try Data(contentsOf: config) == Data(#"{"workspace_id":"\#(workspace)"}"#.utf8))

        var scoped = environment
        scoped["HIGGSFIELD_WORKSPACE_ID"] = "invalid"
        #expect(HiggsfieldSession.read(scoped) == nil)
        let otherWorkspace = UUID().uuidString.lowercased()
        scoped["HIGGSFIELD_WORKSPACE_ID"] = otherWorkspace
        #expect(HiggsfieldSession.read(scoped)?.workspaceID == otherWorkspace)

        for invalid in [
            "{}", valid.replacingOccurrences(of: "4102444800", with: "1"),
            valid.replacingOccurrences(of: "bearer", with: "basic"),
            valid.replacingOccurrences(of: "fixture", with: "   "),
        ] {
            try Data(invalid.utf8).write(to: credentials)
            #expect(await !strategy.isAvailable(context))
            #expect(descriptor.credentials?.resolveToken(environment: environment) == nil)
        }
    }
}
