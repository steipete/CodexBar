import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct KimiDetailValueLanguageTests {
    @Test(arguments: [("en", "8% used"), ("zh-Hans", "已使用 8%")])
    func `the card localizes the canonical value for the app language`(language: String, expected: String) throws {
        let details = try Self.usage(monthlyRatio: 0.08, codeRatio: 0.08).details
        let localized = CodexBarLocalizationOverride.$appLanguage.withValue(language) {
            UsageMenuCardView.Model.localizedProviderDetails(details, provider: .kimi)
        }
        // The section title is localized, so select the row by its stable identifier.
        let row = localized.flatMap(\.rows).first { $0.id == "kimi-monthly-code" }
        #expect(row?.value == expected)
    }

    @Test(arguments: [("en", "12% left"), ("zh-Hans", "12% 剩余")])
    func `gift balance rows localize the left suffix too`(language: String, expected: String) throws {
        let row = try ProviderDetailSection.Row(
            id: "kimi-gift",
            label: "Bonus credits",
            value: "12% left",
            progress: ProviderDetailSection.Row.Progress(used: 0.88, total: 1))
        let section = try ProviderDetailSection(title: "Bonus credits", rows: [row])
        let localized = CodexBarLocalizationOverride.$appLanguage.withValue(language) {
            UsageMenuCardView.Model.localizedProviderDetails([section], provider: .kimi)
        }
        #expect(localized.first?.rows.first?.value == expected)
    }

    @Test
    func `a snapshot that stored localized values still decodes unchanged`() throws {
        // v0.85.0 could persist the previous language inside `value`; no schema changed here, so
        // those payloads must keep decoding and round-tripping rather than be rejected.
        let legacy = """
        {"title":"Total usage","rows":[{"id":"kimi-monthly-code","label":"Kimi Code",
          "value":"已使用 8%","progress":{"used":0.08,"total":1}}]}
        """
        let section = try JSONDecoder().decode(ProviderDetailSection.self, from: Data(legacy.utf8))
        #expect(section.rows.first?.id == "kimi-monthly-code")
        #expect(section.rows.first?.value == "已使用 8%")

        let reencoded = try JSONEncoder().encode(section)
        let roundTrip = try JSONDecoder().decode(ProviderDetailSection.self, from: reencoded)
        #expect(roundTrip == section)
    }

    private static func usage(monthlyRatio: Double, codeRatio: Double) throws -> UsageSnapshot {
        try KimiUsageFetcher.parseCodeAPIUsage(from: Data("""
        {"usages":{
          "limit_month_total":{"used_ratio":\(monthlyRatio)},
          "limit_month_code":{"used_ratio":\(codeRatio)}
        }}
        """.utf8)).toUsageSnapshot()
    }
}

extension UsageFormatterTests {
    private static let translatedProvider: @Sendable (String) -> String = { key in
        switch key {
        case "usage_percent_suffix_used": "已使用"
        case "usage_percent_suffix_left": "剩余"
        case "%.0f%% %@": "%2$@ %1$.0f%%"
        case "<1%% %@": "%1$@ <1%%"
        default: key
        }
    }

    @Test
    func `snapshot detail values stay canonical while a localization provider is installed`() throws {
        UsageFormatter.setLocalizationProvider(Self.translatedProvider)
        defer { UsageFormatter.clearLocalizationProvider() }

        var raw = try KimiUsageFetcher.parseCodeAPIUsage(from: Data("""
        {"usages":{"limit_month_total":{"used_ratio":0.08},"limit_month_code":{"used_ratio":0.08}}}
        """.utf8))
        raw.giftBalances = [.init(
            feature: nil, type: nil, amountUsedRatio: 0.88, kimiCodeUsedRatio: nil, expireTime: nil, displayName: nil)]
        let usage = raw.toUsageSnapshot()
        #expect(usage.details.first { $0.title == "Bonus credits" }?.rows.first?.value == "12% left")
        let rows = try #require(usage.details.first { $0.title == "Total usage" }?.rows)
        #expect(rows.map(\.value) == ["8% used", "0% used"])
    }
}
