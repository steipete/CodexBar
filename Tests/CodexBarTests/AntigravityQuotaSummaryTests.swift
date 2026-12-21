import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct AntigravityQuotaSummaryTests {
    @MainActor
    @Test
    func `semantic cadences resolve parsed quotas independently of family representatives`() throws {
        let json = antigravityQuotaSummaryJSON(
            geminiSession: 0.86,
            geminiWeekly: 0.55,
            claudeSession: 1,
            claudeWeekly: 1)
        let usage = try AntigravityStatusProbe.parseQuotaSummaryResponse(Data(json.utf8)).toUsageSnapshot()
        let rows = try #require(usage.extraRateWindows)

        #expect(rows.map { $0.window.remainingPercent.rounded() } == [86, 55, 100, 100])
        #expect(rows.map(\.usageKnown) == [true, true, true, true])
        #expect(usage.primary == rows[1].window)
        #expect(usage.secondary == rows[2].window)

        let windows = MenuBarLayoutSemanticWindowResolver.windows(provider: .antigravity, snapshot: usage)
        #expect(windows.session == rows[0].window)
        #expect(windows.weekly == rows[1].window)

        let data = MenuBarLayoutRenderData(
            provider: .antigravity,
            iconKey: "antigravity",
            providerName: nil,
            accountLabel: nil,
            laneLabels: MenuBarLayoutLaneLabels(provider: .antigravity, snapshot: usage),
            primary: MenuBarLayoutRenderWindow(usage.primary),
            secondary: MenuBarLayoutRenderWindow(usage.secondary),
            tertiary: MenuBarLayoutRenderWindow(usage.tertiary),
            session: MenuBarLayoutRenderWindow(windows.session),
            weekly: MenuBarLayoutRenderWindow(windows.weekly),
            scopedWeekly: nil,
            scopedWeeklyTitle: nil,
            automatic: nil,
            automaticText: nil,
            sessionPace: nil,
            weeklyPace: nil,
            automaticPace: nil,
            runsOut: nil,
            balance: nil,
            costToday: nil,
            cost30d: nil,
            metrics: .unavailable)
        let rendered = MenuBarLayoutRenderer().render(
            layout: MenuBarLayout(lines: [[.percent(window: .session), .separatorDot, .percent(window: .weekly)]]),
            data: data,
            icon: nil,
            options: MenuBarLayoutRenderOptions(
                size: .regular,
                highContrast: false,
                showUsed: false,
                conditionals: [],
                appearanceName: "antigravity-proof",
                isDebugApp: false,
                now: Date(timeIntervalSince1970: 1_782_000_000)))

        #expect(rendered.attributedTitle.string == "5h 86%\u{2009}·\u{2009}W 55%")
        #expect(rendered.accessibilityLabel == "\(L("%@ %@", L("Session"), "86%")), \(L("%@ %@", L("Weekly"), "55%"))")
    }

    @Test(arguments: ["3p", "third-party"])
    func `semantic cadences follow Gemini when both families tie`(claudeBucketPrefix: String) throws {
        let json = antigravityQuotaSummaryJSON(geminiSession: 1, geminiWeekly: 1, claudeSession: 1, claudeWeekly: 1)
            .replacingOccurrences(of: "\"3p-", with: "\"\(claudeBucketPrefix)-")
        let usage = try AntigravityStatusProbe.parseQuotaSummaryResponse(Data(json.utf8)).toUsageSnapshot()
        let rows = try #require(usage.extraRateWindows)

        let windows = MenuBarLayoutSemanticWindowResolver.windows(provider: .antigravity, snapshot: usage)

        #expect(windows.session?.resetsAt == rows[0].window.resetsAt)
        #expect(windows.weekly?.resetsAt == rows[1].window.resetsAt)
    }

    @Test
    func `more consumed third party quotas still own the semantic cadences`() throws {
        let json = antigravityQuotaSummaryJSON(geminiSession: 1, geminiWeekly: 1, claudeSession: 0.5, claudeWeekly: 0.4)
        let usage = try AntigravityStatusProbe.parseQuotaSummaryResponse(Data(json.utf8)).toUsageSnapshot()
        let rows = try #require(usage.extraRateWindows)
        let windows = MenuBarLayoutSemanticWindowResolver.windows(provider: .antigravity, snapshot: usage)

        #expect(windows.session == rows[2].window)
        #expect(windows.weekly == rows[3].window)
    }

    @Test
    func `parses quota summary response into two model groups with session before weekly windows`() throws {
        let snapshot = try AntigravityStatusProbe.parseQuotaSummaryResponse(
            Data(antigravityQuotaSummaryJSON().utf8))

        #expect(snapshot.modelQuotas.isEmpty)
        let usage = try snapshot.toUsageSnapshot()
        let windows = try #require(usage.extraRateWindows)

        #expect(windows.map(\.id) == [
            "antigravity-quota-summary-gemini-5h",
            "antigravity-quota-summary-gemini-weekly",
            "antigravity-quota-summary-3p-5h",
            "antigravity-quota-summary-3p-weekly",
        ])
        #expect(windows.map(\.title) == [
            "Gemini 5-hour",
            "Gemini weekly",
            "Claude/GPT 5-hour",
            "Claude/GPT weekly",
        ])
        #expect(windows.map(\.window.windowMinutes) == [300, 10080, 300, 10080])
        #expect(windows.map { $0.window.remainingPercent.rounded() } == [91, 82, 73, 64])
        #expect(windows.map(\.usageKnown) == [true, true, true, true])

        let expectedDates = [
            ISO8601DateFormatter().date(from: "2026-06-15T11:39:34Z"),
            ISO8601DateFormatter().date(from: "2026-06-19T08:45:39Z"),
            ISO8601DateFormatter().date(from: "2026-06-15T12:52:10Z"),
            ISO8601DateFormatter().date(from: "2026-06-20T00:39:54Z"),
        ]
        #expect(windows.map(\.window.resetsAt) == expectedDates)

        #expect(usage.primary?.remainingPercent.rounded() == 82)
        #expect(usage.secondary?.remainingPercent.rounded() == 64)
        #expect(usage.tertiary == nil)
    }

    @Test
    func `parses quota summary oneof remaining value shape`() throws {
        let json = """
        {
          "groups": [
            {
              "displayName": "Gemini Models",
              "buckets": [
                {
                  "bucketId": "gemini-weekly",
                  "displayName": "Weekly Limit",
                  "remaining": { "case": "remainingFraction", "value": 0.5 }
                }
              ]
            }
          ]
        }
        """

        let snapshot = try AntigravityStatusProbe.parseQuotaSummaryResponse(Data(json.utf8))
        let usage = try snapshot.toUsageSnapshot()

        #expect(usage.extraRateWindows?.first?.window.remainingPercent == 50)
    }

    @Test(arguments: ["session", "5h", "5-hour", "five hour", "five-hour"])
    func `normalizes supported session cadence aliases without rewriting bucket IDs`(alias: String) throws {
        let bucketID = "gemini-\(alias)"
        let json = """
        {
          "groups": [
            {
              "displayName": "Gemini Models",
              "buckets": [
                {
                  "bucketId": "\(bucketID)",
                  "displayName": "\(alias)",
                  "remaining": { "remainingFraction": 0.75 }
                }
              ]
            }
          ]
        }
        """

        let snapshot = try AntigravityStatusProbe.parseQuotaSummaryResponse(Data(json.utf8))
        let window = try #require(snapshot.toUsageSnapshot().extraRateWindows?.first)

        #expect(window.id == "antigravity-quota-summary-\(bucketID)")
        #expect(window.title == "Gemini 5-hour")
        #expect(window.window.windowMinutes == 300)
        #expect(window.window.remainingPercent == 75)
    }

    @Test
    func `recognizes underscore cadence without rewriting bucket ID`() throws {
        let json = """
        {
          "groups": [
            {
              "displayName": "Gemini Models",
              "buckets": [
                {
                  "bucketId": "gemini_session",
                  "displayName": "Gemini",
                  "remaining": { "remainingFraction": 0.75 }
                }
              ]
            }
          ]
        }
        """

        let snapshot = try AntigravityStatusProbe.parseQuotaSummaryResponse(Data(json.utf8))
        let window = try #require(snapshot.toUsageSnapshot().extraRateWindows?.first)

        #expect(window.id == "antigravity-quota-summary-gemini_session")
        #expect(window.title == "Gemini 5-hour")
        #expect(window.window.windowMinutes == 300)
    }

    @Test
    func `recognizes prefixed cadence before limit suffix`() throws {
        let json = """
        {
          "groups": [
            {
              "displayName": "Gemini Models",
              "buckets": [
                {
                  "bucketId": "gemini-5h limit",
                  "displayName": "Gemini quota",
                  "remaining": { "remainingFraction": 0.75 }
                }
              ]
            }
          ]
        }
        """

        let snapshot = try AntigravityStatusProbe.parseQuotaSummaryResponse(Data(json.utf8))
        let window = try #require(snapshot.toUsageSnapshot().extraRateWindows?.first)

        #expect(window.id == "antigravity-quota-summary-gemini-5h limit")
        #expect(window.title == "Gemini 5-hour")
        #expect(window.window.windowMinutes == 300)
    }

    @Test
    func `does not classify cadence aliases embedded inside unrelated words`() throws {
        let json = """
        {
          "groups": [
            {
              "displayName": "Gemini Models",
              "buckets": [
                {
                  "bucketId": "gemini-session-history",
                  "displayName": "Session History",
                  "remaining": { "remainingFraction": 0.75 }
                }
              ]
            }
          ]
        }
        """

        let snapshot = try AntigravityStatusProbe.parseQuotaSummaryResponse(Data(json.utf8))
        let window = try #require(snapshot.toUsageSnapshot().extraRateWindows?.first)

        #expect(window.title == "Gemini Session History")
        #expect(window.window.windowMinutes == nil)
    }

    @Test
    func `labels third party group as Claude when group description lists only Claude models`() throws {
        let json = antigravityQuotaSummaryJSON()
            .replacingOccurrences(
                of: "Models within this group: Claude Opus, Claude Sonnet, GPT-OSS",
                with: "Models within this group: Claude Opus 5.5, Claude Sonnet 5.5")
        let usage = try AntigravityStatusProbe.parseQuotaSummaryResponse(Data(json.utf8)).toUsageSnapshot()
        let windows = try #require(usage.extraRateWindows)

        #expect(windows.map(\.id) == [
            "antigravity-quota-summary-gemini-5h",
            "antigravity-quota-summary-gemini-weekly",
            "antigravity-quota-summary-3p-5h",
            "antigravity-quota-summary-3p-weekly",
        ])
        #expect(windows.map(\.title) == [
            "Gemini 5-hour",
            "Gemini weekly",
            "Claude 5-hour",
            "Claude weekly",
        ])
        #expect(AntigravityQuotaFamilyVisibility.knownFamily(
            windowID: windows[2].id,
            title: windows[2].title) == .claudeGPT)
        let descriptor = AntigravityProviderDescriptor.descriptor
        let labels = descriptor.presentation.rateWindowLabels(metadata: descriptor.metadata, snapshot: usage)
        #expect(labels.primary == "Gemini Models")
        #expect(labels.secondary == "Claude")
    }

    @Test
    func `labels third party group from display name when description omits model list`() throws {
        let json = """
        {"groups":[{"displayName":"Claude models","buckets":[{"bucketId":"3p-5h","remainingFraction":0.8}]}]}
        """
        let usage = try AntigravityStatusProbe.parseCLIUsageReport(Data(json.utf8)).toUsageSnapshot()
        #expect(usage.extraRateWindows?.first?.title == "Claude 5-hour")
        #expect(AntigravityStatusSnapshot.singleThirdPartyLabel(in: usage) == "Claude")
    }

    @Test
    func `only explicit and unambiguous model lists narrow a shared group`() throws {
        let descriptor = AntigravityProviderDescriptor.descriptor
        func labels(_ description: String) throws -> [String] {
            let json = antigravityQuotaSummaryJSON().replacingOccurrences(
                of: "Models within this group: Claude Opus, Claude Sonnet, GPT-OSS", with: description)
            let usage = try AntigravityStatusProbe.parseQuotaSummaryResponse(Data(json.utf8)).toUsageSnapshot()
            let labels = descriptor.presentation.rateWindowLabels(metadata: descriptor.metadata, snapshot: usage)
            return try [#require(usage.extraRateWindows?.last?.title), labels.secondary]
        }
        let mixed = ["Claude/GPT weekly", "Claude and GPT"]
        #expect(try labels("Usage example: Claude Opus") == mixed)
        #expect(try labels("Models within this group: Claude Sonnet, Fictional Fable") == mixed)
        #expect(try labels("Models within this group: Claude Opus, GPT-OSS") == mixed)
        #expect(try labels("Models within this group: GPT-OSS") == ["GPT weekly", "GPT"])
    }
}

func antigravityQuotaSummaryJSON(
    geminiSession: Double = 0.91,
    geminiWeekly: Double = 0.82,
    claudeSession: Double = 0.73,
    claudeWeekly: Double = 0.64) -> String
{
    """
    {
      "response": {
        "description": "Within each group, models share a weekly limit and a 5-hour limit.",
        "groups": [
          {
            "displayName": "Gemini Models",
            "description": "Models within this group: Gemini Flash, Gemini Pro",
            "buckets": [
              {
                "bucketId": "gemini-weekly",
                "displayName": "Weekly Limit",
                "remaining": { "remainingFraction": \(geminiWeekly) },
                "description": "You have used some of your weekly limit, it will fully refresh in 5 days, 11 hours.",
                "resetTime": "2026-06-19T08:45:39Z"
              },
              {
                "bucketId": "gemini-5h",
                "displayName": "Five Hour Limit",
                "remaining": { "remainingFraction": \(geminiSession) },
                "description": "You have used some of your 5-hour limit, it will fully refresh in 4 hours.",
                "resetTime": "2026-06-15T11:39:34Z"
              }
            ]
          },
          {
            "displayName": "Claude and GPT models",
            "description": "Models within this group: Claude Opus, Claude Sonnet, GPT-OSS",
            "buckets": [
              {
                "bucketId": "3p-weekly",
                "displayName": "Weekly Limit",
                "remaining": { "remainingFraction": \(claudeWeekly) },
                "description": "You have used some of your weekly limit, it will fully refresh in 6 days, 22 hours.",
                "resetTime": "2026-06-20T00:39:54Z"
              },
              {
                "bucketId": "3p-5h",
                "displayName": "Five Hour Limit",
                "remaining": { "remainingFraction": \(claudeSession) },
                "description": "You have used some of your 5-hour limit, it will fully refresh in 3 hours, 38 minutes.",
                "resetTime": "2026-06-15T12:52:10Z"
              }
            ]
          }
        ]
      }
    }
    """
}
