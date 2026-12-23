import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@Suite(CostUsageClaudeCacheFixtures())
struct ClaudeExclusiveCostTests {
    @Test
    func `all copies determine one exclusive bucket without changing the combined report`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 9, day: 20)
        let profiles = ["first", "second", "ambient"].map { env.root.appendingPathComponent($0) }
        let roots = profiles.map { $0.appendingPathComponent("projects") }
        let unique = self.row(env, day, id: "unique", tokens: 100)
        // A leading space makes each canonical key check observable through the trim counter.
        let copied = self.row(env, day, id: " copied", tokens: 200)
        let mixed = self.row(env, day, id: "mixed", tokens: 300)
        let anonymous = self.row(env, day, id: nil, tokens: 400)
        try self.write(env, root: roots[0], rows: [unique, copied, mixed, anonymous])
        try self.write(env, root: roots[1], rows: [copied])
        try self.write(env, root: roots[2], rows: [mixed, anonymous, self.row(env, day, id: "unowned", tokens: 500)])
        try env.jsonl([unique]).write(
            to: roots[0].appendingPathComponent("duplicate.jsonl"),
            atomically: true,
            encoding: .utf8)
        let range = CostUsageScanner.CostUsageDayRange(since: day, until: day)
        var options = CostUsageScanner.Options(claudeProjectsRoots: roots, cacheRoot: env.cacheRoot)
        let baseline = try CostUsageScanner.loadDailyReportCancellable(
            provider: .claude, since: day, until: day, now: day, options: options, checkCancellation: nil)
        options.claudeCostDeclarations = [
            .init(accountKey: "first", configDirectories: [profiles[0].path]),
            .init(accountKey: "second", configDirectories: [profiles[1].path]),
        ]
        let work = CostUsageScanner.ClaudeScanWorkRecorder()
        let split = try CostUsageScanner.withClaudeScanWorkRecorderForTesting(work) {
            try CostUsageScanner.loadClaudeReportProjectionsCancellable(
                since: day, until: day, now: day, options: options, reportContext: nil, checkCancellation: nil)
        }
        #expect(work.snapshot().transcriptParses == 0)
        #expect(work.snapshot().groupedRowCopies == 0)
        #expect(work.snapshot().identifierTrims == 4) // Each copy is hashed once and compared once.
        #expect(split.daily.summary == baseline.summary)
        #expect(split.daily.hourly == baseline.hourly)
        #expect(split.daily.quotaSlices == baseline.quotaSlices)
        let entry = try #require(split.daily.data.first)
        let buckets = try #require(entry.claudeAccountCosts)
        #expect(buckets["first"]?.totalTokens == 110)
        #expect(buckets["second"]?.totalTokens == 0)
        #expect(buckets[ClaudeCostDeclaration.shared]?.totalTokens == 520)
        #expect(buckets[ClaudeCostDeclaration.unassigned]?.totalTokens == 1330)
        #expect(buckets.values.compactMap(\.totalTokens).reduce(0, +) == entry.totalTokens)
        #expect(buckets.values.compactMap(\.requestCount).reduce(0, +) == 6)
        #expect(try abs(buckets.values.compactMap(\.costUSD).reduce(0, +) - #require(entry.costUSD)) < 1e-9)
        #expect(range.sinceKey == entry.date)
        var cleared = entry
        cleared.claudeAccountCosts = nil
        #expect(cleared == baseline.data.first)

        options.claudeCostDeclarations = [.init(accountKey: "second", configDirectories: [profiles[0].path])]
        let reassigned = try CostUsageScanner.withClaudeScanWorkRecorderForTesting(work) {
            try CostUsageScanner.loadDailyReportCancellable(
                provider: .claude, since: day, until: day, now: day, options: options, checkCancellation: nil)
        }
        #expect(reassigned.data.first?.claudeAccountCosts?["second"]?.totalTokens == 110)
        #expect(work.snapshot().transcriptParses == 0)
    }

    @Test
    func `overlaps and symlink conflicts are shared while external declarations do not expand scanning`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 9, day: 20)
        let profile = env.root.appendingPathComponent("first")
        let projects = profile.appendingPathComponent("projects")
        try self.write(env, root: projects, rows: [self.row(env, day, id: "owned", tokens: 100)])
        let alias = env.root.appendingPathComponent("alias")
        try FileManager.default.createDirectory(at: alias, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: alias.appendingPathComponent("projects"),
            withDestinationURL: projects)
        let first = ClaudeCostDeclaration(accountKey: "first", configDirectories: [profile.path])
        let second = ClaudeCostDeclaration(accountKey: "second", configDirectories: [alias.path])
        #expect(!ClaudeCostDeclaration.accepts([first, second], scannedRoots: [projects]))
        let external = env.root.appendingPathComponent("external")
        try self.write(env, root: external.appendingPathComponent("projects"), rows: [
            self.row(env, day, id: "external", tokens: 999),
        ])
        let outside = ClaudeCostDeclaration(accountKey: "outside", configDirectories: [external.path])
        #expect(!ClaudeCostDeclaration.accepts([outside], scannedRoots: [projects]))
        #expect(ClaudeCostDeclaration.accepts([first], scannedRoots: [projects]))
        var options = CostUsageScanner.Options(claudeProjectsRoots: [projects], cacheRoot: env.cacheRoot)
        options.claudeCostDeclarations = [first, second, outside]
        let report = try CostUsageScanner.loadDailyReportCancellable(
            provider: .claude, since: day, until: day, now: day, options: options, checkCancellation: nil)
        #expect(report.summary?.totalTokens == 110)
        #expect(report.data.first?.claudeAccountCosts?[ClaudeCostDeclaration.shared]?.totalTokens == 110)
        #expect(report.data.first?.claudeAccountCosts?["outside"] == nil)
        #expect(report.data.first?.claudeAccountCosts?["first"]?.totalTokens == 0)
    }

    @Test
    func `nested claims are rejected and row-less caches never fabricate an account split`() {
        let parent = URL(fileURLWithPath: "/synthetic/profile/projects")
        let declarations = [
            ClaudeCostDeclaration(accountKey: "first", configDirectories: ["/synthetic/profile"]),
            ClaudeCostDeclaration(accountKey: "second", configDirectories: ["/synthetic/profile/projects/nested"]),
        ]
        #expect(!ClaudeCostDeclaration.accepts(declarations, scannedRoots: [parent]))
        let entry = CostUsageDailyReport.Entry(
            date: "2026-09-20",
            inputTokens: 100,
            outputTokens: 0,
            totalTokens: 100,
            costUSD: 1,
            modelsUsed: nil,
            modelBreakdowns: nil)
        var cache = CostUsageCache()
        cache.files["/synthetic/profile/projects/legacy.jsonl"] = .init(mtimeUnixMs: 1, size: 1, days: [:])
        let now = Date()
        let result = CostUsageScanner.claudeAccountReport(
            cache: cache,
            rows: CostUsageScanner.reconciledClaudeRows(
                cache: cache, declarations: declarations, scannedRoots: [parent]),
            daily: .init(data: [entry], summary: nil),
            range: .init(since: now, until: now),
            pricingResolver: .init(catalog: .init(providers: [:])))
        #expect(result.data == [entry])
        #expect(result.data.first?.claudeAccountCosts == nil)
    }

    @Test
    func `unpriced models and merged Pi usage preserve the exclusive partition`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 9, day: 20)
        let profile = env.root.appendingPathComponent("first")
        let root = profile.appendingPathComponent("projects")
        var unknown = self.row(env, day, id: "unknown", tokens: 200)
        var message = try #require(unknown["message"] as? [String: Any])
        message["model"] = "example-unpriced"
        unknown["message"] = message
        try self.write(env, root: root, rows: [
            self.row(env, day, id: " known", tokens: 100), unknown, self.row(env, day, id: nil, tokens: 40),
        ])
        var options = CostUsageScanner.Options(claudeProjectsRoots: [root], cacheRoot: env.cacheRoot)
        options.claudeCostDeclarations = [.init(accountKey: "first", configDirectories: [profile.path])]
        let work = CostUsageScanner.ClaudeScanWorkRecorder()
        let report = try CostUsageScanner.withClaudeScanWorkRecorderForTesting(work) {
            try CostUsageScanner.loadDailyReportCancellable(
                provider: .claude, since: day, until: day, now: day, options: options, checkCancellation: nil)
        }
        #expect(work.snapshot().identifierTrims == 2) // Parse and reconcile once each.
        #expect(report.data.first?.claudeAccountCosts?[ClaudeCostDeclaration.unassigned]?.totalTokens == 50)
        let pi = try CostUsageDailyReport.Entry(
            date: #require(report.data.first?.date),
            inputTokens: 20,
            outputTokens: 10,
            totalTokens: 30,
            requestCount: 1,
            costUSD: 0.25,
            modelsUsed: nil,
            modelBreakdowns: nil)
        let merged = report.merged(with: .init(data: [pi], summary: nil))
        let entry = try #require(merged.data.first)
        let buckets = try #require(entry.claudeAccountCosts)
        #expect(buckets["first"]?.totalTokens == 320)
        #expect(buckets["first"]?.modelBreakdowns?.first { $0.modelName == "example-unpriced" }?.costUSD == nil)
        #expect(buckets[ClaudeCostDeclaration.unassigned]?.totalTokens == 80)
        #expect(buckets.values.compactMap(\.totalTokens).reduce(0, +) == entry.totalTokens)
        #expect(try abs(buckets.values.compactMap(\.costUSD).reduce(0, +) - #require(entry.costUSD)) < 1e-9)
        let roundTrip = try JSONDecoder().decode(CostUsageDailyReport.self, from: JSONEncoder().encode(merged))
        #expect(roundTrip.data == merged.data)
    }

    @Test
    func `declarations follow normalized account identity and round trip without slot numbers`() throws {
        func key(number: Int, email: String, organization: String) throws -> String {
            let row = ClaudeSwapAccountRow(
                number: number,
                email: email,
                organizationUuid: organization,
                isActive: false,
                usageStatus: .unavailable,
                fiveHour: nil,
                sevenDay: nil)
            return try #require(ClaudeSwapAccountProjection.accountSnapshots(
                from: .init(activeAccountNumber: nil, accounts: [row]), now: Date()).first?.historyAccountKey)
        }
        let first = try key(number: 1, email: " FIRST@example.com ", organization: " Org-A ")
        #expect(try first == key(number: 9, email: "first@EXAMPLE.com", organization: "org-a"))
        #expect(try first != key(number: 1, email: "first@example.com", organization: "org-b"))
        var config = ProviderConfig(id: .claude)
        config.claudeSwapCostDeclarations = [.init(accountKey: first, configDirectories: ["/synthetic/profile"])]
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(ProviderConfig.self, from: data)
        #expect(decoded.claudeSwapCostDeclarations == config.claudeSwapCostDeclarations)
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(!text.contains("example.com"))
        let transfer = try JSONEncoder().encode(ProviderIntentPayload(config: config))
        let transferred = try #require(String(data: transfer, encoding: .utf8))
        #expect(!transferred.contains("claudeSwapCostDeclarations"))
        #expect(!transferred.contains("/synthetic/profile"))
    }

    private func row(_ env: CostUsageTestEnvironment, _ day: Date, id: String?, tokens: Int) -> [String: Any] {
        var message: [String: Any] = [
            "model": "claude-sonnet-4-5-20250929", "usage": ["input_tokens": tokens, "output_tokens": 10],
        ]
        message["id"] = id
        var row: [String: Any] = ["type": "assistant", "timestamp": env.isoString(for: day), "message": message]
        row["requestId"] = id.map { "request-" + $0 }
        return row
    }

    private func write(_ env: CostUsageTestEnvironment, root: URL, rows: [[String: Any]]) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try env.jsonl(rows).write(to: root.appendingPathComponent("session.jsonl"), atomically: true, encoding: .utf8)
    }
}

extension ClaudeExclusiveCostTests {
    @Test @MainActor
    func `settings reject overlapping and external declarations and cards use only their exclusive estimate`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let profiles = ["1-first", "2-second"].map {
            env.root.appendingPathComponent(".claude-swap-backup/sessions/" + $0)
        }
        for profile in profiles {
            try FileManager.default.createDirectory(
                at: profile.appendingPathComponent("projects"), withIntermediateDirectories: true)
        }
        let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(
            suite: "ClaudeExclusiveCostTests-settings", environmentBase: ["HOME": env.root.path])
        fixture.settings.claudeSwapEnabled = true
        fixture.settings.costUsageEnabled = true
        let accounts = ClaudeSwapAccountProjection.accountSnapshots(from: .init(activeAccountNumber: 1, accounts: [
            .init(
                number: 1,
                email: "first@example.com",
                organizationUuid: "first-org",
                isActive: true,
                usageStatus: .ok,
                fiveHour: .init(usedPercent: 25, resetsAt: nil),
                sevenDay: nil),
            .init(
                number: 2,
                email: "second@example.com",
                organizationUuid: "second-org",
                isActive: false,
                usageStatus: .ok,
                fiveHour: .init(usedPercent: 50, resetsAt: nil),
                sevenDay: nil),
        ]), now: Date())
        fixture.store.claudeSwapAccountSnapshots = accounts
        let context = fixture.settingsContext(provider: .claude)
        let implementation = ClaudeProviderImplementation()
        let descriptors = implementation.settingsDirectoryLists(context: context)
        let firstKey = try #require(accounts.first?.historyAccountKey)
        let secondKey = try #require(accounts.last?.historyAccountKey)
        let first = try #require(descriptors.first { $0.id == "claude-cost-" + firstKey })
        let second = try #require(descriptors.first { $0.id == "claude-cost-" + secondKey })
        first.binding.wrappedValue = [profiles[0].path]
        #expect(first.binding.wrappedValue == [profiles[0].path])
        #expect(second.validationError?([profiles[0].path]) != nil)
        second.binding.wrappedValue = [profiles[0].path]
        #expect(second.binding.wrappedValue.isEmpty)
        #expect(second.validationError?([env.root.appendingPathComponent("external").path]) != nil)
        second.binding.wrappedValue = [profiles[1].path]
        #expect(second.binding.wrappedValue == [profiles[1].path])

        let day = CostUsageScanner.CostUsageDayRange.dayKey(from: Date())
        var combined = CostUsageDailyReport.Entry(
            date: day,
            inputTokens: 300,
            outputTokens: 0,
            totalTokens: 300,
            costUSD: 3,
            modelsUsed: nil,
            modelBreakdowns: nil)
        combined.claudeAccountCosts = [firstKey: .init(
            date: day,
            inputTokens: 100,
            outputTokens: 0,
            totalTokens: 100,
            costUSD: 1,
            modelsUsed: nil,
            modelBreakdowns: nil)]
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: 300,
            sessionCostUSD: 3,
            last30DaysTokens: 300,
            last30DaysCostUSD: 3,
            historyLabel: "Month to date",
            daily: [combined],
            updatedAt: Date())
        fixture.store._setTokenSnapshotForTesting(snapshot, provider: .claude)
        let account = try #require(accounts.first)
        let input = fixture.store.menuCardInput(
            for: .claude,
            context: ClaudeSwapAccountMenuDisplay.cardContext(
                for: account, planLabel: nil, adapterError: nil, switchError: nil))
        #expect(input.tokenSnapshot?.last30DaysCostUSD == 1)
        #expect(input.tokenSnapshot?.historyLabel == "Month to date")
        let other = try #require(accounts.last)
        let otherInput = fixture.store.menuCardInput(
            for: .claude,
            context: ClaudeSwapAccountMenuDisplay.cardContext(
                for: other, planLabel: nil, adapterError: nil, switchError: nil))
        #expect(otherInput.tokenSnapshot == nil)
        #expect(fixture.store.tokenSnapshot(for: .claude)?.last30DaysCostUSD == 3)
    }

    @Test
    func `Pi-only usage stays unassigned and never becomes a zero or missing combined total`() async throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 9, day: 20)
        var options = CostUsageScanner.Options(claudeProjectsRoots: [env.claudeProjectsRoot], cacheRoot: env.cacheRoot)
        // The fixture config directory is the existing parent of its projects root, through an explicit symlink.
        let profile = env.root.appendingPathComponent("profile")
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: profile.appendingPathComponent("projects"), withDestinationURL: env.claudeProjectsRoot)
        options.claudeCostDeclarations = [.init(accountKey: "first", configDirectories: [profile.path])]
        _ = try env.writePiSessionFile(relativePath: "synthetic.jsonl", contents: env.jsonl([[
            "type": "message", "id": "pi-turn", "timestamp": env.isoString(for: day),
            "message": [
                "role": "assistant",
                "provider": "anthropic",
                "model": "claude-sonnet-4-5",
                "usage": ["input": 20, "output": 5, "totalTokens": 25],
            ],
        ]]))
        let result = try await CostUsageFetcher.loadTokenResult(
            provider: .claude,
            environment: ["HOME": env.root.path],
            now: day,
            historyDays: 1,
            allowPricingRefresh: false,
            refreshPricingInBackground: false,
            includePiSessions: true,
            scannerOptions: options,
            piScannerOptions: .init(
                piSessionsRoot: env.piSessionsRoot,
                cacheRoot: env.cacheRoot,
                environment: ["HOME": env.root.path]))
        let snapshot = result.snapshot
        #expect(snapshot.last30DaysTokens == 25)
        #expect(snapshot.claudeAccountCost(for: "first", now: day)?.last30DaysTokens == 0)
        #expect(snapshot.claudeAccountCost(for: ClaudeCostDeclaration.unassigned, now: day)?.last30DaysTokens == 25)
    }
}

extension ClaudeExclusiveCostTests {
    @Test
    func `missing organizations and duplicate source identities cannot label individual costs`() {
        func account(_ number: Int, organization: String) -> ClaudeSwapAccountRow {
            .init(
                number: number,
                email: "same@example.com",
                organizationUuid: organization,
                isActive: false,
                usageStatus: .unavailable,
                fiveHour: nil,
                sevenDay: nil)
        }
        let missing = ClaudeSwapAccountProjection.accountSnapshots(
            from: .init(activeAccountNumber: nil, accounts: [account(1, organization: "")]), now: Date())
        #expect(missing.first?.localCostAccountKey == nil)
        let duplicates = ClaudeSwapAccountProjection.accountSnapshots(
            from: .init(
                activeAccountNumber: nil, accounts: [
                    account(1, organization: "ORG-A"),
                    account(2, organization: "org-a"),
                ]),
            now: Date())
        #expect(duplicates.allSatisfy { $0.localCostAccountKey == nil })
        let distinct = ClaudeSwapAccountProjection.accountSnapshots(
            from: .init(
                activeAccountNumber: nil, accounts: [
                    account(1, organization: "org-a"),
                    account(2, organization: "org-b"),
                ]),
            now: Date())
        #expect(distinct.allSatisfy { $0.localCostAccountKey != nil })
        #expect(Set(distinct.compactMap(\.localCostAccountKey)).count == 2)
    }
}

extension ClaudeExclusiveCostTests {
    @Test
    func `account period keeps the combined known subtotal when another day is unpriced`() throws {
        let now = Date()
        let yesterday = try #require(Calendar.current.date(byAdding: .day, value: -1, to: now))
        let entries = [yesterday, now].enumerated().map { index, date in
            let subtotal = CostUsageDailyReport.Entry(
                date: CostUsageScanner.CostUsageDayRange.dayKey(from: date),
                inputTokens: 100,
                outputTokens: 0,
                totalTokens: 100,
                requestCount: 1,
                costUSD: index == 0 ? 1 : nil,
                modelsUsed: nil,
                modelBreakdowns: nil,
                unpricedRequestCount: index == 0 ? nil : 1)
            var entry = subtotal
            entry.claudeAccountCosts = ["owner": subtotal]
            return entry
        }
        let combined = CostUsageTokenSnapshot(
            sessionTokens: 100,
            sessionCostUSD: nil,
            last30DaysTokens: 200,
            last30DaysCostUSD: 1,
            daily: entries,
            updatedAt: now)
        let account = try #require(combined.claudeAccountCost(for: "owner", now: now))
        #expect(account.last30DaysCostUSD == combined.last30DaysCostUSD)
        #expect(account.last30DaysTokens == combined.last30DaysTokens)
        #expect(account.last30DaysRequests == 2)
        #expect(account.daily.last?.costUSD == nil)
    }
}
