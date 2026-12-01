import Foundation
import Testing
@testable import CodexBarCore

struct StepFunSettingsReaderTests {
    @Test
    func `reads STEPFUN_TOKEN`() {
        let env = ["STEPFUN_TOKEN": "some-oasis-token-value"]
        #expect(StepFunSettingsReader.token(environment: env) == "some-oasis-token-value")
    }

    @Test
    func `reads STEPFUN_USERNAME`() {
        let env = ["STEPFUN_USERNAME": "user@example.com"]
        #expect(StepFunSettingsReader.username(environment: env) == "user@example.com")
    }

    @Test
    func `reads STEPFUN_PASSWORD`() {
        let env = ["STEPFUN_PASSWORD": "secret123"]
        #expect(StepFunSettingsReader.password(environment: env) == "secret123")
    }

    @Test
    func `trims whitespace from token`() {
        let env = ["STEPFUN_TOKEN": "  some-token  "]
        #expect(StepFunSettingsReader.token(environment: env) == "some-token")
    }

    @Test
    func `strips double quotes from token`() {
        let env = ["STEPFUN_TOKEN": "\"some-token\""]
        #expect(StepFunSettingsReader.token(environment: env) == "some-token")
    }

    @Test
    func `strips single quotes from token`() {
        let env = ["STEPFUN_TOKEN": "'some-token'"]
        #expect(StepFunSettingsReader.token(environment: env) == "some-token")
    }

    @Test
    func `returns nil when no env vars present`() {
        #expect(StepFunSettingsReader.token(environment: [:]) == nil)
        #expect(StepFunSettingsReader.username(environment: [:]) == nil)
        #expect(StepFunSettingsReader.password(environment: [:]) == nil)
    }

    @Test
    func `returns nil for empty values`() {
        let env = ["STEPFUN_TOKEN": "", "STEPFUN_USERNAME": "", "STEPFUN_PASSWORD": ""]
        #expect(StepFunSettingsReader.token(environment: env) == nil)
        #expect(StepFunSettingsReader.username(environment: env) == nil)
        #expect(StepFunSettingsReader.password(environment: env) == nil)
    }

    @Test
    func `returns nil for whitespace-only values`() {
        let env = ["STEPFUN_TOKEN": "   "]
        #expect(StepFunSettingsReader.token(environment: env) == nil)
    }
}

struct StepFunProviderTokenResolverTests {
    @Test
    func `resolves token from environment`() {
        let env = ["STEPFUN_TOKEN": "my-test-token"]
        let resolution = ProviderTokenResolver.resolution(for: .stepfun, environment: env)
        #expect(resolution?.token == "my-test-token")
        #expect(resolution?.source == .environment)
    }

    @Test
    func `returns nil when token absent`() {
        let resolution = ProviderTokenResolver.resolution(for: .stepfun, environment: [:])
        #expect(resolution == nil)
    }
}

struct StepFunUsageFetcherParsingTests {
    @Test
    func `parses real API response format with string timestamps and integer rates`() throws {
        // This matches the actual StepFun API response format:
        // - timestamps as strings (e.g. "1777528800")
        // - rates can be integers (e.g. 1) or floats (e.g. 0.99781543)
        let json = """
        {
            "status": 1,
            "desc": "",
            "five_hour_usage_left_rate": 1,
            "five_hour_usage_reset_time": "1777528800",
            "weekly_usage_left_rate": 0.99781543,
            "weekly_usage_reset_time": "1777899600"
        }
        """
        let data = Data(json.utf8)
        let snapshot = try StepFunUsageFetcher._parseSnapshotForTesting(data)

        #expect(snapshot.fiveHourUsageLeftRate == 1.0)
        #expect(snapshot.weeklyUsageLeftRate > 0.997 && snapshot.weeklyUsageLeftRate < 0.998)
    }

    @Test
    func `parses response with float rates and integer timestamps`() throws {
        let json = """
        {
            "status": 1,
            "five_hour_usage_left_rate": 0.75,
            "weekly_usage_left_rate": 0.5,
            "five_hour_usage_reset_time": 1746000000,
            "weekly_usage_reset_time": 1746500000
        }
        """
        let data = Data(json.utf8)
        let snapshot = try StepFunUsageFetcher._parseSnapshotForTesting(data)

        #expect(snapshot.fiveHourUsageLeftRate == 0.75)
        #expect(snapshot.weeklyUsageLeftRate == 0.5)
    }

    @Test
    func `throws on failed API status`() {
        let json = """
        {
            "status": 0,
            "message": "Unauthorized",
            "five_hour_usage_left_rate": 0.75,
            "weekly_usage_left_rate": 0.5,
            "five_hour_usage_reset_time": "1746000000",
            "weekly_usage_reset_time": "1746500000"
        }
        """
        let data = Data(json.utf8)
        #expect(throws: StepFunUsageError.self) {
            try StepFunUsageFetcher._parseSnapshotForTesting(data)
        }
    }

    @Test
    func `throws on missing fields`() {
        let json = """
        {
            "status": 1
        }
        """
        let data = Data(json.utf8)
        #expect(throws: StepFunUsageError.self) {
            try StepFunUsageFetcher._parseSnapshotForTesting(data)
        }
    }

    @Test
    func `throws on invalid JSON`() {
        let data = Data("not json".utf8)
        #expect(throws: StepFunUsageError.self) {
            try StepFunUsageFetcher._parseSnapshotForTesting(data)
        }
    }

    @Test
    func `snapshot maps to UsageSnapshot correctly`() throws {
        let json = """
        {
            "status": 1,
            "five_hour_usage_left_rate": 0.8,
            "weekly_usage_left_rate": 0.6,
            "five_hour_usage_reset_time": "1746000000",
            "weekly_usage_reset_time": "1746500000"
        }
        """
        let data = Data(json.utf8)
        let snapshot = try StepFunUsageFetcher._parseSnapshotForTesting(data)
        let usage = snapshot.toUsageSnapshot()

        // Five-hour window: 20% used (1.0 - 0.8)
        let primaryUsed = usage.primary?.usedPercent ?? 0
        #expect(primaryUsed > 19.9 && primaryUsed < 20.1)

        // Weekly window: 40% used (1.0 - 0.6)
        let secondaryUsed = usage.secondary?.usedPercent ?? 0
        #expect(secondaryUsed > 39.9 && secondaryUsed < 40.1)
        #expect(usage.secondary?.windowMinutes == 10080)

        // Identity
        #expect(usage.identity?.providerID == .stepfun)
        #expect(usage.identity?.loginMethod == "password")
    }

    @Test
    func `clamps used percent to 0-100 range`() throws {
        let json = """
        {
            "status": 1,
            "five_hour_usage_left_rate": 0.0,
            "weekly_usage_left_rate": 1,
            "five_hour_usage_reset_time": "1746000000",
            "weekly_usage_reset_time": "1746500000"
        }
        """
        let data = Data(json.utf8)
        let snapshot = try StepFunUsageFetcher._parseSnapshotForTesting(data)
        let usage = snapshot.toUsageSnapshot()

        // 0% remaining → 100% used
        #expect(usage.primary?.usedPercent == 100.0)
        // 100% remaining → 0% used (integer 1 parsed as 1.0)
        #expect(usage.secondary?.usedPercent == 0.0)
    }

    // MARK: - Credit-plan parsing

    @Test
    func `parses credit-plan response and maps credit as primary window`() throws {
        // Real StepFun Mini-plan response: plan_family=2 with credit data.
        // The 5h/weekly rate fields are 0 (no rate-limit window for credit plans).
        let json = """
        {
            "status": 1,
            "five_hour_usage_left_rate": 0,
            "five_hour_usage_reset_time": "0",
            "weekly_usage_left_rate": 0,
            "weekly_usage_reset_time": "0",
            "plan_family": 2,
            "plan_credit_rate_limit": {
                "subscription_credit_left_rate": 0.9641096,
                "subscription_credit_reset_time": "1786288293",
                "topup_credit_left_rate": 0,
                "credit_buckets": [
                    {
                        "type": 1,
                        "credit_total": "400000000",
                        "credit_residual": "385643853",
                        "expire_at": "1792416128",
                        "next_reset_at": "1786288293"
                    }
                ]
            }
        }
        """
        let data = Data(json.utf8)
        let snapshot = try StepFunUsageFetcher._parseSnapshotForTesting(data)

        #expect(snapshot.isCreditPlan == true)
        #expect(snapshot.creditLeftRate ?? 0 > 0.96)
        let usage = snapshot.toUsageSnapshot()

        // Credit balance → primary window: ~3.6% used (1 - 0.9641)
        let primaryUsed = usage.primary?.usedPercent ?? -1
        #expect(primaryUsed > 3.5 && primaryUsed < 3.7)

        // The monthly credit pool (with a real reset time) carries a monthly windowMinutes so
        // it feeds the plan-utilization history + pace forecast (parity with Codex/Claude).
        #expect(usage.primary?.windowMinutes == 30 * 24 * 60)

        // No secondary window for credit plans.
        #expect(usage.secondary == nil)
    }

    @Test
    func `zero credit reset does not activate monthly pace`() throws {
        let json = """
        {
            "status": 1,
            "plan_family": 2,
            "plan_credit_rate_limit": {
                "subscription_credit_left_rate": 0.5,
                "subscription_credit_reset_time": "0"
            }
        }
        """
        let snapshot = try StepFunUsageFetcher._parseSnapshotForTesting(Data(json.utf8))
        let usage = snapshot.toUsageSnapshot()

        #expect(snapshot.creditResetTime == nil)
        #expect(usage.primary?.windowMinutes == nil)
        #expect(usage.primary?.resetsAt == nil)
        #expect(usage.primary?.resetDescription == nil)
        #expect(Self.primaryLabel(for: usage) == "Credit")
    }

    @Test
    func `does not treat rate-window plan as credit plan`() throws {
        // plan_family absent → classic rate-window plan, unchanged behavior.
        let json = """
        {
            "status": 1,
            "five_hour_usage_left_rate": 0.8,
            "weekly_usage_left_rate": 0.6,
            "five_hour_usage_reset_time": "1746000000",
            "weekly_usage_reset_time": "1746500000"
        }
        """
        let data = Data(json.utf8)
        let snapshot = try StepFunUsageFetcher._parseSnapshotForTesting(data)

        #expect(snapshot.isCreditPlan == false)
        let usage = snapshot.toUsageSnapshot()
        #expect(usage.primary?.usedPercent ?? 0 > 19.9 && usage.primary?.usedPercent ?? 0 < 20.1)
        #expect(usage.secondary?.usedPercent ?? 0 > 39.9 && usage.secondary?.usedPercent ?? 0 < 40.1)
    }

    @Test
    func `uses credit buckets when explicit rate is absent`() throws {
        // No subscription_credit_left_rate, but buckets provide residual/total.
        let json = """
        {
            "status": 1,
            "five_hour_usage_left_rate": 0,
            "five_hour_usage_reset_time": "0",
            "weekly_usage_left_rate": 0,
            "weekly_usage_reset_time": "0",
            "plan_family": 2,
            "plan_credit_rate_limit": {
                "subscription_credit_reset_time": "1786288293",
                "credit_buckets": [
                    {
                        "credit_total": "1000",
                        "credit_residual": "750",
                        "expire_at": "1792416128",
                        "next_reset_at": "1786288293"
                    }
                ]
            }
        }
        """
        let data = Data(json.utf8)
        let snapshot = try StepFunUsageFetcher._parseSnapshotForTesting(data)

        #expect(snapshot.isCreditPlan == true)
        // 750/1000 = 0.75 remaining
        #expect(snapshot.creditLeftRate ?? 0 > 0.749 && snapshot.creditLeftRate ?? 0 < 0.751)
        let usage = snapshot.toUsageSnapshot()
        // 25% used
        #expect(usage.primary?.usedPercent ?? -1 > 24.9 && usage.primary?.usedPercent ?? -1 < 25.1)
    }

    @Test
    func `live rolling windows win over a credit-family id`() throws {
        // Robustness across the 2026-06-18 Coding Plan → Token Plan split: the
        // grandfathered Coding Plan meters live 5h/weekly windows. A live window must
        // route to the rolling-window renderer even if the same payload also reports
        // plan_family=2, so a stale/changed family id can never send a windowed plan
        // to the credit renderer (which would drop the real windows and show a bogus
        // credit balance).
        let json = """
        {
            "status": 1,
            "five_hour_usage_left_rate": 0.8,
            "five_hour_usage_reset_time": "1746000000",
            "weekly_usage_left_rate": 0.6,
            "weekly_usage_reset_time": "1746500000",
            "plan_family": 2,
            "plan_credit_rate_limit": { "subscription_credit_left_rate": 1, "credit_buckets": [] }
        }
        """
        let snapshot = try StepFunUsageFetcher._parseSnapshotForTesting(Data(json.utf8))

        #expect(snapshot.isCreditPlan == false)
        let usage = snapshot.toUsageSnapshot()
        #expect(usage.primary?.windowMinutes == 300)
        #expect(usage.secondary?.windowMinutes == 10080)
    }

    @Test
    func `falls back to the credit-family id only when the payload is otherwise ambiguous`() throws {
        // A brand-new plan with neither a live window nor a credit pool yet leaves
        // plan_family as the only signal: 2 == Token Plan (Credit family), else Coding.
        let creditFamily = """
        {"status":1,"five_hour_usage_left_rate":0,"five_hour_usage_reset_time":"0",\
        "weekly_usage_left_rate":0,"weekly_usage_reset_time":"0","plan_family":2}
        """
        let windowFamily = """
        {"status":1,"five_hour_usage_left_rate":0,"five_hour_usage_reset_time":"0",\
        "weekly_usage_left_rate":0,"weekly_usage_reset_time":"0","plan_family":1}
        """
        let creditSnapshot = try StepFunUsageFetcher._parseSnapshotForTesting(Data(creditFamily.utf8))
        #expect(creditSnapshot.isCreditPlan == true)
        let usage = creditSnapshot.toUsageSnapshot()
        #expect(usage.primary == nil)
        #expect(usage.secondary == nil)
        #expect(usage.identity?.providerID == .stepfun)
        #expect(usage.updatedAt == creditSnapshot.updatedAt)
        #expect(Self.primaryLabel(for: usage) == "5h Window")
        #expect(try StepFunUsageFetcher._parseSnapshotForTesting(Data(windowFamily.utf8)).isCreditPlan == false)
    }

    @Test
    func `classifies exhausted zero-credit pool without a family id`() throws {
        let json = """
        {
            "status": 1,
            "five_hour_usage_left_rate": 0,
            "five_hour_usage_reset_time": "0",
            "weekly_usage_left_rate": 0,
            "weekly_usage_reset_time": "0",
            "plan_credit_rate_limit": {
                "subscription_credit_left_rate": 0,
                "subscription_credit_reset_time": "1786288293"
            }
        }
        """
        let snapshot = try StepFunUsageFetcher._parseSnapshotForTesting(Data(json.utf8))

        #expect(snapshot.isCreditPlan == true)
        #expect(snapshot.creditLeftRate == 0)
        let usage = snapshot.toUsageSnapshot()
        #expect(usage.primary?.usedPercent == 100)
        #expect(usage.secondary == nil)
        #expect(Self.primaryLabel(for: usage) == "Credit")
    }

    @Test
    func `classifies zero-credit pool when only top-up field is present`() throws {
        let json = """
        {
            "status": 1,
            "five_hour_usage_left_rate": 0,
            "five_hour_usage_reset_time": "0",
            "weekly_usage_left_rate": 0,
            "weekly_usage_reset_time": "0",
            "plan_credit_rate_limit": {
                "topup_credit_left_rate": 0
            }
        }
        """
        let snapshot = try StepFunUsageFetcher._parseSnapshotForTesting(Data(json.utf8))

        #expect(snapshot.isCreditPlan == true)
        #expect(snapshot.creditLeftRate == 0)
        let usage = snapshot.toUsageSnapshot()
        #expect(usage.primary?.usedPercent == 100)
        #expect(usage.secondary == nil)
        #expect(usage.primary?.windowMinutes == nil)
        #expect(usage.primary?.resetsAt == nil)
        #expect(usage.primary?.resetDescription == nil)
        #expect(Self.primaryLabel(for: usage) == "Credit")
    }

    @Test
    func `weights mixed subscription and top-up credit buckets`() throws {
        let json = """
        {
            "status": 1,
            "plan_family": 2,
            "plan_credit_rate_limit": {
                "subscription_credit_left_rate": 0.8,
                "topup_credit_left_rate": 0.5,
                "credit_buckets": [
                    { "credit_total": "100", "credit_residual": "80" },
                    { "credit_total": "300", "credit_residual": "150" }
                ]
            }
        }
        """
        let snapshot = try StepFunUsageFetcher._parseSnapshotForTesting(Data(json.utf8))

        // The independent rates sum to 1.3, but the weighted balance is
        // (80 + 150) / (100 + 300) = 0.575 remaining, or 42.5% used.
        #expect(snapshot.creditLeftRate == 0.575)
        #expect(abs((snapshot.toUsageSnapshot().primary?.usedPercent ?? 0) - 42.5) < 0.0001)
        #expect(snapshot.toUsageSnapshot().primary?.windowMinutes == nil)
        #expect(Self.primaryLabel(for: snapshot.toUsageSnapshot()) == "Credit")
    }

    @Test
    func `falls back to subscription rate for incomplete credit buckets`() throws {
        let json = """
        {
            "status": 1,
            "plan_family": 2,
            "plan_credit_rate_limit": {
                "subscription_credit_left_rate": 0.6,
                "topup_credit_left_rate": 0.4,
                "credit_buckets": [
                    { "credit_total": "100" }
                ]
            }
        }
        """
        let snapshot = try StepFunUsageFetcher._parseSnapshotForTesting(Data(json.utf8))

        #expect(snapshot.creditLeftRate == 0.6)
        #expect(snapshot.toUsageSnapshot().primary?.usedPercent == 40)
    }

    @Test
    func `credit plan does not throw when rate fields are missing`() throws {
        // A credit-plan response might omit the rate-window fields entirely.
        let json = """
        {
            "status": 1,
            "plan_family": 2,
            "plan_credit_rate_limit": {
                "subscription_credit_left_rate": 0.5,
                "subscription_credit_reset_time": "1786288293"
            }
        }
        """
        let data = Data(json.utf8)
        let snapshot = try StepFunUsageFetcher._parseSnapshotForTesting(data)

        #expect(snapshot.isCreditPlan == true)
        let usage = snapshot.toUsageSnapshot()
        #expect(usage.primary?.usedPercent == 50.0)
        #expect(usage.secondary == nil)
    }

    @Test
    func `credit plan labels the primary lane as Credit`() throws {
        // Matches a live Token Plan (Plus) account: rate windows are zeroed with
        // "0" reset times, the real quota is the monthly credit pool.
        let json = """
        {
            "status": 1,
            "desc": "",
            "five_hour_usage_left_rate": 0,
            "five_hour_usage_reset_time": "0",
            "weekly_usage_left_rate": 0,
            "weekly_usage_reset_time": "0",
            "plan_family": 2,
            "plan_credit_rate_limit": {
                "subscription_credit_left_rate": 0.9954225,
                "subscription_credit_reset_time": "1792472633",
                "topup_credit_left_rate": 0,
                "credit_buckets": [
                    {
                        "type": 1,
                        "credit_total": "1600000000",
                        "credit_residual": "1592675954"
                    }
                ]
            }
        }
        """
        let data = Data(json.utf8)
        let snapshot = try StepFunUsageFetcher._parseSnapshotForTesting(data)
        #expect(snapshot.isCreditPlan == true)

        let usage = snapshot.toUsageSnapshot()
        #expect(Self.primaryLabel(for: usage) == "Credit")
    }

    @Test
    func `coding plan keeps the 5h Window label`() throws {
        // Grandfathered Coding Plan: live rolling 5h/weekly windows, no credit pool.
        let json = """
        {
            "status": 1,
            "desc": "",
            "five_hour_usage_left_rate": 1,
            "five_hour_usage_reset_time": "1777528800",
            "weekly_usage_left_rate": 0.99781543,
            "weekly_usage_reset_time": "1777899600"
        }
        """
        let data = Data(json.utf8)
        let snapshot = try StepFunUsageFetcher._parseSnapshotForTesting(data)
        #expect(snapshot.isCreditPlan == false)

        let usage = snapshot.toUsageSnapshot()
        #expect(Self.primaryLabel(for: usage) == "5h Window")
    }

    @Test
    func `labels top-up-only credit lane as Credit without a reset timestamp`() throws {
        // Top-up-only balance: no subscription rate and no reset timestamp. The credit
        // lane therefore has no monthly pace sentinel on windowMinutes, but must still
        // not be labeled as the Coding Plan's 5h window.
        let json = """
        {
            "status": 1,
            "desc": "",
            "five_hour_usage_left_rate": 0,
            "five_hour_usage_reset_time": "0",
            "weekly_usage_left_rate": 0,
            "weekly_usage_reset_time": "0",
            "plan_family": 2,
            "plan_credit_rate_limit": {
                "topup_credit_left_rate": 0.4
            }
        }
        """
        let data = Data(json.utf8)
        let snapshot = try StepFunUsageFetcher._parseSnapshotForTesting(data)
        #expect(snapshot.isCreditPlan == true)

        let usage = snapshot.toUsageSnapshot()
        #expect(usage.primary != nil)
        #expect(usage.secondary == nil)
        #expect(usage.primary?.windowMinutes == nil)
        #expect(usage.primary?.resetsAt == nil)
        #expect(Self.primaryLabel(for: usage) == "Credit")
    }

    @Test
    func `labels credit lane as Credit when reset timestamp is zero`() throws {
        // A zero reset timestamp means "no reset configured", not epoch 0: the credit
        // lane still shows as Credit and must not acquire a monthly pace.
        let json = """
        {
            "status": 1,
            "desc": "",
            "five_hour_usage_left_rate": 0,
            "five_hour_usage_reset_time": "0",
            "weekly_usage_left_rate": 0,
            "weekly_usage_reset_time": "0",
            "plan_family": 2,
            "plan_credit_rate_limit": {
                "subscription_credit_left_rate": 0.2,
                "subscription_credit_reset_time": "0"
            }
        }
        """
        let data = Data(json.utf8)
        let snapshot = try StepFunUsageFetcher._parseSnapshotForTesting(data)
        #expect(snapshot.isCreditPlan == true)

        let usage = snapshot.toUsageSnapshot()
        #expect(usage.primary?.windowMinutes == nil)
        #expect(usage.primary?.resetsAt == nil)
        #expect(Self.primaryLabel(for: usage) == "Credit")
    }

    private static func primaryLabel(for snapshot: UsageSnapshot) -> String {
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .stepfun)
        return descriptor.presentation.rateWindowLabels(metadata: descriptor.metadata, snapshot: snapshot).primary
    }
}

struct StepFunTokenNormalizerTests {
    @Test
    func `extracts Oasis-Token from cookie header`() {
        let input = "Oasis-Token=abc123...def456; Oasis-Webid=someid"
        #expect(StepFunTokenNormalizer.normalize(input) == "abc123...def456")
    }

    @Test
    func `returns raw value when not a cookie header`() {
        let input = "abc123...def456"
        #expect(StepFunTokenNormalizer.normalize(input) == "abc123...def456")
    }

    @Test
    func `returns empty for empty string`() {
        #expect(StepFunTokenNormalizer.normalize("").isEmpty)
    }

    @Test
    func `trims whitespace`() {
        #expect(StepFunTokenNormalizer.normalize("  token123  ") == "token123")
    }
}

@Suite(.serialized)
struct StepFunTokenRefreshTests {
    private struct StubClaudeFetcher: ClaudeUsageFetching {
        func loadLatestUsage(model _: String) async throws -> ClaudeUsageSnapshot {
            throw ClaudeUsageError.parseFailed("stub")
        }

        func debugRawProbe(model _: String) async -> String {
            "stub"
        }

        func detectVersion() -> String? {
            nil
        }
    }

    @Test
    func `refresh token returns combined token pair`() async throws {
        try await self.withStubProtocol { recorder in
            StepFunStubURLProtocol.handler = { request in
                #expect(request.url?.path.contains("RefreshToken") == true)
                #expect(request.value(forHTTPHeaderField: "Oasis-Token") == "old-access...old-refresh")
                #expect(request.value(forHTTPHeaderField: "Cookie")?.contains("old-access...old-refresh") == true)
                recorder.recordRefreshCall()
                return Self.jsonResponse(
                    for: request,
                    body: """
                    {
                        "accessToken": {"raw": "new-access"},
                        "refreshToken": {"raw": "new-refresh"}
                    }
                    """)
            }

            let token = try await StepFunUsageFetcher.refreshToken(token: "old-access...old-refresh")
            #expect(token == "new-access...new-refresh")
            #expect(recorder.refreshCallCount == 1)
        }
    }

    @Test
    func `manual token auth failure refreshes token account and retries usage`() async throws {
        let accountID = UUID()
        let updateRecorder = StepFunTokenUpdateRecorder()

        try await self.withStubProtocol { recorder in
            StepFunStubURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.contains("QueryStepPlanRateLimit") {
                    let call = recorder.recordUsageCall()
                    if call == 1 {
                        #expect(request.value(forHTTPHeaderField: "Cookie")?
                            .contains("old-access...old-refresh") == true)
                        return Self.jsonResponse(for: request, statusCode: 401, body: #"{"error":"unauthorized"}"#)
                    }

                    #expect(request.value(forHTTPHeaderField: "Cookie")?.contains("new-access...new-refresh") == true)
                    return Self.usageResponse(for: request)
                }

                if path.contains("RefreshToken") {
                    recorder.recordRefreshCall()
                    #expect(request.value(forHTTPHeaderField: "Oasis-Token") == "old-access...old-refresh")
                    return Self.jsonResponse(
                        for: request,
                        body: """
                        {
                            "accessToken": {"raw": "new-access"},
                            "refreshToken": {"raw": "new-refresh"}
                        }
                        """)
                }

                if path.contains("GetStepPlanStatus") {
                    return Self.jsonResponse(
                        for: request,
                        body: #"{"status":1,"subscription":{"name":"Plus","plan_type":1,"status":1}}"#)
                }

                return Self.jsonResponse(for: request, statusCode: 404, body: #"{"error":"unexpected"}"#)
            }

            let settings = ProviderSettingsSnapshot.make(
                stepfun: ProviderSettingsSnapshot.StepFunProviderSettings(
                    cookieSource: .manual,
                    manualToken: "old-access...old-refresh"))
            let context = self.makeContext(
                settings: settings,
                selectedTokenAccountID: accountID,
                tokenUpdater: { provider, updatedAccountID, token in
                    #expect(provider == .stepfun)
                    #expect(updatedAccountID == accountID)
                    await updateRecorder.record(token)
                })

            let result = try await StepFunWebFetchStrategy().fetch(context)

            #expect(result.usage.identity?.loginMethod == "Plus")
            #expect(recorder.usageCallCount == 2)
            #expect(recorder.refreshCallCount == 1)
            let updatedToken = await updateRecorder.recordedToken()
            #expect(updatedToken == "new-access...new-refresh")
        }
    }

    @Test
    func `manual token auth failure refreshes settings token and retries usage`() async throws {
        let updateRecorder = StepFunTokenUpdateRecorder()

        try await self.withStubProtocol { recorder in
            StepFunStubURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.contains("QueryStepPlanRateLimit") {
                    let call = recorder.recordUsageCall()
                    if call == 1 {
                        return Self.jsonResponse(for: request, statusCode: 401, body: #"{"error":"unauthorized"}"#)
                    }

                    #expect(request.value(forHTTPHeaderField: "Cookie")?.contains("new-access...new-refresh") == true)
                    return Self.usageResponse(for: request)
                }

                if path.contains("RefreshToken") {
                    recorder.recordRefreshCall()
                    return Self.jsonResponse(
                        for: request,
                        body: """
                        {
                            "accessToken": {"raw": "new-access"},
                            "refreshToken": {"raw": "new-refresh"}
                        }
                        """)
                }

                if path.contains("GetStepPlanStatus") {
                    return Self.jsonResponse(
                        for: request,
                        body: #"{"status":1,"subscription":{"name":"Plus","plan_type":1,"status":1}}"#)
                }

                return Self.jsonResponse(for: request, statusCode: 404, body: #"{"error":"unexpected"}"#)
            }

            let settings = ProviderSettingsSnapshot.make(
                stepfun: ProviderSettingsSnapshot.StepFunProviderSettings(
                    cookieSource: .manual,
                    manualToken: "old-access...old-refresh"))
            let context = self.makeContext(
                settings: settings,
                manualTokenUpdater: { provider, token in
                    #expect(provider == .stepfun)
                    await updateRecorder.record(token)
                })

            _ = try await StepFunWebFetchStrategy().fetch(context)

            #expect(recorder.usageCallCount == 2)
            #expect(recorder.refreshCallCount == 1)
            let updatedToken = await updateRecorder.recordedToken()
            #expect(updatedToken == "new-access...new-refresh")
        }
    }

    @Test
    func `stale cached token falls back to configured env token`() async throws {
        CookieHeaderCache.store(provider: .stepfun, cookieHeader: "stale-access...stale-refresh", sourceLabel: "test")
        defer { CookieHeaderCache.clear(provider: .stepfun) }

        try await self.withStubProtocol { recorder in
            StepFunStubURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.contains("QueryStepPlanRateLimit") {
                    let call = recorder.recordUsageCall()
                    if call == 1 {
                        #expect(request.value(forHTTPHeaderField: "Cookie")?
                            .contains("stale-access...stale-refresh") == true)
                        return Self.jsonResponse(for: request, statusCode: 401, body: #"{"error":"unauthorized"}"#)
                    }

                    #expect(request.value(forHTTPHeaderField: "Cookie")?.contains("env-access...env-refresh") == true)
                    return Self.usageResponse(for: request)
                }

                if path.contains("RefreshToken") {
                    recorder.recordRefreshCall()
                    return Self.jsonResponse(for: request, statusCode: 401, body: #"{"error":"expired"}"#)
                }

                if path.contains("GetStepPlanStatus") {
                    return Self.jsonResponse(
                        for: request,
                        body: #"{"status":1,"subscription":{"name":"Plus","plan_type":1,"status":1}}"#)
                }

                return Self.jsonResponse(for: request, statusCode: 404, body: #"{"error":"unexpected"}"#)
            }

            let settings = ProviderSettingsSnapshot.make(
                stepfun: ProviderSettingsSnapshot.StepFunProviderSettings(cookieSource: .auto))
            let context = self.makeContext(
                settings: settings,
                env: ["STEPFUN_TOKEN": "env-access...env-refresh"])

            _ = try await StepFunWebFetchStrategy().fetch(context)

            #expect(recorder.usageCallCount == 2)
            #expect(recorder.refreshCallCount == 1)
            #expect(CookieHeaderCache.load(provider: .stepfun) == nil)
        }
    }

    @Test
    func `stale cached and env tokens fall back to env login credentials`() async throws {
        CookieHeaderCache.store(provider: .stepfun, cookieHeader: "stale-access...stale-refresh", sourceLabel: "test")
        defer { CookieHeaderCache.clear(provider: .stepfun) }

        try await self.withStubProtocol { recorder in
            StepFunStubURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.isEmpty || path == "/" {
                    return Self.jsonResponse(
                        for: request,
                        body: "{}",
                        headers: ["Set-Cookie": "INGRESSCOOKIE=ingress-cookie; Path=/"])
                }

                if path.contains("RegisterDevice") {
                    return Self.jsonResponse(
                        for: request,
                        body: """
                        {
                            "accessToken": {"raw": "anon-access"},
                            "refreshToken": {"raw": "anon-refresh"}
                        }
                        """)
                }

                if path.contains("SignInByPassword") {
                    return Self.jsonResponse(
                        for: request,
                        body: """
                        {
                            "accessToken": {"raw": "login-access"},
                            "refreshToken": {"raw": "login-refresh"}
                        }
                        """)
                }

                if path.contains("QueryStepPlanRateLimit") {
                    let call = recorder.recordUsageCall()
                    if call == 1 {
                        #expect(request.value(forHTTPHeaderField: "Cookie")?
                            .contains("stale-access...stale-refresh") == true)
                        return Self.jsonResponse(for: request, statusCode: 401, body: #"{"error":"unauthorized"}"#)
                    }
                    if call == 2 {
                        #expect(request.value(forHTTPHeaderField: "Cookie")?
                            .contains("env-access...env-refresh") == true)
                        return Self.jsonResponse(for: request, statusCode: 401, body: #"{"error":"unauthorized"}"#)
                    }

                    #expect(request.value(forHTTPHeaderField: "Cookie")?
                        .contains("login-access...login-refresh") == true)
                    return Self.usageResponse(for: request)
                }

                if path.contains("RefreshToken") {
                    recorder.recordRefreshCall()
                    return Self.jsonResponse(for: request, statusCode: 401, body: #"{"error":"expired"}"#)
                }

                if path.contains("GetStepPlanStatus") {
                    return Self.jsonResponse(
                        for: request,
                        body: #"{"status":1,"subscription":{"name":"Plus","plan_type":1,"status":1}}"#)
                }

                return Self.jsonResponse(for: request, statusCode: 404, body: #"{"error":"unexpected"}"#)
            }

            let settings = ProviderSettingsSnapshot.make(
                stepfun: ProviderSettingsSnapshot.StepFunProviderSettings(cookieSource: .auto))
            let context = self.makeContext(
                settings: settings,
                env: [
                    "STEPFUN_TOKEN": "env-access...env-refresh",
                    "STEPFUN_USERNAME": "user@example.com",
                    "STEPFUN_PASSWORD": "password",
                ])

            _ = try await StepFunWebFetchStrategy().fetch(context)

            #expect(recorder.usageCallCount == 3)
            #expect(recorder.refreshCallCount == 1)
            #expect(CookieHeaderCache.load(provider: .stepfun)?.cookieHeader == "login-access...login-refresh")
        }
    }

    @Test
    func `auto auth uses a logged-in StepFun browser session`() async throws {
        CookieHeaderCache.clear(provider: .stepfun)
        defer { CookieHeaderCache.clear(provider: .stepfun) }

        try await self.withStubProtocol { recorder in
            StepFunStubURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.contains("QueryStepPlanRateLimit") {
                    _ = recorder.recordUsageCall()
                    #expect(request.value(forHTTPHeaderField: "Cookie")?
                        .contains("browser-access...browser-refresh") == true)
                    return Self.usageResponse(for: request)
                }
                if path.contains("GetStepPlanStatus") {
                    return Self.jsonResponse(
                        for: request,
                        body: #"{"status":1,"subscription":{"name":"Plus","plan_type":1,"status":1}}"#)
                }
                return Self.jsonResponse(for: request, statusCode: 404, body: #"{"error":"unexpected"}"#)
            }

            let strategy = StepFunWebFetchStrategy(browserSessionLoader: { _, _ in
                AnySequence([
                    StepFunCookieImporter.SessionInfo(
                        token: "browser-access...browser-refresh",
                        sourceLabel: "Chrome"),
                ])
            })
            let settings = ProviderSettingsSnapshot.make(
                stepfun: ProviderSettingsSnapshot.StepFunProviderSettings(cookieSource: .auto))

            let result = try await strategy.fetch(self.makeContext(settings: settings))

            #expect(result.usage.identity?.loginMethod == "Plus")
            #expect(recorder.usageCallCount == 1)
            #expect(recorder.refreshCallCount == 0)
            #expect(CookieHeaderCache.load(provider: .stepfun)?.cookieHeader == "browser-access...browser-refresh")
        }
    }

    @Test
    func `stale cached token recovers from a logged-in browser session`() async throws {
        CookieHeaderCache.store(provider: .stepfun, cookieHeader: "stale-access...stale-refresh", sourceLabel: "test")
        defer { CookieHeaderCache.clear(provider: .stepfun) }

        try await self.withStubProtocol { recorder in
            StepFunStubURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.contains("QueryStepPlanRateLimit") {
                    let call = recorder.recordUsageCall()
                    if call == 1 {
                        #expect(request.value(forHTTPHeaderField: "Cookie")?
                            .contains("stale-access...stale-refresh") == true)
                        return Self.jsonResponse(for: request, statusCode: 401, body: #"{"error":"unauthorized"}"#)
                    }
                    #expect(request.value(forHTTPHeaderField: "Cookie")?
                        .contains("browser-access...browser-refresh") == true)
                    return Self.usageResponse(for: request)
                }
                if path.contains("RefreshToken") {
                    recorder.recordRefreshCall()
                    return Self.jsonResponse(for: request, statusCode: 401, body: #"{"error":"expired"}"#)
                }
                if path.contains("GetStepPlanStatus") {
                    return Self.jsonResponse(
                        for: request,
                        body: #"{"status":1,"subscription":{"name":"Plus","plan_type":1,"status":1}}"#)
                }
                return Self.jsonResponse(for: request, statusCode: 404, body: #"{"error":"unexpected"}"#)
            }

            let strategy = StepFunWebFetchStrategy(browserSessionLoader: { _, _ in
                AnySequence([
                    StepFunCookieImporter.SessionInfo(
                        token: "browser-access...browser-refresh",
                        sourceLabel: "Chrome"),
                ])
            })
            let settings = ProviderSettingsSnapshot.make(
                stepfun: ProviderSettingsSnapshot.StepFunProviderSettings(cookieSource: .auto))

            let result = try await strategy.fetch(self.makeContext(settings: settings))

            #expect(result.usage.identity?.loginMethod == "Plus")
            #expect(recorder.usageCallCount == 2)
            #expect(recorder.refreshCallCount == 1)
            #expect(CookieHeaderCache.load(provider: .stepfun)?.cookieHeader == "browser-access...browser-refresh")
        }
    }

    @Test
    func `manual token auth does not import browser sessions`() async throws {
        let loaderCalls = LockIsolated(0)
        try await self.withStubProtocol { recorder in
            StepFunStubURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.contains("QueryStepPlanRateLimit") {
                    _ = recorder.recordUsageCall()
                    return Self.jsonResponse(for: request, statusCode: 401, body: #"{"error":"unauthorized"}"#)
                }
                if path.contains("RefreshToken") {
                    recorder.recordRefreshCall()
                    return Self.jsonResponse(for: request, statusCode: 401, body: #"{"error":"expired"}"#)
                }
                return Self.jsonResponse(for: request, statusCode: 404, body: #"{"error":"unexpected"}"#)
            }

            let strategy = StepFunWebFetchStrategy(browserSessionLoader: { _, _ in
                loaderCalls.setValue(loaderCalls.value + 1)
                return AnySequence([])
            })
            let settings = ProviderSettingsSnapshot.make(
                stepfun: ProviderSettingsSnapshot.StepFunProviderSettings(
                    cookieSource: .manual,
                    manualToken: "manual-access...manual-refresh"))

            do {
                _ = try await strategy.fetch(self.makeContext(settings: settings))
                Issue.record("Expected manual token auth failure")
            } catch let StepFunUsageError.apiError(message) {
                #expect(message.contains("Refresh the Oasis-Token"))
            }

            #expect(loaderCalls.value == 0)
        }
    }

    @Test
    func `password login failure falls back to a browser session`() async throws {
        CookieHeaderCache.clear(provider: .stepfun)
        defer { CookieHeaderCache.clear(provider: .stepfun) }

        try await self.withStubProtocol { recorder in
            StepFunStubURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.isEmpty || path == "/" {
                    return Self.jsonResponse(
                        for: request,
                        body: "{}",
                        headers: ["Set-Cookie": "INGRESSCOOKIE=ingress-cookie; Path=/"])
                }
                if path.contains("RegisterDevice") {
                    return Self.jsonResponse(
                        for: request,
                        body: #"{"accessToken":{"raw":"anon"},"refreshToken":{"raw":"anon-refresh"}}"#)
                }
                if path.contains("SignInByPassword") {
                    return Self.jsonResponse(for: request, statusCode: 401, body: #"{"error":"bad password"}"#)
                }
                if path.contains("QueryStepPlanRateLimit") {
                    _ = recorder.recordUsageCall()
                    #expect(request.value(forHTTPHeaderField: "Cookie")?
                        .contains("browser-access...browser-refresh") == true)
                    return Self.usageResponse(for: request)
                }
                if path.contains("GetStepPlanStatus") {
                    return Self.jsonResponse(
                        for: request,
                        body: #"{"status":1,"subscription":{"name":"Plus","plan_type":1,"status":1}}"#)
                }
                return Self.jsonResponse(for: request, statusCode: 404, body: #"{"error":"unexpected"}"#)
            }

            let strategy = StepFunWebFetchStrategy(browserSessionLoader: { _, _ in
                AnySequence([
                    StepFunCookieImporter.SessionInfo(
                        token: "browser-access...browser-refresh",
                        sourceLabel: "Chrome"),
                ])
            })
            let settings = ProviderSettingsSnapshot.make(
                stepfun: ProviderSettingsSnapshot.StepFunProviderSettings(
                    cookieSource: .auto,
                    username: "user@example.com",
                    password: "bad-password"))

            let result = try await strategy.fetch(self.makeContext(settings: settings))

            #expect(result.usage.identity?.loginMethod == "Plus")
            #expect(recorder.usageCallCount == 1)
            #expect(recorder.refreshCallCount == 0)
            #expect(CookieHeaderCache.load(provider: .stepfun)?.cookieHeader == "browser-access...browser-refresh")
        }
    }

    @Test
    func `browser session refreshes an expired access token before rejection`() async throws {
        CookieHeaderCache.clear(provider: .stepfun)
        defer { CookieHeaderCache.clear(provider: .stepfun) }

        try await self.withStubProtocol { recorder in
            StepFunStubURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.contains("QueryStepPlanRateLimit") {
                    let call = recorder.recordUsageCall()
                    if call == 1 {
                        #expect(request.value(forHTTPHeaderField: "Cookie")?
                            .contains("old-access...old-refresh") == true)
                        return Self.jsonResponse(for: request, statusCode: 401, body: #"{"error":"unauthorized"}"#)
                    }
                    #expect(request.value(forHTTPHeaderField: "Cookie")?
                        .contains("new-access...new-refresh") == true)
                    return Self.usageResponse(for: request)
                }
                if path.contains("RefreshToken") {
                    recorder.recordRefreshCall()
                    #expect(request.value(forHTTPHeaderField: "Oasis-Token") == "old-access...old-refresh")
                    return Self.jsonResponse(
                        for: request,
                        body: #"{"accessToken":{"raw":"new-access"},"refreshToken":{"raw":"new-refresh"}}"#)
                }
                if path.contains("GetStepPlanStatus") {
                    return Self.jsonResponse(
                        for: request,
                        body: #"{"status":1,"subscription":{"name":"Plus","plan_type":1,"status":1}}"#)
                }
                return Self.jsonResponse(for: request, statusCode: 404, body: #"{"error":"unexpected"}"#)
            }

            let strategy = StepFunWebFetchStrategy(browserSessionLoader: { _, _ in
                AnySequence([
                    StepFunCookieImporter.SessionInfo(
                        token: "old-access...old-refresh",
                        sourceLabel: "Chrome"),
                ])
            })
            let settings = ProviderSettingsSnapshot.make(
                stepfun: ProviderSettingsSnapshot.StepFunProviderSettings(cookieSource: .auto))

            let result = try await strategy.fetch(self.makeContext(settings: settings))

            #expect(result.usage.identity?.loginMethod == "Plus")
            #expect(recorder.usageCallCount == 2)
            #expect(recorder.refreshCallCount == 1)
            #expect(CookieHeaderCache.load(provider: .stepfun)?.cookieHeader == "new-access...new-refresh")
        }
    }

    @Test
    func `invalid browser sessions return browser sign-in guidance`() async throws {
        CookieHeaderCache.clear(provider: .stepfun)
        defer { CookieHeaderCache.clear(provider: .stepfun) }

        try await self.withStubProtocol { recorder in
            StepFunStubURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.contains("QueryStepPlanRateLimit") {
                    _ = recorder.recordUsageCall()
                    return Self.jsonResponse(for: request, statusCode: 401, body: #"{"error":"unauthorized"}"#)
                }
                if path.contains("RefreshToken") {
                    recorder.recordRefreshCall()
                    return Self.jsonResponse(for: request, statusCode: 401, body: #"{"error":"expired"}"#)
                }
                return Self.jsonResponse(for: request, statusCode: 404, body: #"{"error":"unexpected"}"#)
            }

            let strategy = StepFunWebFetchStrategy(browserSessionLoader: { _, _ in
                AnySequence([
                    StepFunCookieImporter.SessionInfo(token: "bad-one", sourceLabel: "Chrome"),
                    StepFunCookieImporter.SessionInfo(token: "bad-two", sourceLabel: "Safari"),
                ])
            })
            let settings = ProviderSettingsSnapshot.make(
                stepfun: ProviderSettingsSnapshot.StepFunProviderSettings(cookieSource: .auto))

            do {
                _ = try await strategy.fetch(self.makeContext(settings: settings))
                Issue.record("Expected browser sign-in guidance after invalid browser sessions")
            } catch StepFunUsageError.browserSessionRequired {
                #expect(recorder.usageCallCount == 2)
                #expect(recorder.refreshCallCount == 2)
                #expect(StepFunUsageError.browserSessionRequired.errorDescription?
                    .contains("Open StepFun Platform") == true)
            }
        }
    }

    @Test
    func `missing browser session returns browser sign-in guidance in auto mode`() async throws {
        CookieHeaderCache.clear(provider: .stepfun)
        defer { CookieHeaderCache.clear(provider: .stepfun) }

        try await self.withStubProtocol { recorder in
            StepFunStubURLProtocol.handler = { request in
                Self.jsonResponse(for: request, statusCode: 500, body: #"{"error":"unexpected"}"#)
            }
            let strategy = StepFunWebFetchStrategy(browserSessionLoader: { _, _ in AnySequence([]) })
            let settings = ProviderSettingsSnapshot.make(
                stepfun: ProviderSettingsSnapshot.StepFunProviderSettings(cookieSource: .auto))

            do {
                _ = try await strategy.fetch(self.makeContext(settings: settings))
                Issue.record("Expected browser sign-in guidance")
            } catch StepFunUsageError.browserSessionRequired {
                #expect(recorder.usageCallCount == 0)
                #expect(recorder.refreshCallCount == 0)
            }
        }
    }

    @Test
    func `off auth does not import browser sessions`() async throws {
        let loaderCalls = LockIsolated(0)
        try await self.withStubProtocol { _ in
            StepFunStubURLProtocol.handler = { request in
                Self.jsonResponse(for: request, statusCode: 500, body: #"{"error":"unexpected"}"#)
            }
            let strategy = StepFunWebFetchStrategy(browserSessionLoader: { _, _ in
                loaderCalls.setValue(loaderCalls.value + 1)
                return AnySequence([])
            })
            let settings = ProviderSettingsSnapshot.make(
                stepfun: ProviderSettingsSnapshot.StepFunProviderSettings(cookieSource: .off))

            do {
                _ = try await strategy.fetch(self.makeContext(settings: settings))
                Issue.record("Expected missing credentials while auth is off")
            } catch StepFunUsageError.missingCredentials {
                #expect(loaderCalls.value == 0)
            }
        }
    }

    @Test
    func `password login matches web ID to registered device`() async throws {
        let registeredDeviceID = "registered-device"
        let registeredJWT = try Self.jwt(deviceID: registeredDeviceID)
        let anonymousPair = "anon-access...\(registeredJWT)"

        try await self.withStubProtocol { _ in
            StepFunStubURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.isEmpty || path == "/" {
                    return Self.jsonResponse(
                        for: request,
                        body: "{}",
                        headers: ["Set-Cookie": "INGRESSCOOKIE=ingress-cookie; Path=/"])
                }

                if path.contains("RegisterDevice") {
                    return Self.jsonResponse(
                        for: request,
                        body: """
                        {
                            "accessToken": {"raw": "anon-access"},
                            "refreshToken": {"raw": "\(registeredJWT)"}
                        }
                        """)
                }

                if path.contains("SignInByPassword") {
                    #expect(request.value(forHTTPHeaderField: "oasis-webid") == registeredDeviceID)
                    #expect(request.value(forHTTPHeaderField: "Cookie") ==
                        "Oasis-Token=\(anonymousPair); " +
                        "Oasis-Webid=\(registeredDeviceID); " +
                        "INGRESSCOOKIE=ingress-cookie")
                    return Self.jsonResponse(
                        for: request,
                        body: """
                        {
                            "accessToken": {"raw": "login-access"},
                            "refreshToken": {"raw": "login-refresh"}
                        }
                        """)
                }

                return Self.jsonResponse(for: request, statusCode: 404, body: #"{"error":"unexpected"}"#)
            }

            let authenticatedPair = try await StepFunUsageFetcher.login(
                username: "user@example.com",
                password: "pw")
            #expect(authenticatedPair == "login-access...login-refresh")
        }
    }

    @Test
    func `post refresh non auth usage failure is not rewritten as auth guidance`() async throws {
        try await self.withStubProtocol { recorder in
            StepFunStubURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.contains("QueryStepPlanRateLimit") {
                    let call = recorder.recordUsageCall()
                    if call == 1 {
                        return Self.jsonResponse(for: request, statusCode: 401, body: #"{"error":"unauthorized"}"#)
                    }
                    return Self.jsonResponse(for: request, statusCode: 500, body: #"{"error":"temporary"}"#)
                }

                if path.contains("RefreshToken") {
                    recorder.recordRefreshCall()
                    return Self.jsonResponse(
                        for: request,
                        body: """
                        {
                            "accessToken": {"raw": "new-access"},
                            "refreshToken": {"raw": "new-refresh"}
                        }
                        """)
                }

                return Self.jsonResponse(for: request, statusCode: 404, body: #"{"error":"unexpected"}"#)
            }

            let settings = ProviderSettingsSnapshot.make(
                stepfun: ProviderSettingsSnapshot.StepFunProviderSettings(
                    cookieSource: .manual,
                    manualToken: "old-access...old-refresh"))
            let context = self.makeContext(settings: settings)

            do {
                _ = try await StepFunWebFetchStrategy().fetch(context)
                Issue.record("Expected post-refresh usage failure")
            } catch let StepFunUsageError.apiError(message) {
                #expect(message == "HTTP 500")
            } catch {
                Issue.record("Expected StepFunUsageError.apiError, got \(error)")
            }

            #expect(recorder.usageCallCount == 2)
            #expect(recorder.refreshCallCount == 1)
        }
    }

    @Test
    func `manual token refresh failure does not fall back to ambient env credentials`() async throws {
        try await self.withStubProtocol { recorder in
            StepFunStubURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.contains("QueryStepPlanRateLimit") {
                    _ = recorder.recordUsageCall()
                    return Self.jsonResponse(for: request, statusCode: 401, body: #"{"error":"unauthorized"}"#)
                }

                if path.contains("RefreshToken") {
                    recorder.recordRefreshCall()
                    return Self.jsonResponse(for: request, statusCode: 401, body: #"{"error":"expired"}"#)
                }

                Issue.record("Manual token recovery should not call login endpoint: \(path)")
                return Self.jsonResponse(for: request, statusCode: 404, body: #"{"error":"unexpected"}"#)
            }

            let settings = ProviderSettingsSnapshot.make(
                stepfun: ProviderSettingsSnapshot.StepFunProviderSettings(
                    cookieSource: .manual,
                    manualToken: "old-access...old-refresh"))
            let context = self.makeContext(
                settings: settings,
                env: [
                    "STEPFUN_USERNAME": "someone@example.com",
                    "STEPFUN_PASSWORD": "secret",
                ])

            do {
                _ = try await StepFunWebFetchStrategy().fetch(context)
                Issue.record("Expected manual token auth failure")
            } catch let StepFunUsageError.apiError(message) {
                #expect(message.contains("Refresh the Oasis-Token"))
            } catch {
                Issue.record("Expected StepFunUsageError.apiError, got \(error)")
            }

            #expect(recorder.usageCallCount == 1)
            #expect(recorder.refreshCallCount == 1)
        }
    }

    @Test
    func `non auth token wording does not trigger refresh recovery`() async throws {
        try await self.withStubProtocol { recorder in
            StepFunStubURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.contains("QueryStepPlanRateLimit") {
                    _ = recorder.recordUsageCall()
                    return Self.jsonResponse(
                        for: request,
                        body: #"{"status":0,"message":"token plan status temporarily unavailable"}"#)
                }

                Issue.record("Non-auth usage error should not call recovery endpoint: \(path)")
                return Self.jsonResponse(for: request, statusCode: 404, body: #"{"error":"unexpected"}"#)
            }

            let settings = ProviderSettingsSnapshot.make(
                stepfun: ProviderSettingsSnapshot.StepFunProviderSettings(
                    cookieSource: .manual,
                    manualToken: "old-access...old-refresh"))
            let context = self.makeContext(settings: settings)

            do {
                _ = try await StepFunWebFetchStrategy().fetch(context)
                Issue.record("Expected provider API error")
            } catch let StepFunUsageError.apiError(message) {
                #expect(message == "token plan status temporarily unavailable")
            } catch {
                Issue.record("Expected StepFunUsageError.apiError, got \(error)")
            }

            #expect(recorder.usageCallCount == 1)
            #expect(recorder.refreshCallCount == 0)
        }
    }

    private func makeContext(
        settings: ProviderSettingsSnapshot?,
        env: [String: String] = [:],
        selectedTokenAccountID: UUID? = nil,
        tokenUpdater: ProviderFetchContext.TokenAccountTokenUpdater? = nil,
        manualTokenUpdater: ProviderFetchContext.ProviderManualTokenUpdater? = nil) -> ProviderFetchContext
    {
        ProviderFetchContext(
            runtime: .app,
            sourceMode: .auto,
            includeCredits: false,
            webTimeout: 1,
            webDebugDumpHTML: false,
            verbose: false,
            env: env,
            settings: settings,
            fetcher: UsageFetcher(environment: [:]),
            claudeFetcher: StubClaudeFetcher(),
            browserDetection: BrowserDetection(cacheTTL: 0),
            selectedTokenAccountID: selectedTokenAccountID,
            tokenAccountTokenUpdater: tokenUpdater,
            providerManualTokenUpdater: manualTokenUpdater)
    }

    private func withStubProtocol(
        _ body: (StepFunRequestRecorder) async throws -> Void) async throws
    {
        let recorder = StepFunRequestRecorder()
        let registered = URLProtocol.registerClass(StepFunStubURLProtocol.self)
        defer {
            if registered {
                URLProtocol.unregisterClass(StepFunStubURLProtocol.self)
            }
            StepFunStubURLProtocol.handler = nil
        }
        try await body(recorder)
    }

    private static func usageResponse(for request: URLRequest) -> (HTTPURLResponse, Data) {
        self.jsonResponse(
            for: request,
            body: """
            {
                "status": 1,
                "five_hour_usage_left_rate": 0.8,
                "weekly_usage_left_rate": 0.6,
                "five_hour_usage_reset_time": "1777528800",
                "weekly_usage_reset_time": "1777899600"
            }
            """)
    }

    private static func jwt(deviceID: String) throws -> String {
        let payload = try JSONSerialization.data(withJSONObject: ["device_id": deviceID])
        let encodedPayload = payload.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "header.\(encodedPayload).signature"
    }

    private static func jsonResponse(
        for request: URLRequest,
        statusCode: Int = 200,
        body: String,
        headers: [String: String] = ["Content-Type": "application/json"]) -> (HTTPURLResponse, Data)
    {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: headers)!
        return (response, Data(body.utf8))
    }
}

extension StepFunTokenRefreshTests {
    @Test
    func `browser recovery deduplicates tokens and tries the next session after an auth failure`() async throws {
        CookieHeaderCache.clear(provider: .stepfun)
        defer { CookieHeaderCache.clear(provider: .stepfun) }

        try await self.withStubProtocol { recorder in
            StepFunStubURLProtocol.handler = { request in
                let path = request.url?.path ?? ""
                if path.contains("QueryStepPlanRateLimit") {
                    let call = recorder.recordUsageCall()
                    if call == 1 {
                        #expect(request.value(forHTTPHeaderField: "Cookie")?.contains("stale-browser") == true)
                        return Self.jsonResponse(for: request, statusCode: 401, body: #"{"error":"unauthorized"}"#)
                    }
                    #expect(request.value(forHTTPHeaderField: "Cookie")?.contains("valid-browser") == true)
                    return Self.usageResponse(for: request)
                }
                if path.contains("RefreshToken") {
                    recorder.recordRefreshCall()
                    #expect(request.value(forHTTPHeaderField: "Oasis-Token") == "stale-browser")
                    return Self.jsonResponse(for: request, statusCode: 401, body: #"{"error":"expired"}"#)
                }
                if path.contains("GetStepPlanStatus") {
                    return Self.jsonResponse(
                        for: request,
                        body: #"{"status":1,"subscription":{"name":"Plus","plan_type":1,"status":1}}"#)
                }
                return Self.jsonResponse(for: request, statusCode: 404, body: #"{"error":"unexpected"}"#)
            }

            let strategy = StepFunWebFetchStrategy(browserSessionLoader: { _, _ in
                AnySequence([
                    StepFunCookieImporter.SessionInfo(token: "stale-browser", sourceLabel: "Chrome"),
                    StepFunCookieImporter.SessionInfo(token: "stale-browser", sourceLabel: "Chrome"),
                    StepFunCookieImporter.SessionInfo(token: "valid-browser", sourceLabel: "Safari"),
                ])
            })
            let settings = ProviderSettingsSnapshot.make(
                stepfun: ProviderSettingsSnapshot.StepFunProviderSettings(cookieSource: .auto))

            _ = try await strategy.fetch(self.makeContext(settings: settings))

            #expect(recorder.usageCallCount == 2)
            #expect(recorder.refreshCallCount == 1)
            #expect(CookieHeaderCache.load(provider: .stepfun)?.cookieHeader == "valid-browser")
        }
    }

    @Test
    func `international browser recovery uses international endpoints and cache scope`() async throws {
        CookieHeaderCache.clear(provider: .stepfun)
        CookieHeaderCache.clear(provider: .stepfun, scope: StepFunRegion.international.cookieCacheScope)
        defer {
            CookieHeaderCache.clear(provider: .stepfun)
            CookieHeaderCache.clear(provider: .stepfun, scope: StepFunRegion.international.cookieCacheScope)
        }

        try await self.withStubProtocol { recorder in
            StepFunStubURLProtocol.handler = { request in
                #expect(request.url?.host == "platform.stepfun.ai")
                let path = request.url?.path ?? ""
                if path.contains("QueryStepPlanRateLimit") {
                    _ = recorder.recordUsageCall()
                    return Self.usageResponse(for: request)
                }
                if path.contains("GetStepPlanStatus") {
                    return Self.jsonResponse(
                        for: request,
                        body: #"{"status":1,"subscription":{"name":"Plus","plan_type":1,"status":1}}"#)
                }
                return Self.jsonResponse(for: request, statusCode: 404, body: #"{"error":"unexpected"}"#)
            }

            let loadedRegion = LockIsolated<StepFunRegion?>(nil)
            let strategy = StepFunWebFetchStrategy(browserSessionLoader: { _, region in
                loadedRegion.setValue(region)
                return AnySequence([
                    StepFunCookieImporter.SessionInfo(token: "international-token", sourceLabel: "Chrome"),
                ])
            })
            let settings = ProviderSettingsSnapshot.make(
                stepfun: ProviderSettingsSnapshot.StepFunProviderSettings(
                    cookieSource: .auto,
                    region: .international))

            _ = try await strategy.fetch(self.makeContext(settings: settings))

            #expect(loadedRegion.value == .international)
            #expect(CookieHeaderCache.load(
                provider: .stepfun,
                scope: StepFunRegion.international.cookieCacheScope)?.cookieHeader == "international-token")
            #expect(CookieHeaderCache.load(provider: .stepfun) == nil)
        }
    }
}

private actor StepFunTokenUpdateRecorder {
    private var token: String?

    func record(_ token: String) {
        self.token = token
    }

    func recordedToken() -> String? {
        self.token
    }
}

private final class StepFunRequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var usageCalls = 0
    private var refreshCalls = 0

    var usageCallCount: Int {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.usageCalls
    }

    var refreshCallCount: Int {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.refreshCalls
    }

    func recordUsageCall() -> Int {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.usageCalls += 1
        return self.usageCalls
    }

    func recordRefreshCall() {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.refreshCalls += 1
    }
}

private final class StepFunStubURLProtocol: URLProtocol {
    private static let _handlerBox = LockIsolated<(@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?>(nil)
    static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))? {
        get { Self._handlerBox.value }
        set { Self._handlerBox.setValue(newValue) }
    }

    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "platform.stepfun.com" || request.url?.host == "platform.stepfun.ai"
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.handler else {
            self.client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        do {
            let (response, data) = try handler(self.request)
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: data)
            self.client?.urlProtocolDidFinishLoading(self)
        } catch {
            self.client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
