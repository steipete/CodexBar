import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct CostFeaturesPresentationTests {
    @Test
    func `summary keeps negative partial estimates and omits a zero denominator ratio`() {
        CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            var savings = CostUsageCacheSavings()
            savings.add(actual: 1, baseline: 0.7, hasCache: true)
            savings.isPartial = true
            let text = spendDashboardCacheSavingsText(savings, currencyCode: "USD")
            #expect(text.contains("-$0.30"))
            #expect(text.contains("Partial estimate"))
            #expect(spendDashboardCacheSavingsHelp(savings).contains("-0.30"))
            savings.pricedCostUSD = 0
            #expect(!spendDashboardCacheSavingsHelp(savings).contains("×"))
        }
    }

    @Test
    func `summary uses only selected-day API request accounting`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 9, day: 20, hour: 12)))
        let entries = ["2026-09-19", "2026-09-20"].enumerated().map { index, day in
            var entry = CostUsageDailyReport.Entry(
                date: day,
                inputTokens: 100,
                outputTokens: 0,
                totalTokens: 100,
                costUSD: 900,
                modelsUsed: nil,
                modelBreakdowns: nil)
            var savings = CostUsageCacheSavings()
            savings.add(actual: Double(index + 1), baseline: Double(index + 1) * 10, hasCache: true)
            entry.cacheSavings = savings
            return entry
        }
        let input = SpendDashboardModel.ProviderInput(
            provider: .claude,
            displayName: "Synthetic Claude",
            snapshot: .init(
                sessionTokens: 100,
                sessionCostUSD: 900,
                last30DaysTokens: 200,
                last30DaysCostUSD: 1800,
                daily: entries,
                updatedAt: now))
        let model = SpendDashboardModel.build(
            inputs: [input], requestedDays: 7, now: now, calendar: calendar, selectedDay: now)
        let savings = try #require(model.groups.first?.cacheSavings)
        #expect(savings.savedUSD == 18)
        #expect(savings.pricedCostUSD == 2)
    }
}

extension CostFeaturesPresentationTests {
    @Test
    func `unmetered requests without token amounts keep both merged and dashboard savings partial`() {
        let now = Date()
        let day = CostUsageScanner.CostUsageDayRange.dayKey(from: now)
        var priced = CostUsageDailyReport.Entry(
            date: day,
            inputTokens: 100,
            outputTokens: 0,
            totalTokens: 100,
            costUSD: 1,
            modelsUsed: nil,
            modelBreakdowns: nil)
        var savings = CostUsageCacheSavings()
        savings.add(actual: 1, baseline: 10, hasCache: true)
        priced.cacheSavings = savings
        let unmetered = CostUsageDailyReport.Entry(
            date: day,
            inputTokens: nil,
            outputTokens: nil,
            totalTokens: nil,
            costUSD: nil,
            modelsUsed: nil,
            modelBreakdowns: nil,
            unmeteredRequestCount: 1)
        let merged = CostUsageDailyReport.merged([
            .init(data: [priced], summary: nil), .init(data: [unmetered], summary: nil),
        ])
        #expect(merged.data.first?.cacheSavings?.isPartial == true)
        let inputs = [priced, unmetered].enumerated().map { index, entry in
            SpendDashboardModel.ProviderInput(
                provider: index == 0 ? .claude : .codex,
                displayName: "Synthetic provider",
                snapshot: .init(
                    sessionTokens: nil,
                    sessionCostUSD: nil,
                    last30DaysTokens: nil,
                    last30DaysCostUSD: nil,
                    daily: [entry],
                    updatedAt: now))
        }
        let model = SpendDashboardModel.build(inputs: inputs, requestedDays: 7, now: now)
        #expect(model.groups.first?.cacheSavings?.isPartial == true)
    }
}

extension CostFeaturesPresentationTests {
    @Test
    func `retained declarations cannot borrow the label of a reused source slot`() throws {
        let accounts = ClaudeSwapAccountProjection.accountSnapshots(from: .init(
            activeAccountNumber: 1, accounts: [.init(
                number: 1,
                email: "demo@example.com",
                organizationUuid: "demo-org",
                isActive: true,
                usageStatus: .unavailable,
                fiveHour: nil,
                sevenDay: nil)]), now: Date())
        let key = try #require(accounts.first?.localCostAccountKey)
        CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            let listed = ClaudeSwapAccountMenuDisplay.costAccountLabel(
                for: key, ordinal: 1, accounts: accounts, hidePersonalInfo: true)
            let unlisted = ClaudeSwapAccountMenuDisplay.costAccountLabel(
                for: "retained-owner", ordinal: 1, accounts: accounts, hidePersonalInfo: true)
            #expect(listed == "Account 1")
            #expect(unlisted == "Unlisted account 1")
            #expect(unlisted != listed)
        }
    }
}
