import AppKit
import Foundation
import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

struct TokenPlanMonthlyWindowTests {
    private static let now = Date(timeIntervalSince1970: 1_790_000_000)
    private static let monthly = #"{"per1MonthPercentage":0.25,"per1MonthResetTime":1791043200000}"#

    @Test(arguments: [false, true])
    func `CLI accepts flat and embedded monthly usage`(embedded: Bool) throws {
        let payload = embedded ? #"{"data":{"DataV2":{"data":{"data":\#(Self.monthly)}}}}"# : Self.monthly
        let usage = try AlibabaTokenPlanCLIUsageParser.parse(Data(payload.utf8), now: Self.now).toUsageSnapshot()
        #expect(usage.primary?.usedPercent == 25)
        #expect(usage.primary?.windowMinutes == 43200)
        #expect(usage.primary?.resetsAt == Date(timeIntervalSince1970: 1_791_043_200))
        #expect(usage.primary?.resetDescription == nil)
        #expect(usage.secondary == nil)
        #expect(usage.tertiary == nil)
        #expect(usage.updatedAt == Self.now)
    }

    @MainActor
    @Test
    func `active packs show remaining balance and nearest expiry outside the monthly reset`() throws {
        let summary = #"""
        {"totalCredits":20000,"remainingCredits":18766,"activeCount":2,"nearestExpireTime":1791043200000}
        """#
        let data = try JSONSerialization.data(withJSONObject: ["data": ["DataV2": ["data": summary]]])
        var plan = try AlibabaTokenPlanCLIUsageParser.parse(Data(#"{"per1MonthPercentage":1}"#.utf8), now: Self.now)
        plan.addOn = try #require(OneConsoleAddOn(data: data))
        let usage = plan.toUsageSnapshot()
        #expect(usage.primary?.usedPercent == 100)
        let addOn = try #require(usage.extraRateWindows?.first)
        #expect(addOn.id == "addon")
        #expect(addOn.window.usedPercent == 6.17)
        #expect(addOn.window.windowMinutes == nil)
        #expect(addOn.window.resetsAt == nil)
        let model = ProviderMenuCardTestFixture.make(
            provider: .alibabatokenplan,
            metadata: AlibabaTokenPlanProviderDescriptor.descriptor.metadata,
            snapshot: usage,
            usageBarsShowUsed: true,
            now: Self.now)
        let metric = try #require(model.metrics.first { $0.id == "addon" })
        #expect(metric.title == "Add-on credits")
        #expect(metric.detailText == "1,234 / 20,000 credits used")
        #expect(metric.resetText == nil)
        #expect(metric.pacePercent == nil)
        let expiry = Date(timeIntervalSince1970: 1_791_043_200).formatted(
            .dateTime.month(.abbreviated).day().hour().minute().locale(UsageFormatter.currentLocale()))
        #expect(model.providerDetails.first?.rows.first?.secondaryValue == "Next pack expires \(expiry)")
        #expect(MenuBarLayoutBalanceResolver.balance(provider: .alibabatokenplan, snapshot: usage) == "18,766 credits")
        #expect(MenuBarLayoutBalanceResolver.legacyBalance(provider: .alibabatokenplan, snapshot: usage) == nil)
        #expect(MenuBarLayoutBalanceResolver.balance(
            provider: .alibabatokenplan, snapshot: usage, showsOptionalCredits: false) == nil)
        let optional = model.usageItemDescriptors.filter(\.requiresOptionalUsage)
        #expect(optional.map(\.id.rawValue) == ["metric:addon", "detailSection:Add-on balance"])
        let hidden = ProviderMenuCardTestFixture.make(
            provider: .alibabatokenplan,
            metadata: AlibabaTokenPlanProviderDescriptor.descriptor.metadata,
            snapshot: usage,
            showOptionalCreditsAndExtraUsage: false,
            now: Self.now)
        #expect(hidden.metrics.map(\.id) == ["primary"])
        #expect(hidden.providerDetails.isEmpty)
        let text = CLIRenderer.renderText(
            provider: .alibabatokenplan,
            snapshot: usage,
            credits: nil,
            context: RenderContext(header: "Quota", status: nil, useColor: false, resetStyle: .countdown),
            now: Self.now)
        #expect(text.contains("Next pack expires \(expiry)"))
        #expect(!text.contains("Resets"))
    }

    @Test
    func `monthly usage retains rolling windows`() throws {
        let usage = try AlibabaTokenPlanCLIUsageParser.parse(Data(#"""
        {"per5HourPercentage":0.1,"per1WeekPercentage":0.2,"per1MonthPercentage":0.3}
        """#.utf8), now: Self.now).toUsageSnapshot()
        #expect(usage.primary?.usedPercent == 10)
        #expect(usage.primary?.windowMinutes == 300)
        #expect(usage.secondary?.usedPercent == 20)
        #expect(usage.secondary?.windowMinutes == 10080)
        #expect(usage.extraRateWindows?.first?.window.usedPercent == 30)
        #expect(usage.extraRateWindows?.first?.window.windowMinutes == 43200)
        #expect(usage.extraRateWindows?.first?.title == "Monthly")
        let metrics = CLIRenderer.collectCardMetrics(
            provider: .alibabatokenplan, snapshot: usage, resetStyle: .countdown, now: Self.now)
        #expect(metrics.last?.label == "Monthly")
        #expect(usage.tertiary == nil)
    }

    @Test(arguments: [false, true])
    func `web monthly quota preserves totals and provider identity`(qwen: Bool) throws {
        let subscription = Data(#"{"data":{"specCode":"standard"}}"#.utf8)
        let quota = Data(#"{"standard":{"monthly":45000}}"#.utf8)
        let usage = try qwen
            ? QwenCloudUsageParser.parse(
                from: Data(Self.monthly.utf8),
                subscriptionData: subscription,
                quotaConfigData: quota,
                now: Self.now).toUsageSnapshot()
            : AlibabaTokenPlanPersonalUsageParser.parse(
                from: Data(Self.monthly.utf8),
                subscriptionData: subscription,
                quotaConfigData: quota,
                now: Self.now).toUsageSnapshot()
        #expect(usage.primary?.usedPercent == 25)
        #expect(usage.primary?.windowMinutes == 43200)
        #expect(usage.primary?.resetDescription == "11,250 / 45,000 credits used")
        #expect(usage.identity?.providerID == (qwen ? .qwencloud : .alibabatokenplan))
        #expect(usage.identity?.loginMethod == "Standard")
    }

    @Test(arguments: ["true", "-0.1", "1.5", #""0.25""#, "null"])
    func `CLI rejects invalid monthly ratios`(ratio: String) {
        #expect(throws: AlibabaTokenPlanCLIUsageError.invalidOutput) {
            try AlibabaTokenPlanCLIUsageParser.parse(Data("{\"per1MonthPercentage\":\(ratio)}".utf8))
        }
    }

    @Test
    func `invalid monthly ratio does not erase a valid weekly window`() throws {
        let usage = try AlibabaTokenPlanCLIUsageParser.parse(Data(#"""
        {"per1WeekPercentage":0.2,"per1MonthPercentage":true,"per1MonthResetTime":1791043200000}
        """#.utf8)).toUsageSnapshot()
        #expect(usage.primary == nil)
        #expect(usage.secondary?.usedPercent == 20)
        #expect(usage.tertiary == nil)
    }

    @Test
    func `shared mapping preserves web coercion and CLI reset validation`() throws {
        let data = Data(#"""
        {"per5HourPercentage":"invalid","per5HourResetTime":1791043200000,"per1WeekPercentage":0.2}
        """#.utf8)
        let web = try AlibabaTokenPlanPersonalUsageParser.parse(
            from: data, subscriptionData: nil, quotaConfigData: nil, now: Self.now)
        let cli = try AlibabaTokenPlanCLIUsageParser.parse(data, now: Self.now)
        #expect(web.fiveHourUsedPercent == nil)
        #expect(web.fiveHourResetsAt == Date(timeIntervalSince1970: 1_791_043_200))
        #expect(cli.fiveHourResetsAt == nil)
        #expect(cli.weeklyUsedPercent == web.weeklyUsedPercent)
    }

    @Test(arguments: [false, true])
    func `Qwen Individual monthly usage parses inside the DataV2 envelope`(wrapped: Bool) throws {
        // Issue #3905's Individual-plan response wraps the usage object in
        // data.DataV2.data as stringified JSON; the reported diagnostic keys
        // (code, data, httpStatusCode, requestId, successResponse at the top
        // and DataV2, api, errorCode, errorMsg, httpStatus, success inside
        // data) are reproduced so this covers the real envelope, not a flat
        // stand-in. The reporter omitted the inner nesting, so both the bare
        // usage object and the documented .data.DataV2.data.data wrapper are
        // exercised.
        let usageJSON = #"{"per1MonthPercentage":8.690073333333334e-7,"per1MonthResetTime":1790611200000}"#
        let innerJSON = wrapped ? #"{"success":true,"data":\#(usageJSON)}"# : usageJSON
        let payload = try JSONSerialization.data(withJSONObject: [
            "code": 0,
            "httpStatusCode": 200,
            "requestId": "req-3905",
            "successResponse": true,
            "data": [
                "DataV2": ["data": innerJSON],
                "api": "zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/usage",
                "errorCode": NSNull(),
                "errorMsg": NSNull(),
                "httpStatus": 200,
                "success": true,
            ],
        ])
        let usage = try QwenCloudUsageFetcher.parseUsageSnapshot(
            from: payload,
            now: Self.now).toUsageSnapshot()
        #expect(abs((usage.primary?.usedPercent ?? 0) - 8.690073333333334e-5) < 1e-10)
        #expect(usage.primary?.windowMinutes == 43200)
        #expect(usage.primary?.resetsAt == Date(timeIntervalSince1970: 1_790_611_200))
        #expect(usage.secondary == nil)
        #expect(usage.tertiary == nil)
        #expect(usage.extraRateWindows == nil)
        #expect(usage.identity?.providerID == .qwencloud)
    }

    @Test
    func `Qwen Individual envelope without usage keeps the reported diagnostic`() throws {
        // Same #3905 envelope with no usage windows inside DataV2.data: the
        // legacy fallback must keep producing the reported "Missing token plan
        // data" diagnostic instead of a generic parse failure.
        let payload = try JSONSerialization.data(withJSONObject: [
            "code": 0,
            "httpStatusCode": 200,
            "requestId": "req-3905",
            "successResponse": true,
            "data": [
                "DataV2": ["data": #"{"success":true,"data":{}}"#],
                "api": "zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/usage",
                "errorCode": NSNull(),
                "errorMsg": NSNull(),
                "httpStatus": 200,
                "success": true,
            ],
        ])
        let expectedError = QwenCloudUsageError.parseFailed(
            "Missing token plan data (topKeys=code,data,httpStatusCode,requestId,successResponse"
                + " dataKeys=DataV2,api,errorCode,errorMsg,httpStatus,success)")
        #expect(throws: expectedError) {
            try QwenCloudUsageFetcher.parseUsageSnapshot(from: payload, now: Self.now)
        }
    }

    @Test(arguments: [false, true])
    @MainActor
    func `menu shows monthly labels and mixed windows`(mixed: Bool) throws {
        let payload = mixed
            ? """
            {"per5HourPercentage":0.25,"per5HourResetTime":1790007200000,"per1WeekPercentage":0.4,
             "per1WeekResetTime":1790260000000,"per1MonthPercentage":0.5}
            """
            : Self.monthly
        let snapshot = try QwenCloudUsageParser.parse(
            from: Data(payload.utf8),
            subscriptionData: Data(#"{"specCode":"pro"}"#.utf8),
            quotaConfigData: Data(#"{"pro":{"fiveHour":1000,"weekly":10000,"monthly":30000}}"#.utf8),
            now: Self.now).toUsageSnapshot()
        let model = ProviderMenuCardTestFixture.make(
            provider: .qwencloud,
            metadata: QwenCloudProviderDescriptor.descriptor.metadata,
            snapshot: snapshot,
            usageBarsShowUsed: true,
            paceVisible: false,
            now: Self.now)
        if let directory = ProcessInfo.processInfo.environment["CODEXBAR_TOKEN_PLAN_PROOF_DIR"] {
            let hosting = NSHostingView(rootView: UsageMenuCardView(model: model, width: 340)
                .padding(16)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, .light))
            hosting.appearance = NSAppearance(named: .aqua)
            let data = try #require(MenuLayoutScreenshotRenderTests.pngDataWithWindow(hosting: hosting))
            let output = URL(fileURLWithPath: directory, isDirectory: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try data.write(to: output.appendingPathComponent(mixed ? "mixed.png" : "monthly.png"))
        }
        let expected = mixed
            ? ["250 / 1,000 credits used", "4,000 / 10,000 credits used", "15,000 / 30,000 credits used"]
            : ["7,500 / 30,000 credits used"]
        #expect(model.metrics.compactMap(\.detailText) == expected)
        #expect(model.metrics.compactMap(\.resetText).count == (mixed ? 2 : 1))
        let text = CLIRenderer.renderText(
            provider: .qwencloud,
            snapshot: snapshot,
            credits: nil,
            context: RenderContext(header: "Quota", status: nil, useColor: false, resetStyle: .countdown),
            now: Self.now)
        for detail in expected {
            #expect(text.contains(detail))
        }
        #expect(!text.contains("Resets 15,000"))
        #expect(model.metrics.map(\.title) == (mixed ? ["5-hour", "Weekly", "Monthly"] : ["Monthly"]))
    }
}
