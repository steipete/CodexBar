import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

private actor OverviewFetchRecorder {
    var workspaceIDs: [String] = []

    @discardableResult
    func record(_ id: String) -> Bool {
        self.workspaceIDs.append(id)
        return self.workspaceIDs.count == 1
    }
}

enum CodexOverviewRefreshEntryPoint: CaseIterable {
    case menuOpen, manual, periodic, login, excludedFromOverview
}

@MainActor
extension CodexAccountScopedRefreshTests {
    @Test
    func `newer provider refresh stops an older account batch`() async throws {
        try await self.withSelectedAccountRetentionFixture(sameEmail: false, count: 8) { store, _, accounts in
            let recorder = OverviewFetchRecorder()
            let gate = SequencedCodexSnapshotLoader(steps: [.success(
                self.codexSnapshot(email: accounts[0].email, usedPercent: 77), gated: true)])
            self.installOverviewProvider(on: store, accounts: accounts, recorder: recorder, beforeFirstFetch: {
                _ = try await gate.load()
            })
            let startedAt = Date()
            let first = Task { @MainActor in await store.refreshCodexAccounts(Set(accounts.map(\.id))) }
            let didStart = await gate.waitUntilCallCount(1)
            #expect(didStart)
            guard didStart else {
                await gate.release(call: 1)
                await first.value
                return
            }
            let batch = store.codexAccountRefreshBatch
            let originalGeneration = store.providerRefreshPublicationContexts[.codex]?.generation
            let replacement = Task { @MainActor in await store.refreshProvider(.codex) }
            for _ in 0..<100
                where store.providerRefreshPublicationContexts[.codex]?.generation == originalGeneration
            {
                await Task.yield()
            }
            let replacementGeneration = store.providerRefreshPublicationContexts[.codex]?.generation
            #expect(replacementGeneration != originalGeneration)
            await gate.release(call: 1)
            await first.value
            await replacement.value

            #expect(replacementGeneration.map {
                store.providerRefreshCoordinator.isCurrent($0, for: .codex)
            } == true)
            #expect(batch?.completed == false)
            #expect((store.snapshot(for: .codex)?.updatedAt ?? .distantPast) >= startedAt)
        }
    }

    @Test
    func `overview coalesces a full account refresh across multiple batches`() async throws {
        try await self.withSelectedAccountRetentionFixture(sameEmail: false, count: 8) { store, _, accounts in
            store.settings.mergedOverviewAllAccounts = true
            let recorder = OverviewFetchRecorder()
            let gate = SequencedCodexSnapshotLoader(steps: [.success(
                self.codexSnapshot(email: accounts[0].email, usedPercent: 77), gated: true)])
            self.installOverviewProvider(on: store, accounts: accounts, recorder: recorder, beforeFirstFetch: {
                _ = try await gate.load()
            })
            let first = Task { @MainActor in await store.refreshCodexAccounts(Set(accounts.map(\.id))) }
            let didStart = await gate.waitUntilCallCount(1)
            #expect(didStart)
            guard didStart else {
                await gate.release(call: 1)
                await first.value
                return
            }
            var joined = false
            let second = Task { @MainActor in
                joined = true
                await store.refreshProviderIncludingOverviewAccounts(
                    .codex, coalesceIfRefreshing: true, includeOverviewAccounts: true)
            }
            for _ in 0..<100 where !joined {
                await Task.yield()
            }
            #expect(joined)
            await gate.release(call: 1)
            await first.value
            await second.value

            let fetched = await recorder.workspaceIDs
            #expect(fetched.count == accounts.count)
            #expect(Set(fetched) == Set(accounts.compactMap(\.workspaceAccountID)))
        }
    }

    @Test(arguments: [false, true], [false, true])
    func `overview waits for account refresh without losing pending accounts`(
        cancel: Bool, settingsRefresh: Bool) async throws
    {
        try await self.withSelectedAccountRetentionFixture(sameEmail: false) { store, _, accounts in
            store.settings.mergedOverviewAllAccounts = true
            let source = store.settings.codexActiveSource
            let recorder = OverviewFetchRecorder()
            let gate = SequencedCodexSnapshotLoader(steps: [.success(
                self.codexSnapshot(email: accounts[1].email, usedPercent: 77), gated: true)])
            self.installOverviewProvider(on: store, accounts: accounts, recorder: recorder, beforeFirstFetch: {
                _ = try await gate.load()
            })
            let startedAt = Date()
            let targeted = Task { @MainActor in
                if settingsRefresh {
                    await store.refreshCodexAccounts([accounts[1].id])
                } else {
                    await store.refreshProvider(.codex)
                }
            }
            let didStart = await gate.waitUntilCallCount(1)
            #expect(didStart)
            guard didStart else {
                await gate.release(call: 1)
                await targeted.value
                return
            }
            var overviewStarted = false
            var overviewFinished = false
            let overview = Task { @MainActor in
                overviewStarted = true
                await store.refreshProviderIncludingOverviewAccounts(
                    .codex, coalesceIfRefreshing: true, includeOverviewAccounts: true)
                overviewFinished = true
            }
            for _ in 0..<100 where !overviewStarted {
                await Task.yield()
            }
            #expect(overviewStarted)
            #expect(!overviewFinished)
            if cancel { overview.cancel() }
            await gate.release(call: 1)
            await targeted.value
            await overview.value

            let fetched = await recorder.workspaceIDs
            if cancel {
                let refreshed = accounts[settingsRefresh ? 1 : 0]
                #expect(fetched == [refreshed].compactMap(\.workspaceAccountID))
                let record = try #require(store.codexAccountSnapshots.first { $0.id == refreshed.id })
                #expect((record.snapshot?.updatedAt ?? .distantPast) >= startedAt)
            } else {
                #expect(Set(fetched) == Set(accounts.compactMap(\.workspaceAccountID)))
                #expect(store.codexAccountSnapshots
                    .allSatisfy { ($0.snapshot?.updatedAt ?? .distantPast) >= startedAt })
            }
            #expect(store.settings.codexActiveSource == source)
            #expect(store.codexSettingsRefreshingAccountIDs.isEmpty)
        }
    }

    @Test(arguments: CodexOverviewRefreshEntryPoint.allCases)
    func `overview refresh updates every Codex account without widening other refresh actions`(
        entryPoint: CodexOverviewRefreshEntryPoint) async throws
    {
        try await self.withSelectedAccountRetentionFixture(sameEmail: false, count: 8) { store, _, accounts in
            let settings = store.settings
            settings.mergedOverviewAllAccounts = true
            settings.statusChecksEnabled = false
            settings.openAIWebAccessEnabled = false
            for provider in UsageProvider.allCases {
                settings.setProviderEnabled(
                    provider: provider,
                    metadata: ProviderDefaults.metadata[provider]!,
                    enabled: provider == .codex)
            }
            store._test_tokenUsageRefreshOverride = { _, _ in }
            store._test_codexCreditsLoaderOverride = { CreditsSnapshot(remaining: 0, events: [], updatedAt: Date()) }
            let source = settings.codexActiveSource
            let recorder = OverviewFetchRecorder()
            self.installOverviewProvider(on: store, accounts: accounts, recorder: recorder)
            let startedAt = Date()

            switch entryPoint {
            case .menuOpen, .excludedFromOverview:
                await store.refreshProviderIncludingOverviewAccounts(
                    .codex, coalesceIfRefreshing: true, includeOverviewAccounts: entryPoint == .menuOpen)
            case .manual:
                await ProviderInteractionContext.$current.withValue(.userInitiated) {
                    await store.refresh(enrichmentMode: .forcedBackground, includeOverviewAccounts: true)
                }
            case .periodic:
                await store.refresh(enrichmentMode: .automatic)
            case .login:
                await ProviderInteractionContext.$current.withValue(.userInitiated) {
                    await store.refresh()
                }
            }
            await store.awaitForcedRefreshEnrichment()
            await store.creditsRefreshTask?.value

            let fetched = await recorder.workspaceIDs
            let expected = entryPoint == .menuOpen || entryPoint == .manual ? accounts : Array(accounts.prefix(1))
            #expect(fetched.count == expected.count)
            #expect(Set(fetched) == Set(expected.compactMap(\.workspaceAccountID)))
            for record in store.codexAccountSnapshots {
                #expect(((record.snapshot?.updatedAt ?? .distantPast) >= startedAt)
                    == expected.contains { $0.id == record.id })
            }
            #expect(settings.codexActiveSource == source)
        }
    }

    @Test
    func `mixed monthly catalogue semantics are independent of account order`() async throws {
        try await CodexAccountScopedRefreshTests()
            .withSelectedAccountRetentionFixture(sameEmail: false) { store, _, _ in
                store.settings.showOptionalCreditsAndExtraUsage = false
                let now = Date()
                store.codexAccountSnapshots = store.codexAccountSnapshots.enumerated().map { index, record in
                    CodexAccountUsageSnapshot(
                        account: record.account,
                        snapshot: UsageSnapshot(
                            primary: index == 0 ? RateWindow(
                                usedPercent: 24, windowMinutes: 43200, resetsAt: nil, resetDescription: nil) : nil,
                            secondary: nil,
                            updatedAt: now),
                        error: nil,
                        sourceLabel: "synthetic",
                        credits: index == 0 ? nil : CreditsSnapshot(
                            remaining: 73,
                            events: [],
                            updatedAt: now,
                            codexCreditLimit: CodexCreditLimitSnapshot(
                                used: 27, limit: 100, remainingPercent: 73, resetsAt: nil, updatedAt: now)))
                }
                let overview = try #require(store.codexAccountUsageOverview(onRefresh: { _ in }))
                let candidates = overview.rows.flatMap(\.usageItems).filter { $0.id == .metric("monthly") }
                try #require(candidates.contains { $0.requiresOptionalUsage })
                try #require(candidates.contains { !$0.requiresOptionalUsage })
                for rows in [overview.rows, Array(overview.rows.reversed())] {
                    let reordered = ProviderAccountUsageOverview(
                        rows: rows,
                        refreshLimit: overview.refreshLimit,
                        canRefresh: overview.canRefresh,
                        onRefresh: overview.onRefresh)
                    // The settings pane keeps the first descriptor for each saved visibility ID.
                    let monthly = try #require(reordered.usageItems.first { $0.id == .metric("monthly") })
                    #expect(!monthly.requiresOptionalUsage)
                    #expect(monthly.title == L("Monthly"))
                }
            }
    }

    @Test
    func `overview catalogue keeps hidden credit lanes without changing account previews`() async throws {
        try await self.withSelectedAccountRetentionFixture(sameEmail: false) { store, _, _ in
            store.settings.showOptionalCreditsAndExtraUsage = false
            let now = Date(timeIntervalSince1970: 1_700_000_000)
            store.codexAccountSnapshots = store.codexAccountSnapshots.map { record in
                CodexAccountUsageSnapshot(
                    account: record.account,
                    snapshot: UsageSnapshot(primary: nil, secondary: nil, updatedAt: now),
                    error: nil,
                    sourceLabel: "fixture",
                    credits: CreditsSnapshot(
                        remaining: 0,
                        events: [],
                        updatedAt: now,
                        codexCreditLimit: CodexCreditLimitSnapshot(
                            used: 27, limit: 100, remainingPercent: 73, resetsAt: nil, updatedAt: now)))
            }
            let overview = try #require(store.codexAccountUsageOverview(onRefresh: { _ in }))
            #expect(overview.rows.allSatisfy { !$0.model.metrics.contains { $0.id == "monthly" } })
            #expect(overview.rows.allSatisfy { $0.usageItems.contains { $0.id == .metric("monthly") } })
        }
    }

    @Test
    func `overview retains every inventory row and never borrows selected account data`() async throws {
        try await self.withSelectedAccountRetentionFixture(sameEmail: true, count: 8) { store, _, accounts in
            store.codexAccountSnapshots.removeAll { $0.id == accounts[7].id }
            let recorder = OverviewFetchRecorder()
            self.installOverviewProvider(on: store, accounts: accounts, recorder: recorder)
            let capturedDates = store.codexAccountSnapshots.map { $0.snapshot?.updatedAt }
            let source = store.settings.codexActiveSource
            let overview = try #require(store.codexAccountUsageOverview(onRefresh: { _ in }))
            #expect(overview.rows.count == 8)
            #expect(overview.rows.filter(\.isFollowed).map(\.id) == [accounts[0].id])
            #expect(overview.rows.filter(\.isSystem).isEmpty)
            let unavailable = try #require(overview.rows.first { $0.id == accounts[7].id })
            #expect(unavailable.model.metrics.isEmpty)
            #expect(unavailable.model.planText == nil)
            #expect(unavailable.model.creditsText == nil)
            #expect(unavailable.updatedAt == nil)
            #expect(overview.rows.allSatisfy { $0.model.tokenUsage == nil })
            #expect(overview.rows.first { $0.id == accounts[1].id }?.error != nil)
            #expect(store.settings.codexActiveSource == source)
            #expect(await recorder.workspaceIDs.isEmpty)
            #expect(store.codexAccountSnapshots.map { $0.snapshot?.updatedAt } == capturedDates)
        }
    }

    @Test(arguments: [0, 1])
    func `zero and one account retain the single account settings presentation`(count: Int) async throws {
        try await self.withSelectedAccountRetentionFixture(sameEmail: false, count: count) { store, _, accounts in
            #expect(store.settings.codexVisibleAccountProjection.visibleAccounts.count == count)
            #expect(store.codexAccountUsageOverview(onRefresh: { _ in }) == nil)
            if let account = accounts.first {
                store.snapshots[.codex] = store.codexAccountSnapshots.first?.snapshot
                let model = store.menuCardModel(for: .codex, context: .settings)
                #expect(model.email == account.email)
                #expect(!model.metrics.isEmpty)
            }
        }
    }

    @Test
    func `overview privacy labels stay distinct across same email workspaces`() async throws {
        try await self.withSelectedAccountRetentionFixture(sameEmail: true) { store, _, _ in
            store.settings.hidePersonalInfo = true
            store.codexAccountSnapshots = store.codexAccountSnapshots.map { record in
                CodexAccountUsageSnapshot(
                    account: record.account,
                    snapshot: record.snapshot,
                    error: "Failed for shared@example.com",
                    sourceLabel: "oauth shared@example.com",
                    credits: record.credits)
            }
            let overview = try #require(store.codexAccountUsageOverview(onRefresh: { _ in }))
            #expect(Set(overview.rows.map(\.title)).count == 2)
            #expect(overview.rows.allSatisfy { !$0.title.contains("@") && !$0.model.email.contains("@") })
            #expect(overview.rows.allSatisfy { $0.error?.contains("@") == false })
            #expect(overview.rows.allSatisfy { $0.sourceLabel?.contains("@") == false })
        }
    }

    @Test
    func `settings refreshes one sibling without changing followed usage or credentials`() async throws {
        try await self.withSelectedAccountRetentionFixture(sameEmail: true) { store, snapshotStore, accounts in
            let selected = try #require(store.codexAccountSnapshots.first { $0.id == accounts[0].id }?.snapshot)
            store.snapshots[.codex] = selected
            let source = store.settings.codexActiveSource
            let systemAuthURL = try URL(fileURLWithPath: #require(store.environmentBase["CODEX_HOME"]))
                .appendingPathComponent("auth.json")
            let systemAuthBefore = try? Data(contentsOf: systemAuthURL)
            let metadata = try FileManagedCodexAccountStore(
                fileURL: #require(store.settings._test_managedCodexAccountStoreURL)).loadAccountMetadata()
            let authFiles = try metadata.accounts.map {
                try Data(contentsOf: URL(fileURLWithPath: $0.managedHomePath).appendingPathComponent("auth.json"))
            }
            let recorder = OverviewFetchRecorder()
            self.installOverviewProvider(on: store, accounts: accounts, recorder: recorder)

            await store.refreshCodexAccounts([accounts[1].id])
            await store.widgetSnapshotPersistTask?.value

            #expect(await recorder.workspaceIDs == accounts[1...1].compactMap(\.workspaceAccountID))
            #expect(store.settings.codexActiveSource == source)
            #expect(store.snapshots[.codex]?.updatedAt == selected.updatedAt)
            #expect(store.snapshots[.codex]?.primary == selected.primary)
            #expect(store.codexAccountSnapshots.count == 2)
            #expect(snapshotStore.load(for: accounts).first { $0.id == accounts[1].id }?.snapshot?.primary?
                .usedPercent == 77)
            #expect(store.codexSettingsRefreshingAccountIDs.isEmpty)
            #expect((try? Data(contentsOf: systemAuthURL)) == systemAuthBefore)
            for (index, account) in metadata.accounts.enumerated() {
                #expect(try Data(contentsOf: URL(fileURLWithPath: account.managedHomePath)
                        .appendingPathComponent("auth.json")) == authFiles[index])
            }
        }
    }

    @Test
    func `refresh all batches every account beyond the menu limit`() async throws {
        try await self
            .withSelectedAccountRetentionFixture(sameEmail: true, count: 8) { store, snapshotStore, accounts in
                let source = store.settings.codexActiveSource
                let recorder = OverviewFetchRecorder()
                self.installOverviewProvider(on: store, accounts: accounts, recorder: recorder)

                await store.refreshCodexAccounts(Set(accounts.map(\.id)))
                await store.widgetSnapshotPersistTask?.value

                let fetched = await recorder.workspaceIDs
                #expect(fetched.count == 8)
                #expect(Set(fetched) == Set(accounts.compactMap(\.workspaceAccountID)))
                #expect(store.codexAccountSnapshots.count == 8)
                #expect(snapshotStore.load(for: accounts).allSatisfy { $0.snapshot?.primary?.usedPercent == 77 })
                #expect(store.settings.codexActiveSource == source)
            }
    }

    @Test
    func `failed sibling refresh preserves its age and leaves followed errors alone`() async throws {
        try await self.withSelectedAccountRetentionFixture(sameEmail: false) { store, _, accounts in
            let previous = try #require(store.codexAccountSnapshots.first { $0.id == accounts[1].id })
            self.installContextualCodexProvider(on: store, sourceLabel: "oauth", kind: .oauth) { _ in
                throw URLError(.notConnectedToInternet)
            }
            await store.refreshCodexAccounts([accounts[1].id])
            await store.widgetSnapshotPersistTask?.value
            let refreshed = try #require(store.codexAccountSnapshots.first { $0.id == accounts[1].id })
            #expect(refreshed.snapshot?.updatedAt == previous.snapshot?.updatedAt)
            #expect(refreshed.error != nil)
            #expect(store.errors[.codex] == nil)
            #expect(store.codexAccountSnapshots.count == 2)
        }
    }

    @Test
    func `overview shows first refresh failure after managed credentials rotate`() async throws {
        try await self.withSelectedAccountRetentionFixture(sameEmail: false) { store, _, accounts in
            let sibling = accounts[1]
            let metadata = try FileManagedCodexAccountStore(
                fileURL: #require(store.settings._test_managedCodexAccountStoreURL)).loadAccountMetadata()
            let profile = try #require(metadata.accounts.first { $0.id == sibling.storedAccountID })
            let authURL = CodexAuthFingerprint.authFileURL(homePath: profile.managedHomePath)
            let originalAuth = try Data(contentsOf: authURL)
            var rotatedAuth = originalAuth
            rotatedAuth.append(0x0A)
            try rotatedAuth.write(to: authURL)
            store.codexAccountSnapshots.removeAll { $0.id == sibling.id }
            let source = store.settings.codexActiveSource
            self.installContextualCodexProvider(on: store, sourceLabel: "oauth", kind: .oauth) { _ in
                throw CodexOAuthFetchError.unauthorized
            }

            await store.refreshCodexAccounts([sibling.id])
            await store.widgetSnapshotPersistTask?.value

            let failure = try #require(store.codexAccountSnapshots.first { $0.id == sibling.id })
            #expect(failure.error != nil)
            #expect(failure.snapshot == nil)
            #expect(failure.account.authFingerprint != sibling.authFingerprint)
            var overview = try #require(store.codexAccountUsageOverview(onRefresh: { _ in }))
            var row = try #require(overview.rows.first { $0.id == sibling.id })
            #expect(row.error == CodexUIErrorMapper.userFacingMessage(failure.error))
            #expect(row.model.metrics.isEmpty)
            #expect(overview.rows.first { $0.id == accounts[0].id }?.error == nil)
            #expect(store.settings.codexActiveSource == source)

            // Once credentials change again, the failure no longer belongs to their current owner.
            try originalAuth.write(to: authURL)
            store.settings.invalidateCodexAccountReconciliationSnapshotCache()
            overview = try #require(store.codexAccountUsageOverview(onRefresh: { _ in }))
            row = try #require(overview.rows.first { $0.id == sibling.id })
            #expect(row.error == nil)
            #expect(row.model.metrics.isEmpty)
        }
    }

    private func installOverviewProvider(
        on store: UsageStore,
        accounts: [CodexVisibleAccount],
        recorder: OverviewFetchRecorder,
        beforeFirstFetch: (@Sendable () async throws -> Void)? = nil)
    {
        self.installContextualCodexProvider(on: store, sourceLabel: "oauth", kind: .oauth) { context in
            let workspace = try #require(context.codexWorkspaceID)
            if await recorder.record(workspace) {
                try await beforeFirstFetch?()
            }
            let account = try #require(accounts.first { $0.workspaceAccountID == workspace })
            return UsageSnapshot(
                primary: RateWindow(usedPercent: 77, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
                secondary: nil,
                updatedAt: Date(),
                identity: ProviderIdentitySnapshot(
                    providerID: .codex,
                    accountEmail: account.email,
                    accountOrganization: nil,
                    loginMethod: "Pro",
                    accountID: workspace))
        }
    }

    @Test
    func `settings rejects a suspended result after followed account changes`() async throws {
        try await self.withSelectedAccountRetentionFixture(sameEmail: true) { store, _, accounts in
            let previous = try #require(store.codexAccountSnapshots.first { $0.id == accounts[1].id })
            let settings = store.settings
            let newSource = accounts[1].selectionSource
            self.installContextualCodexProvider(on: store, sourceLabel: "oauth", kind: .oauth) { context in
                await MainActor.run { settings.codexActiveSource = newSource }
                return UsageSnapshot(
                    primary: RateWindow(usedPercent: 99, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
                    secondary: nil,
                    updatedAt: Date(),
                    identity: ProviderIdentitySnapshot(
                        providerID: .codex,
                        accountEmail: accounts[1].email,
                        accountOrganization: nil,
                        loginMethod: "Pro",
                        accountID: context.codexWorkspaceID))
            }
            await store.refreshCodexAccounts([accounts[1].id])
            await store.widgetSnapshotPersistTask?.value
            #expect(store.codexAccountSnapshots.first { $0.id == accounts[1].id }?.snapshot?.updatedAt
                == previous.snapshot?.updatedAt)
            #expect(store.codexSettingsRefreshingAccountIDs.isEmpty)
        }
    }

    @Test
    func `ambient PAT mode does not attribute one token to visible accounts`() async throws {
        try await self.withSelectedAccountRetentionFixture(sameEmail: false) { store, _, accounts in
            store.settings.codexUsageDataSource = .pat
            let recorder = OverviewFetchRecorder()
            self.installOverviewProvider(on: store, accounts: accounts, recorder: recorder)
            #expect(store.codexAccountUsageOverview(onRefresh: { _ in }) == nil)
            await store.refreshCodexAccounts(Set(accounts.map(\.id)))
            #expect(await recorder.workspaceIDs.isEmpty)
        }
    }

    @Test
    func `followed errors appear only under their verified account owner`() async throws {
        try await self.withSelectedAccountRetentionFixture(sameEmail: true) { store, _, accounts in
            store.errors[.codex] = "Selected account failed"
            store.lastCodexUsagePublicationGuard = UsageStore.codexScopedRefreshGuard(for: accounts[0])
            var overview = try #require(store.codexAccountUsageOverview(onRefresh: { _ in }))
            #expect(overview.rows.first { $0.id == accounts[0].id }?.error == "Selected account failed")
            #expect(overview.rows.first { $0.id == accounts[1].id }?.error == "Network error")

            store.lastCodexUsagePublicationGuard = UsageStore.codexScopedRefreshGuard(for: accounts[1])
            overview = try #require(store.codexAccountUsageOverview(onRefresh: { _ in }))
            #expect(overview.rows.first { $0.id == accounts[0].id }?.error == nil)
        }
    }

    @Test(arguments: [false, true])
    func `settings header refreshes followed usage once with dashboard enrichment`(sameEmail: Bool) async throws {
        try await self.withSelectedAccountRetentionFixture(sameEmail: sameEmail) { store, _, accounts in
            store.settings.openAIWebAccessEnabled = true
            store.settings.codexCookieSource = .auto
            let recorder = OverviewFetchRecorder()
            self.installOverviewProvider(on: store, accounts: accounts, recorder: recorder)

            var creditsCalled = false
            store._test_codexCreditsLoaderOverride = {
                creditsCalled = true
                return self.credits(remaining: 42)
            }
            var dashboardCalled = false
            store._test_openAIDashboardLoaderOverride = { _, _, _, _ in
                dashboardCalled = true
                return OpenAIDashboardSnapshot(
                    signedInEmail: accounts[0].email,
                    accountID: accounts[0].workspaceAccountID,
                    codeReviewRemainingPercent: 88,
                    creditEvents: [],
                    dailyBreakdown: [],
                    usageBreakdown: [],
                    creditsPurchaseURL: nil,
                    creditsRemaining: 42,
                    updatedAt: Date())
            }
            defer {
                store._test_codexCreditsLoaderOverride = nil
                store._test_openAIDashboardLoaderOverride = nil
            }

            await store.refreshCodexAccountScopedState(allowDisabled: true)
            let fetched = await recorder.workspaceIDs
            #expect(fetched == accounts.prefix(1).compactMap(\.workspaceAccountID))
            #expect(creditsCalled)
            #expect(dashboardCalled)
            #expect(!store.openAIDashboardRequiresLogin)
            #expect(store.openAIDashboard?.accountID == accounts[0].workspaceAccountID)
            let overview = try #require(store.codexAccountUsageOverview(onRefresh: { _ in }))
            let followed = try #require(overview.rows.first { $0.isFollowed })
            let liveReview = store.menuCardModel(for: .codex, context: .settings)
                .metrics.first { $0.id == "code-review" }
            if sameEmail {
                #expect(liveReview == nil)
                #expect(!followed.model.metrics.contains { $0.id == "code-review" })
            } else {
                let review = try #require(liveReview)
                #expect(followed.model.metrics.first { $0.id == "code-review" }?.percent == review.percent)
            }
            #expect(overview.rows.filter { !$0.isFollowed }.allSatisfy { row in
                !row.model.metrics.contains { $0.id == "code-review" }
            })
            store.lastCodexUsagePublicationGuard = UsageStore.codexScopedRefreshGuard(for: accounts[1])
            let mismatched = try #require(store.codexAccountUsageOverview(onRefresh: { _ in }))
            #expect(mismatched.rows.allSatisfy { row in !row.model.metrics.contains { $0.id == "code-review" } })
        }
    }
}
