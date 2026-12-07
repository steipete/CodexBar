import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

struct KiroMenuBarDisplayTests {
    @Test
    func `positive credit fractions count before detail formatting`() {
        let snapshot = KiroUsageSnapshot(
            planName: "KIRO FREE",
            creditsUsed: 49.996,
            creditsTotal: 50,
            creditsPercent: 99.992,
            bonusCreditsUsed: nil,
            bonusCreditsTotal: nil,
            bonusExpiryDays: nil,
            overagesStatus: "Enabled",
            overageCreditsUsed: 2.5,
            resetsAt: nil,
            updatedAt: Date()).toUsageSnapshot()

        #expect(snapshot.detailRow(label: "Credits left")?.value == "0")
        #expect(StatusItemController.kiroDisplayText(snapshot: snapshot, mode: .creditsLeft, showUsed: false) == "1")
        #expect(StatusItemController.kiroDisplayText(
            snapshot: snapshot,
            mode: .overageCreditsWhenExhausted,
            showUsed: false) == "1")
    }

    @Test
    func `older snapshots use the credit text for rounding`() throws {
        let snapshot = try UsageSnapshot(
            primary: nil,
            secondary: nil,
            details: [ProviderDetailSection(title: "Usage", rows: [
                .init(label: "Credits left", value: "357.32"),
                .init(label: "Credits total", value: "1000"),
            ])],
            updatedAt: Date())

        #expect(StatusItemController.kiroDisplayText(snapshot: snapshot, mode: .automatic, showUsed: false) == "358")
        #expect(snapshot.detailRow(label: "Credits left")?.value == "357.32")
    }
}
