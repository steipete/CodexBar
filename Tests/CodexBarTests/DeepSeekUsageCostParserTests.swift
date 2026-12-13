import Foundation
import Testing
@testable import CodexBarCore

struct DeepSeekUsageCostParserTests {
    // Fixtures use date 2026-05-26
    private let fixtureNow = Date(timeIntervalSince1970: 1_779_796_800) // 2026-05-26 12:00:00 UTC
    private let fixtureCalendar: Calendar = {
        var cal = Calendar.current
        cal.timeZone = TimeZone(identifier: "UTC") ?? .current
        return cal
    }()

    // MARK: - Amount Parser Tests

    @Test
    func `amount parser decodes total and days`() throws {
        let json = try Self.payload(
            models: [
                Self.model(usage: [
                    ("PROMPT_CACHE_HIT_TOKEN", "100686720"),
                    ("PROMPT_CACHE_MISS_TOKEN", "1305432"),
                    ("RESPONSE_TOKEN", "656338"),
                    ("REQUEST", "1212"),
                ]),
            ],
            includeDay: true)
        let payload = try DeepSeekUsageCostParser.decodeAmountPayload(data: Data(json.utf8))
        #expect(payload.code == 0)
        #expect(payload.data?.bizCode == 0)
        #expect(payload.data?.bizData?.total?.count == 1)
        #expect(payload.data?.bizData?.total?[0].model == "deepseek-v4-flash")
        #expect(payload.data?.bizData?.days?.count == 1)
        #expect(payload.data?.bizData?.days?[0].date == "2026-05-26")
    }

    @Test
    func `amount parser handles missing biz_data gracefully`() throws {
        let json = """
        {
          "code": 0,
          "msg": "",
          "data": null
        }
        """
        let payload = try DeepSeekUsageCostParser.decodeAmountPayload(data: Data(json.utf8))
        #expect(payload.code == 0)
        #expect(payload.data?.bizData?.total == nil)
        #expect(payload.data?.bizData?.days == nil)
    }

    // MARK: - Cost Parser Tests

    @Test
    func `cost parser decodes total, days, and currency`() throws {
        let json = try Self.payload(
            models: [
                Self.model(usage: [
                    ("PROMPT_CACHE_HIT_TOKEN", "2.0137344000000000"),
                    ("PROMPT_CACHE_MISS_TOKEN", "1.3054320000000000"),
                    ("RESPONSE_TOKEN", "1.3126760000000000"),
                    ("REQUEST", "0"),
                ]),
            ],
            includeDay: true,
            currency: "CNY")
        let payload = try DeepSeekUsageCostParser.decodeCostPayload(data: Data(json.utf8))
        #expect(payload.code == 0)
        #expect(payload.data?.bizCode == 0)
        #expect(payload.data?.bizData?[0].currency == "CNY")
        #expect(payload.data?.bizData?[0].total?.count == 1)
        #expect(payload.data?.bizData?[0].days?.count == 1)
        #expect(payload.data?.bizData?[0].days?[0].date == "2026-05-26")
    }

    @Test
    func `cost parser handles empty biz_data`() throws {
        let json = """
        {
          "code": 0,
          "msg": "",
          "data": {
            "biz_code": 0,
            "biz_msg": "",
            "biz_data": []
          }
        }
        """
        let payload = try DeepSeekUsageCostParser.decodeCostPayload(data: Data(json.utf8))
        #expect(payload.code == 0)
        #expect(payload.data?.bizData?.isEmpty == true)
    }

    // MARK: - String Parsing Tests

    @Test
    func `string token parsing works`() throws {
        let json = try Self.payload(
            models: [
                Self.model(usage: [
                    ("PROMPT_CACHE_HIT_TOKEN", "100686720"),
                    ("RESPONSE_TOKEN", "656338"),
                ]),
            ],
            includeDay: false)
        let payload = try DeepSeekUsageCostParser.decodeAmountPayload(data: Data(json.utf8))
        #expect(payload.data?.bizData?.total?[0].usage?[0].type == "PROMPT_CACHE_HIT_TOKEN")
        #expect(payload.data?.bizData?.total?[0].usage?[0].amount == "100686720")
    }

    @Test
    func `decimal cost parsing works`() throws {
        let json = try Self.payload(
            models: [
                Self.model(usage: [
                    ("PROMPT_CACHE_HIT_TOKEN", "2.0137344000000000"),
                ]),
            ],
            includeDay: false,
            currency: "CNY")
        let payload = try DeepSeekUsageCostParser.decodeCostPayload(data: Data(json.utf8))
        #expect(payload.data?.bizData?[0].total?[0].usage?[0].amount == "2.0137344000000000")
    }

    // MARK: - Aggregation Tests

    @Test
    func `aggregation computes today token totals`() throws {
        let amountJSON = try Self.payload(
            models: [
                Self.model(usage: [
                    ("PROMPT_CACHE_HIT_TOKEN", "100686720"),
                    ("PROMPT_CACHE_MISS_TOKEN", "1305432"),
                    ("RESPONSE_TOKEN", "656338"),
                    ("REQUEST", "1212"),
                ]),
            ],
            includeDay: true)

        let costJSON = try Self.payload(
            models: [
                Self.model(usage: [
                    ("PROMPT_CACHE_HIT_TOKEN", "2.0137344000000000"),
                    ("PROMPT_CACHE_MISS_TOKEN", "1.3054320000000000"),
                    ("RESPONSE_TOKEN", "1.3126760000000000"),
                    ("REQUEST", "0"),
                ]),
            ],
            includeDay: true,
            currency: "CNY")

        let summary = try DeepSeekUsageCostParser.parse(
            amountData: Data(amountJSON.utf8),
            costData: Data(costJSON.utf8),
            now: self.fixtureNow,
            calendar: self.fixtureCalendar)

        // Today is 2026-05-26 per the test data
        #expect(summary.todayTokens == 102_648_490) // 100_686_720 + 1_305_432 + 656_338
        #expect(summary.requestCount == 1212)
        #expect(summary.currency == "CNY")
    }

    @Test
    func `aggregation uses injected now and calendar for today bucket`() throws {
        let amountJSON = try Self.payload(
            models: [
                Self.model(usage: [
                    ("PROMPT_CACHE_HIT_TOKEN", "100"),
                    ("REQUEST", "1"),
                ]),
            ],
            includeDay: true)
        let costJSON = try Self.payload(
            models: [
            ],
            includeDay: false,
            currency: "CNY")

        var nextMonthUTC = Calendar(identifier: .gregorian)
        nextMonthUTC.timeZone = TimeZone(identifier: "UTC") ?? .current
        let injectedNow = try #require(nextMonthUTC.date(from: DateComponents(year: 2026, month: 6, day: 1, hour: 12)))

        let summary = try DeepSeekUsageCostParser.parse(
            amountData: Data(amountJSON.utf8),
            costData: Data(costJSON.utf8),
            now: injectedNow,
            calendar: nextMonthUTC)

        #expect(summary.todayTokens == 0)
        #expect(summary.currentMonthTokens == 0)
    }

    @Test
    func `aggregation computes today cost totals`() throws {
        let amountJSON = try Self.payload(
            models: [
                Self.model(usage: [
                    ("PROMPT_CACHE_HIT_TOKEN", "100686720"),
                    ("RESPONSE_TOKEN", "656338"),
                ]),
            ],
            includeDay: true)

        let costJSON = try Self.payload(
            models: [
                Self.model(usage: [
                    ("PROMPT_CACHE_HIT_TOKEN", "2.0137344000000000"),
                    ("RESPONSE_TOKEN", "1.3126760000000000"),
                ]),
            ],
            includeDay: true,
            currency: "CNY")

        let summary = try DeepSeekUsageCostParser.parse(
            amountData: Data(amountJSON.utf8),
            costData: Data(costJSON.utf8),
            now: self.fixtureNow,
            calendar: self.fixtureCalendar)

        #expect(abs((summary.todayCost ?? 0) - 3.3264104) < 0.0001)
        #expect(summary.currentMonthCost != nil)
    }

    @Test
    func `aggregation computes model and category breakdown`() throws {
        let amountJSON = try Self.payload(
            models: [
                Self.model(usage: [
                    ("PROMPT_CACHE_HIT_TOKEN", "100686720"),
                    ("PROMPT_CACHE_MISS_TOKEN", "1305432"),
                    ("RESPONSE_TOKEN", "656338"),
                ]),
            ],
            includeDay: false)

        let costJSON = try Self.payload(
            models: [
                Self.model(usage: [
                    ("PROMPT_CACHE_HIT_TOKEN", "2.0137344000000000"),
                    ("PROMPT_CACHE_MISS_TOKEN", "1.3054320000000000"),
                    ("RESPONSE_TOKEN", "1.3126760000000000"),
                ]),
            ],
            includeDay: false,
            currency: "CNY")

        let summary = try DeepSeekUsageCostParser.parse(
            amountData: Data(amountJSON.utf8),
            costData: Data(costJSON.utf8),
            now: self.fixtureNow,
            calendar: self.fixtureCalendar)

        #expect(summary.topModel == "deepseek-v4-flash")
        #expect(summary.categoryBreakdown.count == 3)

        let cacheHit = summary.categoryBreakdown.first { $0.category == DeepSeekUsageCategory.promptCacheHitToken }
        #expect(cacheHit?.tokens == 100_686_720)
        #expect(abs((cacheHit?.cost ?? 0) - 2.0137344) < 0.0001)

        let cacheMiss = summary.categoryBreakdown.first { $0.category == DeepSeekUsageCategory.promptCacheMissToken }
        #expect(cacheMiss?.tokens == 1_305_432)
        #expect(abs((cacheMiss?.cost ?? 0) - 1.305432) < 0.0001)

        let response = summary.categoryBreakdown.first { $0.category == DeepSeekUsageCategory.responseToken }
        #expect(response?.tokens == 656_338)
        #expect(abs((response?.cost ?? 0) - 1.312676) < 0.0001)
    }

    // MARK: - Unknown Types Handling

    @Test
    func `unknown usage types are ignored safely`() throws {
        let amountJSON = try Self.payload(
            models: [
                Self.model(usage: [
                    ("PROMPT_CACHE_HIT_TOKEN", "100"),
                    ("UNKNOWN_TYPE", "999"),
                    ("RESPONSE_TOKEN", "200"),
                ]),
            ],
            includeDay: false)

        let costJSON = try Self.payload(
            models: [
                Self.model(usage: [
                    ("PROMPT_CACHE_HIT_TOKEN", "1.0"),
                    ("UNKNOWN_TYPE", "99.0"),
                    ("RESPONSE_TOKEN", "2.0"),
                ]),
            ],
            includeDay: false,
            currency: "CNY")

        let summary = try DeepSeekUsageCostParser.parse(
            amountData: Data(amountJSON.utf8),
            costData: Data(costJSON.utf8),
            now: self.fixtureNow,
            calendar: self.fixtureCalendar)

        // Unknown type should be ignored - only known categories with non-zero tokens appear in breakdown
        // todayTokens comes from daily data which is empty in this test, so it's 0
        #expect(summary.todayTokens == 0)
        #expect(summary.categoryBreakdown.count == 3) // Always 3 categories, even if some have 0 tokens
    }

    // MARK: - Error Handling

    @Test
    func `missing fields fails closed`() throws {
        let amountJSON = """
        {
          "code": 0,
          "msg": "",
          "data": null
        }
        """

        let costJSON = try Self.payload(
            models: [
            ],
            includeDay: false,
            currency: "CNY")

        #expect {
            _ = try DeepSeekUsageCostParser.parse(
                amountData: Data(amountJSON.utf8),
                costData: Data(costJSON.utf8),
                now: self.fixtureNow,
                calendar: self.fixtureCalendar)
        } throws: { error in
            guard case DeepSeekUsageError.parseFailed = error else { return false }
            return true
        }
    }

    @Test
    func `non-zero biz_code fails closed`() throws {
        let amountJSON = """
        {
          "code": 0,
          "msg": "",
          "data": {
            "biz_code": 1001,
            "biz_msg": "some error",
            "biz_data": {
              "total": [],
              "days": []
            }
          }
        }
        """

        let costJSON = try Self.payload(
            models: [
            ],
            includeDay: false,
            currency: "CNY")

        #expect {
            _ = try DeepSeekUsageCostParser.parse(
                amountData: Data(amountJSON.utf8),
                costData: Data(costJSON.utf8))
        } throws: { error in
            guard case DeepSeekUsageError.apiError = error else { return false }
            return true
        }
    }

    @Test
    func `invalid JSON fails closed`() {
        #expect {
            _ = try DeepSeekUsageCostParser.parse(
                amountData: Data("not json".utf8),
                costData: Data("{}".utf8))
        } throws: { error in
            guard case DeepSeekUsageError.parseFailed = error else { return false }
            return true
        }
    }

    // MARK: - Edge Cases

    @Test
    func `empty days array works`() throws {
        let amountJSON = try Self.payload(
            models: [
            ],
            includeDay: false)

        let costJSON = try Self.payload(
            models: [
            ],
            includeDay: false,
            currency: "CNY")

        let summary = try DeepSeekUsageCostParser.parse(
            amountData: Data(amountJSON.utf8),
            costData: Data(costJSON.utf8),
            now: self.fixtureNow,
            calendar: self.fixtureCalendar)

        #expect(summary.todayTokens == 0)
        #expect(summary.currentMonthTokens == 0)
        #expect(summary.todayCost == nil)
        #expect(summary.currentMonthCost == nil)
        #expect(summary.daily.isEmpty)
    }

    @Test
    func `multiple models works`() throws {
        let amountJSON = try Self.payload(
            models: [
                Self.model(usage: [
                    ("PROMPT_CACHE_HIT_TOKEN", "100"),
                    ("RESPONSE_TOKEN", "50"),
                ]),
                Self.model(usage: [
                    ("PROMPT_CACHE_HIT_TOKEN", "200"),
                    ("RESPONSE_TOKEN", "100"),
                ], name: "deepseek-chat"),
            ],
            includeDay: true)

        let costJSON = try Self.payload(
            models: [
                Self.model(usage: [
                    ("PROMPT_CACHE_HIT_TOKEN", "1.0"),
                    ("RESPONSE_TOKEN", "0.5"),
                ]),
                Self.model(usage: [
                    ("PROMPT_CACHE_HIT_TOKEN", "2.0"),
                    ("RESPONSE_TOKEN", "1.0"),
                ], name: "deepseek-chat"),
            ],
            includeDay: false,
            currency: "CNY")

        let summary = try DeepSeekUsageCostParser.parse(
            amountData: Data(amountJSON.utf8),
            costData: Data(costJSON.utf8),
            now: self.fixtureNow,
            calendar: self.fixtureCalendar)

        #expect(summary.topModel == "deepseek-chat") // 300 tokens vs 150 tokens
        #expect(summary.todayTokens == 450) // 150 + 300
    }
}

extension DeepSeekUsageCostParserTests {
    @Test
    func `by-key totals retain empty days and combine repeated model buckets`() throws {
        let day = Int(self.fixtureNow.timeIntervalSince1970)
        let amount = Data("""
        {"data":{"biz_data":{"series":[
          {"model":"example-z","buckets":[
            {"time":\(day - 172_800),"usage":{"UNKNOWN":42}},
            {"time":\(day - 86400),"usage":{"REQUEST":3}},
            {"time":\(day),"usage":{"RESPONSE_TOKEN":4}}]},
          {"model":"example-a","buckets":[
            {"time":\(day),"usage":{"RESPONSE_TOKEN":1}},
            {"time":\(day),"usage":{"PROMPT_CACHE_HIT_TOKEN":3}}]}
        ]}}}
        """.utf8)
        let summary = try DeepSeekUsageCostParser.parseByAPIKey(
            amountData: amount,
            costData: Data(#"{"data":{"biz_data":{"data":[]}}}"#.utf8),
            now: self.fixtureNow,
            calendar: self.fixtureCalendar)
        #expect(summary.daily.map(\.totalTokens) == [0, 0, 8])
        #expect(summary.daily.map(\.requestCount) == [0, 3, 0])
        #expect(summary.topModel == "example-a")
        #expect(summary.categoryBreakdown.map(\.tokens) == [3, 0, 5])
    }

    @Test(arguments: [true, false])
    func `by-api-key series fold into daily totals`(stringKey: Bool) throws {
        let day = Int(self.fixtureNow.timeIntervalSince1970)
        let amountJSON = """
        {
          "code": 0,
          "data": {
            "biz_data": {
              "series": [{
                "api_key": \(stringKey ? "\"key-1\"" : "{\"name\":\"main\",\"tracking_id\":\"key-1\"}"),
                "model": "deepseek-chat",
                "buckets": [{
                  "time": \(day),
                  "usage": {
                    "PROMPT_CACHE_HIT_TOKEN": "100",
                    "PROMPT_CACHE_MISS_TOKEN": 50,
                    "RESPONSE_TOKEN": 25,
                    "REQUEST": 8675,
                    "FUNCTION_CALL": 13
                  }
                }]
              }],
              "function_series": [{
                "model": "server-tool-search",
                "buckets": [
                  {"time": \(day - 86400), "usage": {"FUNCTION_CALL": 2}},
                  {"time": \(day), "usage": {"FUNCTION_CALL": "3", "REQUEST": 3}},
                  {"time": \(day - 30 * 86400), "usage": {"FUNCTION_CALL": 20}}
                ]
              }]
            }
          }
        }
        """
        let costJSON = """
        {
          "code": 0,
          "data": {
            "biz_data": {
              "data": [{
                "currency": "CNY",
                "series": [{
                  "api_key": \(stringKey ? "\"key-1\"" : "{\"name\":\"main\",\"tracking_id\":\"key-1\"}"),
                  "model": "deepseek-chat",
                  "buckets": [{"time": \(day), "cost": "0.12"}]
                }]
              }]
            }
          }
        }
        """
        let summary = try DeepSeekUsageCostParser.parseByAPIKey(
            amountData: Data(amountJSON.utf8),
            costData: Data(costJSON.utf8),
            now: self.fixtureNow,
            calendar: self.fixtureCalendar)
        #expect(summary.todayTokens == 175)
        #expect(summary.todayCost == 0.12)
        #expect(summary.requestCount == 8678)
        #expect(summary.currentMonthRequestCount == 8680)
        #expect(summary.currentMonthTokens == 175)
        #expect(summary.currentMonthCost == 0.12)
        #expect(summary.apiKeyCount == 1)
        #expect(summary.topModel == "deepseek-chat")
        #expect(summary.daily.count == 2)
        #expect(summary.daily.first?.requestCount == 2)
        #expect(summary.daily.last?.totalTokens == 175)
        #expect(summary.daily.last?.requestCount == 8678)
        #expect(summary.daily.last?.cost == 0.12)
        #expect(summary.period == .last30Days)
    }

    @Test
    func `by-api-key payload without function series keeps model request counts`() throws {
        let day = Int(self.fixtureNow.timeIntervalSince1970)
        let amount = Data("""
        {"data":{"biz_data":{"series":[{"model":"deepseek-chat","buckets":[
        {"time":\(day),"usage":{"REQUEST":7,"RESPONSE_TOKEN":11}}]}]}}}
        """.utf8)
        let cost = Data("""
        {"data":{"biz_data":{"data":[]}}}
        """.utf8)
        let summary = try DeepSeekUsageCostParser.parseByAPIKey(
            amountData: amount, costData: cost, now: self.fixtureNow, calendar: self.fixtureCalendar)
        #expect(summary.requestCount == 7)
        #expect(summary.currentMonthRequestCount == 7)
        #expect(summary.currentMonthTokens == 11)
        #expect(summary.daily.count == 1)
    }

    @Test
    func `by-api-key nested error code is rejected`() {
        let json = """
        {"code": 0, "data": {"biz_code": 40002, "biz_data": null}}
        """
        #expect(throws: DeepSeekUsageError.self) {
            try DeepSeekUsageCostParser.parseByAPIKey(
                amountData: Data(json.utf8),
                costData: Data(json.utf8),
                now: self.fixtureNow,
                calendar: self.fixtureCalendar)
        }
    }

    @Test
    func `by-api-key missing biz_data is rejected`() {
        let json = """
        {"code": 0, "data": {"biz_code": 0}}
        """
        #expect(throws: DeepSeekUsageError.self) {
            try DeepSeekUsageCostParser.parseByAPIKey(
                amountData: Data(json.utf8),
                costData: Data(json.utf8),
                now: self.fixtureNow,
                calendar: self.fixtureCalendar)
        }
    }

    @Test
    func `by-api-key cost keeps a single currency`() throws {
        let day = Int(self.fixtureNow.timeIntervalSince1970)
        let amountJSON = """
        {"code": 0, "data": {"biz_code": 0, "biz_data": {"series": []}}}
        """
        let costJSON = """
        {
          "code": 0,
          "data": {
            "biz_code": 0,
            "biz_data": {
              "data": [
                {"currency": "CNY", "series": [{"buckets": [{"time": \(day), "cost": "7"}]}]},
                {"currency": "USD", "series": [{"buckets": [{"time": \(day), "cost": "1"}]}]}
              ]
            }
          }
        }
        """
        let summary = try DeepSeekUsageCostParser.parseByAPIKey(
            amountData: Data(amountJSON.utf8),
            costData: Data(costJSON.utf8),
            now: self.fixtureNow,
            calendar: self.fixtureCalendar)
        #expect(summary.currency == "USD")
        #expect(summary.todayCost == 1)
    }

    private static func model(
        usage: [(String, String)],
        name: String = "deepseek-v4-flash") -> [String: Any]
    {
        ["model": name, "usage": usage.map { ["type": $0.0, "amount": $0.1] }]
    }

    private static func payload(
        models: [[String: Any]],
        includeDay: Bool,
        currency: String? = nil) throws -> String
    {
        var data: [String: Any] = [
            "total": models,
            "days": includeDay ? [["date": "2026-05-26", "data": models]] : [],
        ]
        if let currency { data["currency"] = currency }
        let businessData: Any = currency == nil ? data : [data]
        let envelope: [String: Any] = [
            "code": 0, "msg": "",
            "data": ["biz_code": 0, "biz_msg": "", "biz_data": businessData],
        ]
        return try #require(String(data: JSONSerialization.data(withJSONObject: envelope), encoding: .utf8))
    }
}

struct DeepSeekUsageCostParserAuthorizationTests {
    private static let emptyCostJSON = """
    {
      "code": 0,
      "msg": "",
      "data": {
        "biz_code": 0,
        "biz_msg": "",
        "biz_data": []
      }
    }
    """

    @Test
    func `invalid platform token code requests a new web session`() {
        let amountJSON = """
        {
          "code": 40003,
          "msg": "Authorization Failed (invalid token)",
          "data": null
        }
        """
        let costJSON = """
        {
          "code": 0,
          "msg": "",
          "data": {
            "biz_code": 0,
            "biz_msg": "",
            "biz_data": []
          }
        }
        """

        #expect {
            _ = try DeepSeekUsageCostParser.parse(
                amountData: Data(amountJSON.utf8),
                costData: Data(costJSON.utf8))
        } throws: { error in
            error as? DeepSeekUsageError == .invalidPlatformToken
        }
    }

    @Test
    func `nested invalid platform token code requests a new web session`() {
        let amountJSON = """
        {
          "code": 0,
          "msg": "",
          "data": {
            "biz_code": 40002,
            "biz_msg": "Authorization Failed",
            "biz_data": null
          }
        }
        """
        let costJSON = """
        {
          "code": 0,
          "msg": "",
          "data": {
            "biz_code": 0,
            "biz_msg": "",
            "biz_data": []
          }
        }
        """

        #expect {
            _ = try DeepSeekUsageCostParser.parse(
                amountData: Data(amountJSON.utf8),
                costData: Data(costJSON.utf8))
        } throws: { error in
            error as? DeepSeekUsageError == .invalidPlatformToken
        }
    }

    @Test
    func `top level authentication error survives an unexpected data shape`() {
        let amountJSON = """
        {
          "code": 40003,
          "msg": "Authorization Failed",
          "data": "unexpected"
        }
        """

        #expect {
            _ = try DeepSeekUsageCostParser.parse(
                amountData: Data(amountJSON.utf8),
                costData: Data(Self.emptyCostJSON.utf8))
        } throws: { error in
            error as? DeepSeekUsageError == .invalidPlatformToken
        }
    }

    @Test
    func `nested authentication error survives an unexpected biz data shape`() {
        let amountJSON = """
        {
          "code": 0,
          "msg": "",
          "data": {
            "biz_code": 40002,
            "biz_msg": "Authorization Failed",
            "biz_data": "unexpected"
          }
        }
        """

        #expect {
            _ = try DeepSeekUsageCostParser.parse(
                amountData: Data(amountJSON.utf8),
                costData: Data(Self.emptyCostJSON.utf8))
        } throws: { error in
            error as? DeepSeekUsageError == .invalidPlatformToken
        }
    }

    @Test
    func `successful malformed payload reports its decoding path`() {
        let amountJSON = """
        {
          "code": 0,
          "msg": "",
          "data": {
            "biz_code": 0,
            "biz_msg": "",
            "biz_data": {
              "total": "unexpected",
              "days": []
            }
          }
        }
        """

        #expect {
            _ = try DeepSeekUsageCostParser.parse(
                amountData: Data(amountJSON.utf8),
                costData: Data(Self.emptyCostJSON.utf8))
        } throws: { error in
            guard case let DeepSeekUsageError.parseFailed(message) = error else { return false }
            return message.contains("total") && message.contains("typeMismatch")
        }
    }
}
