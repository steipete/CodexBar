import AppKit
import Foundation
import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct MenuCardAntigravityTests {
    @MainActor
    @Test
    func `documented CLI quota has no retired account label and renders synthetic proof`() throws {
        let parsed = try AntigravityStatusProbe.parseQuotaSummaryResponse(
            Data(antigravityQuotaSummaryJSON().utf8))
        let now = Date(timeIntervalSince1970: 1_781_507_200)
        let snapshot = try AntigravityStatusSnapshot.usageSnapshot(
            from: #require(parsed.quotaSummary), accountEmail: nil, accountPlan: nil, updatedAt: now)
        for before in [true, false] {
            let usage = before ? snapshot.withAccountLabel("saved-account@example.test", for: .antigravity) : snapshot
            let model = UsageMenuCardView.Model.make(.init(
                provider: .antigravity,
                metadata: AntigravityProviderDescriptor.descriptor.metadata,
                snapshot: usage,
                credits: nil,
                creditsError: nil,
                dashboardError: nil,
                tokenSnapshot: nil,
                tokenError: nil,
                account: AccountInfo(email: nil, plan: nil),
                isRefreshing: false,
                lastError: nil,
                usageBarsShowUsed: false,
                resetTimeDisplayStyle: .countdown,
                tokenCostUsageEnabled: false,
                showOptionalCreditsAndExtraUsage: true,
                sourceLabel: before ? "oauth" : "cli",
                hidePersonalInfo: false,
                now: now))
            #expect(model.metrics.count == 4)
            #expect(model.email == (before ? "saved-account@example.test" : ""))
            try Self.renderProof(model, filename: before ? "menu-before-synthetic.png" : "menu-after.png")
        }
    }

    @Test
    func `antigravity identity only snapshot shows limits unavailable`() throws {
        let now = Date(timeIntervalSince1970: 1_742_771_200)
        let metadata = try #require(ProviderDefaults.metadata[.antigravity])
        let snapshot = UsageSnapshot(
            primary: nil,
            secondary: nil,
            updatedAt: now,
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: "user@example.com",
                accountOrganization: nil,
                loginMethod: "Paid"))

        let model = UsageMenuCardView.Model.make(.init(
            provider: .antigravity,
            metadata: metadata,
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: true,
            hidePersonalInfo: false,
            now: now))

        #expect(model.metrics.isEmpty)
        #expect(model.placeholder == "Limits not available")
        #expect(model.subtitleStyle == .info)
        #expect(model.email == "user@example.com")
        #expect(model.planText == "Paid")
    }

    @Test
    func `antigravity metrics omit missing groups`() throws {
        let now = Date()
        let identity = ProviderIdentitySnapshot(
            providerID: .antigravity,
            accountEmail: nil,
            accountOrganization: nil,
            loginMethod: "Pro")
        let snapshot = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 5,
                windowMinutes: nil,
                resetsAt: now.addingTimeInterval(3600),
                resetDescription: nil),
            secondary: nil,
            tertiary: nil,
            updatedAt: now,
            identity: identity)
        let metadata = try #require(ProviderDefaults.metadata[.antigravity])

        let model = UsageMenuCardView.Model.make(.init(
            provider: .antigravity,
            metadata: metadata,
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: true,
            hidePersonalInfo: false,
            now: now))

        #expect(model.metrics.count == 1)
        #expect(model.metrics.map(\.title) == ["Gemini Models"])
        #expect(model.metrics[0].percent == 95)
        #expect(model.metrics[0].percentLabel == "95% left")
    }

    @Test(arguments: [false, true])
    func `antigravity family row forecasts only an explicit session duration`(hasDuration: Bool) throws {
        let now = Date(timeIntervalSince1970: 0)
        let window = RateWindow(
            usedPercent: 80,
            windowMinutes: hasDuration ? 300 : nil,
            resetsAt: now.addingTimeInterval(2 * 3600),
            resetDescription: nil)
        let snapshot = UsageSnapshot(
            primary: window,
            secondary: nil,
            tertiary: nil,
            updatedAt: now,
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "Pro"))
        let metadata = try #require(ProviderDefaults.metadata[.antigravity])

        let model = UsageMenuCardView.Model.make(.init(
            provider: .antigravity,
            metadata: metadata,
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: true,
            hidePersonalInfo: false,
            now: now))

        #expect(snapshot.primary?.windowMinutes == (hasDuration ? 300 : nil))
        #expect(model.metrics[0].percent == 20)
        #expect(model.metrics.map(\.detailLeftText) == [hasDuration ? "20% in deficit" : nil])
        #expect(model.metrics.map(\.detailRightText) == [hasDuration ? "Projected empty in 45m" : nil])
        #expect(model.metrics[0].pacePercent == (hasDuration ? 40 : nil))
    }

    @Test
    func `antigravity untracked known row does not duplicate grouped summary`() throws {
        let now = Date(timeIntervalSince1970: 1_735_000_000)
        let resetTime = now.addingTimeInterval(3600)
        let antigravitySnapshot = AntigravityStatusSnapshot(
            modelQuotas: [
                AntigravityModelQuota(
                    label: "Claude Thinking",
                    modelId: "MODEL_PLACEHOLDER_M35",
                    remainingFraction: 0.4,
                    resetTime: resetTime,
                    resetDescription: nil),
                AntigravityModelQuota(
                    label: "Gemini 3.1 Pro (Low)",
                    modelId: "MODEL_PLACEHOLDER_M36",
                    remainingFraction: nil,
                    resetTime: resetTime,
                    resetDescription: nil),
                AntigravityModelQuota(
                    label: "Gemini 3 Flash",
                    modelId: "MODEL_PLACEHOLDER_M47",
                    remainingFraction: 1,
                    resetTime: resetTime,
                    resetDescription: nil),
            ],
            accountEmail: nil,
            accountPlan: "Pro")
        let snapshot = try antigravitySnapshot.toUsageSnapshot()
        let metadata = try #require(ProviderDefaults.metadata[.antigravity])

        let model = UsageMenuCardView.Model.make(.init(
            provider: .antigravity,
            metadata: metadata,
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: true,
            hidePersonalInfo: false,
            now: now))

        #expect(model.metrics.map(\.title) == ["Gemini Models", "Claude and GPT"])
        #expect(!model.metrics.contains { $0.title == "Gemini 3.1 Pro (Low)" })
    }

    @Test
    func `antigravity metrics collapse complete per model quota windows`() throws {
        let now = Date(timeIntervalSince1970: 1_735_000_000)
        let resetTime = now.addingTimeInterval(3600)
        let antigravitySnapshot = AntigravityStatusSnapshot(
            modelQuotas: [
                AntigravityModelQuota(
                    label: "GPT-OSS 120B (Medium)",
                    modelId: "MODEL_PLACEHOLDER_M55",
                    remainingFraction: 0.25,
                    resetTime: resetTime,
                    resetDescription: nil),
                AntigravityModelQuota(
                    label: "Gemini 3 Pro (Low)",
                    modelId: "MODEL_PLACEHOLDER_M53",
                    remainingFraction: 0.5,
                    resetTime: resetTime,
                    resetDescription: nil),
                AntigravityModelQuota(
                    label: "Claude Opus 4.6 (Thinking)",
                    modelId: "MODEL_PLACEHOLDER_M50",
                    remainingFraction: 0.75,
                    resetTime: resetTime,
                    resetDescription: nil),
                AntigravityModelQuota(
                    label: "Gemini 3 Pro (High)",
                    modelId: "MODEL_PLACEHOLDER_M52",
                    remainingFraction: 1,
                    resetTime: resetTime,
                    resetDescription: nil),
            ],
            accountEmail: nil,
            accountPlan: "Pro",
            source: .local)
        let snapshot = try antigravitySnapshot.toUsageSnapshot()
        let metadata = try #require(ProviderDefaults.metadata[.antigravity])

        let model = UsageMenuCardView.Model.make(.init(
            provider: .antigravity,
            metadata: metadata,
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: true,
            hidePersonalInfo: false,
            now: now))

        #expect(model.metrics.map(\.title) == [
            "Gemini Models",
            "Claude and GPT",
        ])
        #expect(model.metrics.map(\.percentLabel) == [
            "50% left",
            "25% left",
        ])
    }

    @Test
    func `antigravity distinct extra windows still render when optional extras are disabled`() throws {
        // Regression: the optional-credits/extra-usage setting is Codex-specific and must NOT hide
        // other providers' core extra windows.
        let now = Date(timeIntervalSince1970: 1_735_000_000)
        let resetTime = now.addingTimeInterval(3600)
        let antigravitySnapshot = AntigravityStatusSnapshot(
            modelQuotas: [
                AntigravityModelQuota(
                    label: "Experimental Tool",
                    modelId: "MODEL_PLACEHOLDER_UNKNOWN",
                    remainingFraction: 0.5,
                    resetTime: resetTime,
                    resetDescription: nil),
                AntigravityModelQuota(
                    label: "Gemini 3 Pro (High)",
                    modelId: "MODEL_PLACEHOLDER_M52",
                    remainingFraction: 1,
                    resetTime: resetTime,
                    resetDescription: nil),
            ],
            accountEmail: nil,
            accountPlan: "Pro")
        let snapshot = try antigravitySnapshot.toUsageSnapshot()
        let metadata = try #require(ProviderDefaults.metadata[.antigravity])

        let model = UsageMenuCardView.Model.make(.init(
            provider: .antigravity,
            metadata: metadata,
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: false,
            hidePersonalInfo: false,
            now: now))

        // Distinct extra windows remain visible even with optional extras disabled.
        #expect(model.metrics.contains { $0.title == "Experimental Tool" })
        #expect(model.metrics.contains { $0.title == "Gemini Models" })
    }

    @Test
    func `antigravity quota summary renders named session and weekly rows`() throws {
        let now = Date(timeIntervalSince1970: 1_735_000_000)
        let snapshot = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 27,
                windowMinutes: 300,
                resetsAt: nil,
                resetDescription: "You have used some of your 5-hour limit, it will fully refresh in 3 hours."),
            secondary: RateWindow(
                usedPercent: 18,
                windowMinutes: 10080,
                resetsAt: nil,
                resetDescription: "You have used some of your weekly limit, it will fully refresh in 5 days."),
            tertiary: nil,
            extraRateWindows: [
                NamedRateWindow(
                    id: "antigravity-quota-summary-gemini-5h",
                    title: "Gemini Models Five Hour Limit",
                    window: RateWindow(
                        usedPercent: 9,
                        windowMinutes: 300,
                        resetsAt: now.addingTimeInterval(7200),
                        resetDescription: "You have used some of your 5-hour limit, it will fully refresh in "
                            + "4 hours.")),
                NamedRateWindow(
                    id: "antigravity-quota-summary-gemini-weekly",
                    title: "Gemini Models Weekly Limit",
                    window: RateWindow(
                        usedPercent: 18,
                        windowMinutes: 10080,
                        resetsAt: nil,
                        resetDescription: "You have used some of your weekly limit, it will fully refresh in 5 days.")),
                NamedRateWindow(
                    id: "antigravity-quota-summary-3p-5h",
                    title: "Claude and GPT models Five Hour Limit",
                    window: RateWindow(
                        usedPercent: 27,
                        windowMinutes: 300,
                        resetsAt: nil,
                        resetDescription: "You have used some of your 5-hour limit, it will fully refresh in "
                            + "3 hours.")),
                NamedRateWindow(
                    id: "antigravity-quota-summary-3p-weekly",
                    title: "Claude and GPT models Weekly Limit",
                    window: RateWindow(
                        usedPercent: 36,
                        windowMinutes: 10080,
                        resetsAt: nil,
                        resetDescription: "You have used some of your weekly limit, it will fully refresh in 6 days.")),
            ],
            updatedAt: now,
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "Pro"))
        let metadata = try #require(ProviderDefaults.metadata[.antigravity])

        let model = UsageMenuCardView.Model.make(.init(
            provider: .antigravity,
            metadata: metadata,
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: false,
            hidePersonalInfo: false,
            now: now))

        #expect(model.metrics.map(\.id) == [
            "antigravity-quota-summary-gemini-5h",
            "antigravity-quota-summary-gemini-weekly",
            "antigravity-quota-summary-3p-5h",
            "antigravity-quota-summary-3p-weekly",
        ])
        #expect(model.metrics.map(\.title) == [
            "Gemini Models Five Hour Limit",
            "Gemini Models Weekly Limit",
            "Claude and GPT models Five Hour Limit",
            "Claude and GPT models Weekly Limit",
        ])
        #expect(model.metrics.map(\.percentLabel) == [
            "91% left",
            "82% left",
            "73% left",
            "64% left",
        ])
        #expect(model.metrics[0].resetText == "Resets in 2h")
        #expect(model.metrics[2].resetText == "Resets in 3 hours")
    }

    @Test
    func `antigravity quota summary rows render pace details`() throws {
        let now = Date(timeIntervalSince1970: 0)
        let snapshot = UsageSnapshot(
            primary: nil,
            secondary: nil,
            tertiary: nil,
            extraRateWindows: [
                NamedRateWindow(
                    id: "antigravity-quota-summary-gemini-5h",
                    title: "Gemini Models Five Hour Limit",
                    window: RateWindow(
                        usedPercent: 80,
                        windowMinutes: 300,
                        resetsAt: now.addingTimeInterval(2 * 3600),
                        resetDescription: nil)),
                NamedRateWindow(
                    id: "antigravity-quota-summary-gemini-weekly",
                    title: "Gemini Models Weekly Limit",
                    window: RateWindow(
                        usedPercent: 50,
                        windowMinutes: 10080,
                        resetsAt: now.addingTimeInterval(4 * 24 * 3600),
                        resetDescription: nil)),
            ],
            updatedAt: now,
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "Pro"))
        let metadata = try #require(ProviderDefaults.metadata[.antigravity])

        let model = UsageMenuCardView.Model.make(.init(
            provider: .antigravity,
            metadata: metadata,
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: false,
            hidePersonalInfo: false,
            now: now))

        #expect(model.metrics.map(\.detailLeftText) == [
            "20% in deficit",
            "7% in deficit",
        ])
        #expect(model.metrics.map(\.detailRightText) == [
            "Projected empty in 45m",
            "Runs out in 3d",
        ])
        #expect(model.metrics[0].pacePercent == 40)
        #expect(abs((model.metrics[1].pacePercent ?? 0) - (400.0 / 7.0)) < 0.01)
        #expect(model.metrics.map(\.paceOnTop) == [false, false])
    }

    @Test
    func `antigravity missing groups are omitted in used mode`() throws {
        let now = Date()
        let identity = ProviderIdentitySnapshot(
            providerID: .antigravity,
            accountEmail: nil,
            accountOrganization: nil,
            loginMethod: "Pro")
        let snapshot = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 5,
                windowMinutes: nil,
                resetsAt: now.addingTimeInterval(3600),
                resetDescription: nil),
            secondary: nil,
            tertiary: nil,
            updatedAt: now,
            identity: identity)
        let metadata = try #require(ProviderDefaults.metadata[.antigravity])

        let model = UsageMenuCardView.Model.make(.init(
            provider: .antigravity,
            metadata: metadata,
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: true,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: true,
            hidePersonalInfo: false,
            now: now))

        #expect(model.metrics.count == 1)
        #expect(model.metrics[0].title == "Gemini Models")
        #expect(model.metrics[0].percent == 5)
        #expect(model.metrics[0].percentLabel == "5% used")
    }

    @Test
    func `antigravity CLI quota summary keeps enabled untouched model families`() throws {
        let now = Date(timeIntervalSince1970: 1_735_000_000)
        let model = try Self.quotaSummaryModel(
            windows: [
                Self.quotaSummaryWindow(id: "gemini-5h", title: "Gemini 5-hour", usedPercent: 1),
                Self.quotaSummaryWindow(id: "gemini-weekly", title: "Gemini weekly", usedPercent: 4, weekly: true),
                Self.quotaSummaryWindow(id: "3p-5h", title: "Claude/GPT 5-hour", usedPercent: 0),
                Self.quotaSummaryWindow(id: "3p-weekly", title: "Claude/GPT weekly", usedPercent: 0, weekly: true),
            ],
            now: now)

        #expect(model.metrics.map(\.id) == [
            "antigravity-quota-summary-gemini-5h",
            "antigravity-quota-summary-gemini-weekly",
            "antigravity-quota-summary-3p-5h",
            "antigravity-quota-summary-3p-weekly",
        ])
    }

    @Test
    func `antigravity quota summary keeps a family with unknown usage`() throws {
        let now = Date(timeIntervalSince1970: 1_735_000_000)
        let model = try Self.quotaSummaryModel(
            windows: [
                Self.quotaSummaryWindow(id: "gemini-5h", title: "Gemini 5-hour", usedPercent: 1),
                Self.quotaSummaryWindow(id: "gemini-weekly", title: "Gemini weekly", usedPercent: 4, weekly: true),
                Self.quotaSummaryWindow(id: "3p-5h", title: "Claude/GPT 5-hour", usedPercent: 0),
                Self.quotaSummaryWindow(
                    id: "3p-weekly",
                    title: "Claude/GPT weekly",
                    usedPercent: 0,
                    weekly: true,
                    usageKnown: false),
            ],
            now: now)

        #expect(model.metrics.map(\.id) == [
            "antigravity-quota-summary-gemini-5h",
            "antigravity-quota-summary-gemini-weekly",
            "antigravity-quota-summary-3p-5h",
            "antigravity-quota-summary-3p-weekly",
        ])
        #expect(model.metrics.last?.statusText == "Unavailable")
    }

    @Test
    func `antigravity quota summary keeps every family when all are untouched`() throws {
        // Right after a weekly reset every lane sits at zero; the card must not render empty.
        let now = Date(timeIntervalSince1970: 1_735_000_000)
        let model = try Self.quotaSummaryModel(
            windows: [
                Self.quotaSummaryWindow(id: "gemini-5h", title: "Gemini 5-hour", usedPercent: 0),
                Self.quotaSummaryWindow(id: "gemini-weekly", title: "Gemini weekly", usedPercent: 0, weekly: true),
                Self.quotaSummaryWindow(id: "3p-5h", title: "Claude/GPT 5-hour", usedPercent: 0),
                Self.quotaSummaryWindow(id: "3p-weekly", title: "Claude/GPT weekly", usedPercent: 0, weekly: true),
            ],
            now: now)

        #expect(model.metrics.count == 4)
    }

    @Test
    func `antigravity keeps a renamed third party pair together`() throws {
        // The bucket ID carries the family, so a group title that never says Claude or GPT must still
        // pair its lanes; otherwise a freshly reset weekly lane would hide beside an active 5-hour lane.
        let now = Date(timeIntervalSince1970: 1_735_000_000)
        let model = try Self.quotaSummaryModel(
            windows: [
                Self.quotaSummaryWindow(id: "gemini-5h", title: "Gemini 5-hour", usedPercent: 1),
                Self.quotaSummaryWindow(id: "gemini-weekly", title: "Gemini weekly", usedPercent: 4, weekly: true),
                Self.quotaSummaryWindow(id: "3p-5h", title: "Third-party models 5-hour", usedPercent: 27),
                Self.quotaSummaryWindow(
                    id: "3p-weekly",
                    title: "Third-party models weekly",
                    usedPercent: 0,
                    weekly: true),
            ],
            now: now)

        #expect(model.metrics.map(\.id) == [
            "antigravity-quota-summary-gemini-5h",
            "antigravity-quota-summary-gemini-weekly",
            "antigravity-quota-summary-3p-5h",
            "antigravity-quota-summary-3p-weekly",
        ])
    }

    @Test
    func `antigravity CLI keeps a renamed third party pair when it is untouched`() throws {
        let now = Date(timeIntervalSince1970: 1_735_000_000)
        let model = try Self.quotaSummaryModel(
            windows: [
                Self.quotaSummaryWindow(id: "gemini-5h", title: "Gemini 5-hour", usedPercent: 1),
                Self.quotaSummaryWindow(id: "gemini-weekly", title: "Gemini weekly", usedPercent: 4, weekly: true),
                Self.quotaSummaryWindow(id: "3p-5h", title: "Third-party models 5-hour", usedPercent: 0),
                Self.quotaSummaryWindow(
                    id: "3p-weekly",
                    title: "Third-party models weekly",
                    usedPercent: 0,
                    weekly: true),
            ],
            now: now)

        #expect(model.metrics.map(\.id) == [
            "antigravity-quota-summary-gemini-5h",
            "antigravity-quota-summary-gemini-weekly",
            "antigravity-quota-summary-3p-5h",
            "antigravity-quota-summary-3p-weekly",
        ])
    }

    @Test
    func `antigravity keeps an unfamiliar family pair together`() throws {
        // Neither the ID nor the title names a known family, so the title fallback decides. Titles render
        // as a group title plus a bucket title, and the fallback must drop the bucket half to pair lanes.
        let now = Date(timeIntervalSince1970: 1_735_000_000)
        let model = try Self.quotaSummaryModel(
            windows: [
                Self.quotaSummaryWindow(id: "gemini-5h", title: "Gemini 5-hour", usedPercent: 1),
                Self.quotaSummaryWindow(id: "gemini-weekly", title: "Gemini weekly", usedPercent: 4, weekly: true),
                Self.quotaSummaryWindow(id: "grok-5h", title: "Grok 5-hour", usedPercent: 30),
                Self.quotaSummaryWindow(id: "grok-weekly", title: "Grok weekly", usedPercent: 0, weekly: true),
            ],
            now: now)

        #expect(model.metrics.map(\.id) == [
            "antigravity-quota-summary-gemini-5h",
            "antigravity-quota-summary-gemini-weekly",
            "antigravity-quota-summary-grok-5h",
            "antigravity-quota-summary-grok-weekly",
        ])
    }

    @Test
    func `antigravity CLI keeps an unfamiliar family pair when it is untouched`() throws {
        let now = Date(timeIntervalSince1970: 1_735_000_000)
        let model = try Self.quotaSummaryModel(
            windows: [
                Self.quotaSummaryWindow(id: "gemini-5h", title: "Gemini 5-hour", usedPercent: 1),
                Self.quotaSummaryWindow(id: "gemini-weekly", title: "Gemini weekly", usedPercent: 4, weekly: true),
                Self.quotaSummaryWindow(id: "grok-5h", title: "Grok 5-hour", usedPercent: 0),
                Self.quotaSummaryWindow(id: "grok-weekly", title: "Grok weekly", usedPercent: 0, weekly: true),
            ],
            now: now)

        #expect(model.metrics.map(\.id) == [
            "antigravity-quota-summary-gemini-5h",
            "antigravity-quota-summary-gemini-weekly",
            "antigravity-quota-summary-grok-5h",
            "antigravity-quota-summary-grok-weekly",
        ])
    }

    @Test
    func `antigravity provider details keep every family`() throws {
        // Provider details retain every reported family for either source.
        let now = Date(timeIntervalSince1970: 1_735_000_000)
        let model = try Self.quotaSummaryModel(
            windows: [
                Self.quotaSummaryWindow(id: "gemini-5h", title: "Gemini 5-hour", usedPercent: 1),
                Self.quotaSummaryWindow(id: "gemini-weekly", title: "Gemini weekly", usedPercent: 4, weekly: true),
                Self.quotaSummaryWindow(id: "3p-5h", title: "Claude/GPT 5-hour", usedPercent: 0),
                Self.quotaSummaryWindow(id: "3p-weekly", title: "Claude/GPT weekly", usedPercent: 0, weekly: true),
            ],
            now: now,
            showsAllUsageLanes: true)

        #expect(model.metrics.map(\.id) == [
            "antigravity-quota-summary-gemini-5h",
            "antigravity-quota-summary-gemini-weekly",
            "antigravity-quota-summary-3p-5h",
            "antigravity-quota-summary-3p-weekly",
        ])
    }

    @Test
    func `enabled unused Gemini quotas survive visibility filtering`() throws {
        let model = try Self.quotaSummaryModel(
            windows: [
                Self.quotaSummaryWindow(id: "gemini-5h", title: "Gemini 5-hour", usedPercent: 0),
                Self.quotaSummaryWindow(id: "gemini-weekly", title: "Gemini weekly", usedPercent: 0, weekly: true),
                Self.quotaSummaryWindow(id: "3p-5h", title: "Claude/GPT 5-hour", usedPercent: 20),
                Self.quotaSummaryWindow(id: "3p-weekly", title: "Claude/GPT weekly", usedPercent: 40, weekly: true),
            ],
            now: Date(timeIntervalSince1970: 1_735_000_000))
            .applyingUsageItemVisibility(hiddenItemIDs: [
                .metric("antigravity-quota-summary-3p-5h"),
                .metric("antigravity-quota-summary-3p-weekly"),
            ])
        #expect(model.metrics.map(\.id) == [
            "antigravity-quota-summary-gemini-5h",
            "antigravity-quota-summary-gemini-weekly",
        ])
        #expect(model.metrics.allSatisfy { $0.percent == 0 && $0.statusText == nil })
    }

    private static func quotaSummaryWindow(
        id: String,
        title: String,
        usedPercent: Double,
        weekly: Bool = false,
        usageKnown: Bool = true) -> NamedRateWindow
    {
        NamedRateWindow(
            id: "antigravity-quota-summary-\(id)",
            title: title,
            window: RateWindow(
                usedPercent: usedPercent,
                windowMinutes: weekly ? 10080 : 300,
                resetsAt: nil,
                resetDescription: nil),
            usageKnown: usageKnown)
    }

    private static func quotaSummaryModel(
        windows: [NamedRateWindow],
        now: Date,
        showUsed: Bool = true,
        showsAllUsageLanes: Bool = false) throws -> UsageMenuCardView.Model
    {
        let snapshot = UsageSnapshot(
            primary: nil,
            secondary: nil,
            tertiary: nil,
            extraRateWindows: windows,
            updatedAt: now,
            identity: ProviderIdentitySnapshot(
                providerID: .antigravity,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "Google AI Pro"))
        let metadata = try #require(ProviderDefaults.metadata[.antigravity])

        return UsageMenuCardView.Model.make(.init(
            provider: .antigravity,
            metadata: metadata,
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: showUsed,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: false,
            showsAllUsageLanes: showsAllUsageLanes,
            sourceLabel: "cli",
            hidePersonalInfo: false,
            now: now))
    }
}

extension MenuCardAntigravityTests {
    @MainActor
    private static func renderProof(_ model: UsageMenuCardView.Model, filename: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["CODEXBAR_ANTIGRAVITY_CLI_MENU_PROOF_DIR"] else {
            return
        }
        let environment = ProcessInfo.processInfo.environment
        try #require(environment["CODEXBAR_SUPPRESS_TEST_KEYCHAIN_ACCESS"] == "1")
        try #require(environment["CODEXBAR_TEST_CODEX_FILE_ISOLATION"] == "1")
        let output = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            let renderer = ImageRenderer(content: UsageMenuCardView(
                model: model, width: StatusItemController.menuCardBaseWidth)
                .padding(12)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, .light)
                .environment(\.locale, Locale(identifier: "en_US")))
            renderer.scale = 2
            let bitmap = try NSBitmapImageRep(cgImage: #require(renderer.cgImage))
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try data
                .write(to: output.appendingPathComponent(filename))
        }
    }

    @MainActor
    @Test
    func `weekly cap preserves the disabled five hour reading only for display`() throws {
        let report = """
        {"groups":[
          {"name":"Gemini Models","buckets":[
            {"id":"gemini-weekly","window":"weekly","remaining_fraction":0,"reset_time":"2026-12-20T00:00:00Z"},
            {"id":"gemini-5h","window":"5h","disabled":true,"remaining_fraction":1}
          ]},
          {"name":"Claude and GPT models","buckets":[
            {"id":"3p-5h","window":"5h","remaining_fraction":1},
            {"id":"3p-weekly","window":"weekly","remaining_fraction":1}
          ]}
        ]}
        """
        let snapshot = try AntigravityStatusProbe.parseCLIUsageReport(Data(report.utf8)).toUsageSnapshot()
        let windows = try #require(snapshot.extraRateWindows)
        #expect(snapshot.primary?.windowMinutes == 10080)
        #expect(windows.first?.usageKnown == false)
        let cached = try JSONDecoder().decode([NamedRateWindow].self, from: JSONEncoder().encode(windows))
        #expect(cached == windows)
        let model = try Self.quotaSummaryModel(
            windows: cached, now: Date(timeIntervalSince1970: 1_797_451_200), showUsed: false)
        let session = try #require(model.metrics.first)
        #expect(session.showsBlockedBar)
        #expect(session.standaloneStatusText == nil)
        #expect(session.percentLabel == "100% left")
        #expect(session.linePresentation(title: session.title).resetText == "Weekly limit reached")
        #expect(session.pacePercent == nil)
        #expect(model.metrics.dropFirst().allSatisfy { !$0.showsBlockedBar && $0.statusText == nil })
        #expect(model.metrics.map(\.percent) == [100, 0, 100, 100])
        try Self.renderProof(model, filename: "menu-weekly-limit.png")
    }

    @Test
    func `a weekly block takes precedence over missing or contradictory usage flags in cached windows`() throws {
        let window = RateWindow(usedPercent: 0, windowMinutes: 300, resetsAt: nil, resetDescription: nil)
        let blocked = NamedRateWindow(id: "session", title: "Session", window: window, isBlockedByWeeklyLimit: true)
        #expect(!blocked.usageKnown)
        let legacy = #"{"id":"session","title":"Session","window":{"usedPercent":0}}"#
        let decoder = JSONDecoder()
        #expect(try decoder.decode(NamedRateWindow.self, from: Data(legacy.utf8)).usageKnown)
        for flag in ["", #","usageKnown":true"#] {
            let payload = #"\#(legacy.dropLast()),"isBlockedByWeeklyLimit":true\#(flag)}"#
            let cached = try decoder.decode(NamedRateWindow.self, from: Data(payload.utf8))
            #expect(!cached.usageKnown)
        }
    }

    @Test
    func `only a measured disabled session with an exhausted weekly sibling gets a blocked bar`() throws {
        let report = """
        {"groups":[
          {"name":"Gemini Models","buckets":[
            {"id":"gemini-5h","window":"5h","disabled":true,"remaining_fraction":1},
            {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.4}
          ]},
          {"name":"Claude and GPT models","buckets":[
            {"id":"3p-5h","window":"5h","disabled":true,"remaining_fraction":0.75},
            {"id":"3p-weekly","window":"weekly","remaining_fraction":0}
          ]},
          {"name":"Other","buckets":[
            {"id":"missing","window":"5h","disabled":true},
            {"id":"invalid","window":"5h","disabled":true,"remaining_fraction":2},
            {"id":"active","window":"5h","remaining_fraction":1},
            {"id":"other-weekly","window":"weekly","remaining_fraction":0}
          ]}
        ]}
        """
        let snapshot = try AntigravityStatusProbe.parseCLIUsageReport(Data(report.utf8)).toUsageSnapshot()
        let model = try Self.quotaSummaryModel(windows: #require(snapshot.extraRateWindows), now: Date())
        let blocked = model.metrics.filter(\.showsBlockedBar)
        #expect(blocked.map(\.title) == ["Claude/GPT 5-hour"])
        #expect(blocked.first?.percentLabel == "25% used")
        #expect(model.metrics.filter { $0.statusText == "Unavailable" }.count == 3)
    }
}
