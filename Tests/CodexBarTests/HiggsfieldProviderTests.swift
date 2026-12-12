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

    @Test
    func `cycle inputs require valid amounts and a date in the next 31 local days`() throws {
        var cycle = HiggsfieldCreditCycle()
        let timeZone = try #require(TimeZone(secondsFromGMT: -21600))
        let now = try #require(ISO8601DateFormatter().date(from: "2028-02-01T01:00:00Z"))
        let reset = try #require(ISO8601DateFormatter().date(from: "2028-02-29T06:00:00Z"))
        func settings() -> [String: String] { cycle.scriptSettings(now: now, timeZone: timeZone) }
        cycle.allowance = "100.5"
        cycle.resetDate = "2028-02-29"
        #expect(settings().isEmpty)
        cycle.extraCredits = "0"
        #expect(settings()["CYCLE_RESET"] == String(Int(reset.timeIntervalSince1970)))
        #expect(cycle.scriptSettings(now: reset, timeZone: timeZone).isEmpty)
        for date in ["2028-01-31", "2028-02-30", "2028-02-1", "2028-03-03", "2028-12-31", ""] {
            cycle.resetDate = date
            #expect(settings().isEmpty)
        }
        cycle.resetDate = "2028-03-02"
        #expect(!settings().isEmpty)
        for invalid in ["0", "1e3", "1,000", "-1", "NaN", "inf", "0x1", "1.", ""] {
            cycle.allowance = invalid
            #expect(settings().isEmpty)
        }
    }

    @Test
    func `workspace fields round trip without recording an identifier or borrowing another cycle`() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = home.appendingPathComponent(".config/higgsfield")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let environment = ["HOME": home.path]
        let config = directory.appendingPathComponent("config.json")
        let workspace = UUID().uuidString.lowercased()
        try Data(#"{"workspace_id":"\#(workspace)"}"#.utf8).write(to: config)
        let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(
            suite: "HiggsfieldCreditCycle", environmentBase: environment)
        let implementation = HiggsfieldProviderImplementation()
        let context = fixture.settingsContext(provider: .higgsfield)
        let fields = implementation.settingsFields(context: context)
        try #require(fields.count == 3)
        let date = Date.now.addingTimeInterval(86400 * 5)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let inputs = ["100", "5.25", formatter.string(from: date)]
        for (field, value) in zip(fields, inputs) {
            field.binding.wrappedValue = value
        }
        let entry = try #require(fixture.settings.providerConfig(for: .higgsfield))
        let encoded = try JSONEncoder().encode(entry)
        let json = try #require(String(data: encoded, encoding: .utf8))
        #expect(!json.lowercased().contains(workspace))
        let decoded = try JSONDecoder().decode(ProviderConfig.self, from: encoded)
        #expect(decoded.higgsfieldCreditCycles == entry.higgsfieldCreditCycles)
        let descriptor = HiggsfieldProviderDescriptor.descriptor
        let app = try #require(implementation.settingsSnapshot(context: .init(
            settings: fixture.settings, tokenOverride: nil)))
        let cli = try #require(descriptor.settingsSection.credentialContribution(
            context: .init(config: decoded, account: nil)))
        let auth = #"{"access_token":"fixture","expires_at":4102444800,"token_type":"bearer"}"#
        try Data(auth.utf8).write(to: directory.appendingPathComponent("credentials.json"))
        let strategies = await descriptor.fetchPlan.pipeline.resolveStrategies(
            ProviderCutoverTestSupport.context(environment: environment))
        let strategy = try #require(strategies.first as? ScriptFetchStrategy)
        for contribution in [app, cli] {
            let snapshot = ProviderSettingsSnapshot(contributions: [contribution])
            let scoped = ProviderCutoverTestSupport.context(environment: environment, settings: snapshot)
            #expect(strategy.resolveValues(scoped)?.settings["CYCLE_EXTRA"] == "5.25")
            var other = environment
            other["HIGGSFIELD_WORKSPACE_ID"] = UUID().uuidString
            let switched = ProviderCutoverTestSupport.context(environment: other, settings: snapshot)
            #expect(strategy.resolveValues(switched)?.settings["CYCLE_ALLOWANCE"] == nil)
        }
        try Data(#"{"workspace_id":"\#(UUID().uuidString)"}"#.utf8).write(to: config)
        let newFields = implementation.settingsFields(context: context)
        #expect(newFields.map(\.binding.wrappedValue) == ["", "", ""])
        for field in fields {
            field.binding.wrappedValue = ""
        }
        #expect(fixture.settings.providerConfig(for: .higgsfield)?.higgsfieldCreditCycles.isEmpty == true)
    }

    @Test
    func `only the estimated credit window changes the menu label`() {
        let descriptor = HiggsfieldProviderDescriptor.descriptor
        let now = Date.now
        let balance = UsageSnapshot(primary: nil, secondary: nil, updatedAt: now, dataConfidence: .exact)
        let window = RateWindow(
            usedPercent: 25,
            windowMinutes: nil,
            resetsAt: now.addingTimeInterval(86400),
            resetDescription: nil,
            quotaLimit: 100,
            quotaUnit: "credits")
        let estimate = UsageSnapshot(primary: window, secondary: nil, updatedAt: now, dataConfidence: .estimated)
        func label(_ snapshot: UsageSnapshot) -> String {
            descriptor.presentation.rateWindowLabels(metadata: descriptor.metadata, snapshot: snapshot).primary
        }
        #expect(label(balance) == "Credits")
        #expect(label(estimate) == "Estimated")
        #expect(!IconRemainingResolver.usesNeutralGlyph(provider: .higgsfield, snapshot: estimate))
    }
}
