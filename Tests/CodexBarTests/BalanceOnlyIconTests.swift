import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

struct BalanceOnlyIconTests {
    @Test
    func `real quotas including nonrenewing budgets keep their meter at zero and full`() {
        for used in [0.0, 100.0] {
            let budget = UsageSnapshot(
                primary: RateWindow(
                    usedPercent: used, windowMinutes: nil, resetsAt: nil, resetDescription: "$0 / $10"),
                secondary: nil,
                updatedAt: Date())
            #expect(!IconRemainingResolver.usesNeutralGlyph(provider: .vercel, snapshot: budget))
            #expect(!IconRemainingResolver.usesNeutralGlyph(provider: .codex, snapshot: budget))
            let quota = UsageSnapshot(
                primary: RateWindow(
                    usedPercent: used, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
                secondary: nil,
                updatedAt: Date())
            #expect(!IconRemainingResolver.usesNeutralGlyph(provider: .deepseek, snapshot: quota))
            #expect(StatusItemController.switcherWeeklyMetricPercent(
                for: .deepseek, snapshot: quota, showUsed: false) == 100 - used)
            let allowance = UsageSnapshot(
                primary: RateWindow(
                    usedPercent: used, windowMinutes: nil, resetsAt: nil, resetDescription: nil, quotaLimit: 10),
                secondary: nil,
                updatedAt: Date())
            #expect(!IconRemainingResolver.usesNeutralGlyph(provider: .deepseek, snapshot: allowance))
            #expect(StatusItemController.switcherWeeklyMetricPercent(
                for: .deepseek, snapshot: allowance, showUsed: true) == used)
        }
        #expect(!IconRemainingResolver.usesNeutralGlyph(provider: .deepseek, snapshot: nil))
    }

    @Test
    func `binary balance availability is not a quota percentage`() {
        for provider in [UsageProvider.deepseek, .deepinfra] {
            let style = IconStyle(provider: provider)
            for used in [0.0, 100.0] {
                let snapshot = UsageSnapshot(
                    primary: RateWindow(
                        usedPercent: used, windowMinutes: nil, resetsAt: nil, resetDescription: "$12.00"),
                    secondary: nil,
                    updatedAt: Date())
                #expect(IconRemainingResolver.usesNeutralGlyph(provider: provider, snapshot: snapshot))
                for showUsed in [false, true] {
                    let percents = IconRemainingResolver.resolvedPercents(
                        snapshot: snapshot, style: style, showUsed: showUsed)
                    #expect(percents.primary == nil)
                    #expect(percents.secondary == nil)
                    #expect(StatusItemController.switcherWeeklyMetricPercent(
                        for: provider, snapshot: snapshot, showUsed: showUsed) == nil)
                }
                #expect(snapshot.primary?.usedPercent == used)
                #expect(snapshot.primary?.resetDescription == "$12.00")
            }
        }
    }
}
