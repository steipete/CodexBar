import CodexBarCore
import Foundation
import Testing

@Suite(.serialized)
struct UsageFormatterLinuxTests {
    @Test
    func `rate-window formatting uses the standalone English fallback`() {
        UsageFormatter.clearLocalizationProvider()
        UsageFormatter.clearLocaleProvider()

        #expect(UsageFormatter.usageLine(remaining: 25, used: 75, showUsed: false) == "25% left")
        #expect(UsageFormatter.usageLine(remaining: 25, used: 75, showUsed: true) == "75% used")
        #expect(UsageFormatter.usageLine(remaining: 0.75, used: 99.25, showUsed: false) == "<1% left")
    }

    @Test
    func `absolute reset lines use weekday within six days and month-day at seven days`() throws {
        UsageFormatter.clearLocalizationProvider()
        UsageFormatter.clearLocaleProvider()

        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_797_465_600))
        let now = try #require(calendar.date(byAdding: .hour, value: 12, to: startOfToday))
        let threeDays = try #require(calendar.date(byAdding: .day, value: 3, to: now))
        let sevenDaysRaw = try #require(calendar.date(byAdding: .day, value: 7, to: startOfToday))
        let sevenDays = calendar.startOfDay(for: sevenDaysRaw)

        let nearWindow = RateWindow(usedPercent: 40, windowMinutes: 10080, resetsAt: threeDays, resetDescription: nil)
        let farWindow = RateWindow(usedPercent: 40, windowMinutes: 10080, resetsAt: sevenDays, resetDescription: nil)

        let locale = Locale(identifier: "en_US_POSIX")
        let nearLine = try #require(UsageFormatter.resetLine(for: nearWindow, style: .absolute, now: now))
        let farLine = try #require(UsageFormatter.resetLine(for: farWindow, style: .absolute, now: now))

        #expect(nearLine ==
            "Resets \(threeDays.formatted(.dateTime.weekday(.abbreviated).hour().minute().locale(locale)))")
        #expect(farLine ==
            "Resets \(sevenDays.formatted(.dateTime.month(.abbreviated).day().hour().minute().locale(locale)))")
    }
}
