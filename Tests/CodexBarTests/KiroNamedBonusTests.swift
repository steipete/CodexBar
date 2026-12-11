import Foundation
import Testing
@testable import CodexBarCore

struct KiroNamedBonusTests {
    @Test
    func `parses kiroween bonus separately from the plan`() throws {
        let output = """
        Estimated Usage | resets on 2027-01-01 | KIRO FREE
        Bonus credits
        kiroween2026: 2505.18/4000 credits used, expires in 26 days
        Credits (0.00 of 50 covered in plan), 0.0%
        Manage your plan at https://app.kiro.dev/account/usage
        """

        let snapshot = try KiroStatusProbe().parse(output: output)
        let usage = snapshot.toUsageSnapshot()
        let bonus = try #require(usage.secondary)
        let rows = try #require(usage.details.first?.rows)
        let remaining = try #require(snapshot.bonusCreditsRemaining)

        #expect(snapshot.creditsUsed == 0)
        #expect(snapshot.creditsTotal == 50)
        #expect(snapshot.bonusCreditsUsed == 2505.18)
        #expect(snapshot.bonusCreditsTotal == 4000)
        #expect(abs(remaining - 1494.82) < 0.001)
        #expect(snapshot.bonusExpiryDays == 26)
        #expect(usage.primary?.usedPercent == 0)
        #expect(abs(bonus.usedPercent - 62.6295) < 0.001)
        #expect(bonus.resetDescription == "expires in 26d")
        #expect(rows.contains { $0.label == "Credits total" && $0.value == "50" })
        #expect(rows.contains {
            $0.label == "Bonus credits left" && $0.value == "1494.82"
                && $0.secondaryValue == "of 4000 · expires in 26d"
        })
    }

    @Test(
        arguments: ["Bonus credits", "Bonus Credits", "bonus credits", "Bonus credits:", "🎁 Bonus Credits:"],
        [" ", "\n    "])
    func `sums grants in the bonus section and uses the soonest expiry`(
        header: String,
        expirySeparator: String) throws
    {
        let output = """
        Estimated Usage | resets on 2027-01-01 | KIRO FREE
        \(header)
        Kiro re:Invent bonus credits: 1,234.5/4,000 credits used,\(expirySeparator)expires in 3 days
        Launch grant: 3.25/20 credits used, expires in 8 days
        Other grant: 1/5 credits used
        Credits (0.00 of 50 covered in plan), 0.0%
        1/100 credits used, expires in 1 day
        Unrelated usage: 10/100 credits used, expires in 1 day
        """

        let snapshot = try KiroStatusProbe().parse(output: output)

        #expect(snapshot.bonusCreditsUsed == 1238.75)
        #expect(snapshot.bonusCreditsTotal == 4025)
        #expect(snapshot.bonusExpiryDays == 3)
    }

    @Test(arguments: ["Bonus credits", "bonus credits", "Kiro re:Invent bonus credits"])
    func `standalone legacy bonus labels preserve named and boxed reports`(label: String) throws {
        let output = """
        | KIRO FREE |
        Credits (0.00 of 50 covered in plan), 0.0%
        ┃ \(label): 5.25/100 credits used, expires in 7 days ┃
        """
        let snapshot = try KiroStatusProbe().parse(output: output)
        #expect(snapshot.bonusCreditsUsed == 5.25)
        #expect(snapshot.bonusCreditsTotal == 100)
        #expect(snapshot.bonusExpiryDays == 7)
    }
}
