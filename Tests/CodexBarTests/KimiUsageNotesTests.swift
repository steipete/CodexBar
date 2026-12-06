import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct KimiUsageNotesTests {
    @Test
    func `code windows without a monthly pool note the unavailable total`() {
        let notes = CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            KimiUsageNotesTestSupport.model(snapshot: KimiUsageNotesTestSupport.snapshot()).usageNotes
        }
        #expect(notes == ["Total usage is unavailable. Sign in to Kimi in a browser or the Desktop app, then refresh."])
    }

    @Test
    func `a reported monthly pool keeps the note out`() {
        let snapshot = KimiUsageNotesTestSupport.snapshot(
            monthly: KimiUsageNotesTestSupport.monthly(used: 100))
        #expect(KimiUsageNotesTestSupport.model(snapshot: snapshot).usageNotes.isEmpty)
    }

    @Test
    func `a missing snapshot yields no notes`() {
        #expect(KimiUsageNotesTestSupport.model(snapshot: nil).usageNotes.isEmpty)
    }

    @Test
    func `the note is translated in every app catalog`() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let resources = root.appendingPathComponent("Sources/CodexBar/Resources")
        let catalogs = try FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "lproj" }
        #expect(catalogs.count == 23)
        for directory in catalogs {
            let source = try String(
                contentsOf: directory.appendingPathComponent("Localizable.strings"),
                encoding: .utf8)
            #expect(source
                .contains(
                    "\"Total usage is unavailable. Sign in to Kimi in a browser or the Desktop app, then refresh.\" ="))
            #expect(source.contains("\"Total usage\" ="))
        }
    }
}

enum KimiUsageNotesTestSupport {
    static let now = Date(timeIntervalSince1970: 1_788_060_000)

    static func snapshot(monthly: NamedRateWindow? = nil) -> UsageSnapshot {
        UsageSnapshot(
            primary: RateWindow(usedPercent: 0, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
            secondary: RateWindow(usedPercent: 0, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            extraRateWindows: monthly.map { [$0] },
            updatedAt: self.now.addingTimeInterval(-300))
    }

    static func monthly(used: Double) -> NamedRateWindow {
        NamedRateWindow(
            id: "kimi-monthly",
            title: "Total usage",
            window: RateWindow(usedPercent: used, windowMinutes: 600, resetsAt: nil, resetDescription: nil))
    }

    static func model(snapshot: UsageSnapshot?) -> UsageMenuCardView.Model {
        UsageMenuCardView.Model.make(.init(
            provider: .kimi,
            metadata: ProviderDescriptorRegistry.descriptor(for: .kimi).metadata,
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
            sourceLabel: nil,
            hidePersonalInfo: true,
            usesLiveSubtitle: false,
            now: self.now))
    }
}
