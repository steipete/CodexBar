import CodexBarCore
import Foundation
import Testing
@testable import CodexBarCLI

struct CLIUnificationGoldenTests {
    private static let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test
    func `brief cards format only the first visible metric`() {
        let input = CLICardBuildInput(
            provider: .codex,
            snapshot: Self.snapshot(
                primary: Self.window(used: 25, minutes: 300),
                secondary: Self.window(used: 75, minutes: 10080)),
            credits: nil,
            source: "fixture",
            status: nil,
            notes: ["hidden note"],
            useColor: false,
            resetStyle: .countdown,
            weeklyWorkDays: nil,
            now: Self.now)
        let full = CLICardsRenderer.makeCard(input)
        let brief = CLICardsRenderer.makeCard(input, layout: .brief)
        #expect(full.metrics.count > 1)
        #expect(brief.metrics.count == 1)
        #expect(brief.infoLines.isEmpty)
        #expect(CLICardsBriefRenderer.makeRows(cards: [brief]) == CLICardsBriefRenderer.makeRows(cards: [full]))
    }

    @Test
    func `brief table preserves narrow borders and active account clipping byte for byte`() {
        let row = CLICardsBriefRow(
            providerName: "Kiro",
            sourceLabel: "cli",
            planBadge: nil,
            accountLabel: "Work",
            isActive: true,
            accountProblem: nil,
            metricLabel: "Session",
            usedPercent: 50,
            resetLabel: "2h",
            resetAt: nil)
        let output = CLICardsBriefRenderer.render(
            rows: [row], failures: [], terminalWidth: 46, useColor: false, now: Self.now)
        let expected = """
        codexbar • AI Usage & Limits
        Next reset: Kiro in 2h

        ┌──────────┬──────────────────────┬──────────┐
        │ Provider │ Usage                │    Reset │
        ├──────────┼──────────────────────┼──────────┤
        │ [active] │ 50% ████████░░░░░░░░ │       2h │
        └──────────┴──────────────────────┴──────────┘
        """
        #expect(output.utf8.elementsEqual(expected.utf8))
    }

    @Test
    func `missing and placeholder primary windows preserve fallback and note output`() {
        let placeholder = RateWindow(
            usedPercent: 0,
            windowMinutes: 300,
            resetsAt: nil,
            resetDescription: nil,
            isSyntheticPlaceholder: true)
        let context = RenderContext(
            header: "fixture",
            status: nil,
            useColor: false,
            resetStyle: .countdown,
            notes: ["  fixture note \n", " \t "])
        for primary in [nil, placeholder] {
            let snapshot = UsageSnapshot(
                primary: primary,
                secondary: Self.window(used: 20, minutes: nil),
                tertiary: Self.window(used: 30, minutes: nil),
                providerCost: ProviderCostSnapshot(
                    used: 2,
                    limit: 10,
                    currencyCode: "Quota",
                    period: "Monthly",
                    updatedAt: Self.now),
                updatedAt: Self.now)
            let text = CLIRenderer.renderText(
                provider: .codex,
                snapshot: snapshot,
                credits: nil,
                context: context,
                now: Self.now)
            #expect(text == """
            == fixture ==
            Quota: 2.0 / 10.0
            Weekly: 80% left [=========---]
            Note: fixture note
            """)
            let extras = CLIRenderer.collectCardExtraLines(
                provider: .codex,
                snapshot: snapshot,
                context: context)
            #expect(extras == (primary == nil ? ["Quota: 2.0 / 10.0"] : []))
        }
        let info = CLIRenderer.collectCardInfoLines(
            provider: .codex,
            snapshot: Self.snapshot(),
            credits: CreditsSnapshot(remaining: 42, events: [], updatedAt: Self.now),
            notes: context.notes,
            useColor: false,
            now: Self.now)
        #expect(info == ["Credits: 42 left", "Note: fixture note"])
    }

    @Test
    func `affected provider text output golden`() {
        let output = Self.textFixtures.map { fixture in
            CLIRenderer.renderText(
                provider: fixture.provider,
                snapshot: fixture.snapshot,
                credits: nil,
                context: RenderContext(
                    header: fixture.provider.rawValue,
                    status: nil,
                    useColor: false,
                    resetStyle: .countdown),
                now: Self.now)
        }.joined(separator: "\n---\n")

        let expected = """
        == factory ==
        5-hour: 90% left [==========--]
        Weekly: 80% left [=========---]
        Monthly: 70% left [========----]
        ---
        == grok ==
        Credits: 89% left [==========--]
        ---
        == sub2api ==
        Daily quota: 87% left [==========--]
        Weekly quota: 86% left [==========--]
        ---
        == amp ==
        Other usage: 85% left [==========--]
        Orb usage: 84% left [==========--]
        ---
        == kilo ==
        Credits: 83% left [=========---]
        Renews after top-up
        Plan: Kilo Pass
        Activity: Auto top-up: enabled
        ---
        == qoder ==
        Credits: 82% left [=========---]
        500 weighted tokens
        ---
        == clawrouter ==
        ---
        == devin ==
        Extra usage: $25.00
        ---
        == claude ==
        Extra usage balance: $40.00
        ---
        == xai ==
        ---
        == codex ==
        Session: 95% left [===========-]
        Pace: 15% in reserve | Expected 20% used | Lasts until reset
        Resets in 4h
        Weekly: 75% left [=========---]
        Pace: 4% in reserve | Expected 29% used | Lasts until reset
        Resets in 5d
        ---
        == claude ==
        Session: 60% left [=======-----]
        Pace: 20% in deficit | Expected 20% used | Projected empty in 1h 30m
        Resets in 4h
        Weekly: 50% left [======------]
        Pace: 21% in deficit | Expected 29% used | Runs out in 2d
        Resets in 5d
        ---
        == opencode ==
        Weekly: 70% left [========----]
        Pace: On pace | Expected 29% used | Runs out in 4d 16h
        Resets in 5d
        ---
        == ollama ==
        Session: 90% left [==========--]
        Resets in 4h
        Weekly: 80% left [=========---]
        Pace: 9% in reserve | Expected 29% used | Lasts until reset
        Resets in 5d
        ---
        == kimi ==
        7-day usage: 70% left [========----]
        Pace: 13% in reserve | Expected 43% used | Lasts until reset
        Resets in 4d
        5-hour usage: 90% left [==========--]
        Pace: 10% in reserve | Expected 20% used | Lasts until reset
        Resets in 4h
        ---
        == notion ==
        Rolling: 80% left [=========---]
        Pace: 3% in deficit | Expected 17% used | Projected empty in 4h
        Resets in 5h
        """
        #expect(output == expected)
    }

    @Test
    func `long token counts use the space next to the cards`() {
        let detail = "Total tokens this billing period: 123,456,789"
        let card = CLICardModel(
            provider: .codex,
            title: "Codex",
            sourceLabel: "cli",
            infoLines: [detail],
            metrics: [],
            extraLines: [],
            statusLine: nil)
        let short = CLICardModel(
            provider: .claude,
            title: "Claude",
            sourceLabel: "api",
            infoLines: ["Tokens: 123"],
            metrics: [],
            extraLines: [],
            statusLine: nil)
        for width in [80, 120, 200] {
            let output = CLICardsRenderer.render(
                cards: [card, short], failures: [], terminalWidth: width, useColor: false)
            let lines = output.split(separator: "\n")
            #expect(lines.allSatisfy { $0.count <= width })
            let expected = width == 80
                ? "│ Total tokens this billing period: … │  │ Tokens:                         123 │"
                : "│ Total tokens this billing period: 123,456,789 │  │ Tokens:                                   123 │"
            #expect(lines.contains(Substring(expected)))
        }
    }

    @Test
    func `affected provider cards output golden`() {
        let output = Self.cardFixtures.map { fixture in
            let card = CLICardsRenderer.makeCard(CLICardBuildInput(
                provider: fixture.provider,
                snapshot: fixture.snapshot,
                credits: nil,
                source: "fixture",
                status: nil,
                notes: [],
                useColor: false,
                resetStyle: .countdown,
                weeklyWorkDays: nil,
                now: Self.now))
            return CLICardsRenderer.render(
                cards: [card],
                failures: [],
                terminalWidth: 42,
                useColor: false)
        }.joined(separator: "\n---\n")

        let expected = """
        ╭────────────────────────────────────────╮
        │ Droid [fixture]                        │
        │ ────────────────────────────────────── │
        │ 5-hour                        90% left │
        │ [ ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━     ] │
        │                                        │
        │ Weekly                        80% left │
        │ [ ━━━━━━━━━━━━━━━━━━━━━━━━━━━        ] │
        │                                        │
        │ Monthly                       70% left │
        │ [ ━━━━━━━━━━━━━━━━━━━━━━━            ] │
        ╰────────────────────────────────────────╯
        ---
        ╭────────────────────────────────────────╮
        │ Grok [fixture]                         │
        │ ────────────────────────────────────── │
        │ Credits                       89% left │
        │ [ ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━     ] │
        ╰────────────────────────────────────────╯
        ---
        ╭────────────────────────────────────────╮
        │ sub2api [fixture]                      │
        │ ────────────────────────────────────── │
        │ Daily quota                   87% left │
        │ [ ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━      ] │
        │                                        │
        │ Weekly quota                  86% left │
        │ [ ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━      ] │
        ╰────────────────────────────────────────╯
        ---
        ╭────────────────────────────────────────╮
        │ Amp [fixture]                          │
        │ ────────────────────────────────────── │
        │ Other usage                   85% left │
        │ [ ━━━━━━━━━━━━━━━━━━━━━━━━━━━━       ] │
        │                                        │
        │ Orb usage                     84% left │
        │ [ ━━━━━━━━━━━━━━━━━━━━━━━━━━━━       ] │
        ╰────────────────────────────────────────╯
        ---
        ╭────────────────────────────────────────╮
        │ Kilo [fixture]          PLAN Kilo Pass │
        │ ────────────────────────────────────── │
        │ Credits                       83% left │
        │ [ ━━━━━━━━━━━━━━━━━━━━━━━━━━━━       ] │
        │ Renews after top-up                    │
        │ Activity:         Auto top-up: enabled │
        ╰────────────────────────────────────────╯
        ---
        ╭────────────────────────────────────────╮
        │ Qoder [fixture]                        │
        │ ────────────────────────────────────── │
        │ Credits                       82% left │
        │ [ ━━━━━━━━━━━━━━━━━━━━━━━━━━━        ] │
        │ 500 weighted tokens                    │
        ╰────────────────────────────────────────╯
        """
        #expect(output == expected)
    }

    // swiftlint:disable function_body_length
    @Test
    func `affected provider JSON output golden`() throws {
        let payloads = Self.paceFixtures.map { fixture in
            ProviderPayload(
                provider: fixture.provider,
                account: nil,
                version: nil,
                source: "fixture",
                status: nil,
                usage: fixture.snapshot,
                credits: nil,
                antigravityPlanInfo: nil,
                openaiDashboard: nil,
                error: nil,
                pace: CLIRenderer.providerPacePayload(
                    provider: fixture.provider,
                    snapshot: fixture.snapshot,
                    now: Self.now))
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payloads)
        let output = try #require(String(data: data, encoding: .utf8))

        let expected = """
        [
          {
            "pace" : {
              "primary" : {
                "deltaPercent" : -15,
                "expectedUsedPercent" : 20,
                "stage" : "farBehind",
                "summary" : "15% in reserve | Expected 20% used | Lasts until reset",
                "willLastToReset" : true
              },
              "secondary" : {
                "deltaPercent" : -4,
                "expectedUsedPercent" : 29,
                "stage" : "slightlyBehind",
                "summary" : "4% in reserve | Expected 29% used | Lasts until reset",
                "willLastToReset" : true
              }
            },
            "provider" : "codex",
            "rateWindowLabels" : {
              "primary" : "Session",
              "secondary" : "Weekly"
            },
            "source" : "fixture",
            "usage" : {
              "primary" : {
                "resetsAt" : 1700014400,
                "usedPercent" : 5,
                "windowMinutes" : 300
              },
              "secondary" : {
                "resetsAt" : 1700432000,
                "usedPercent" : 25,
                "windowMinutes" : 10080
              },
              "tertiary" : null,
              "updatedAt" : 1700000000
            }
          },
          {
            "pace" : {
              "primary" : {
                "deltaPercent" : 20,
                "etaSeconds" : 5400,
                "expectedUsedPercent" : 20,
                "stage" : "farAhead",
                "summary" : "20% in deficit | Expected 20% used | Projected empty in 1h 30m",
                "willLastToReset" : false
              },
              "secondary" : {
                "deltaPercent" : 21,
                "etaSeconds" : 172800,
                "expectedUsedPercent" : 29,
                "stage" : "farAhead",
                "summary" : "21% in deficit | Expected 29% used | Runs out in 2d",
                "willLastToReset" : false
              }
            },
            "provider" : "claude",
            "rateWindowLabels" : {
              "primary" : "Session",
              "secondary" : "Weekly"
            },
            "source" : "fixture",
            "usage" : {
              "primary" : {
                "resetsAt" : 1700014400,
                "usedPercent" : 40,
                "windowMinutes" : 300
              },
              "secondary" : {
                "resetsAt" : 1700432000,
                "usedPercent" : 50,
                "windowMinutes" : 10080
              },
              "tertiary" : null,
              "updatedAt" : 1700000000
            }
          },
          {
            "pace" : {
              "secondary" : {
                "deltaPercent" : 1,
                "etaSeconds" : 403200,
                "expectedUsedPercent" : 29,
                "stage" : "onTrack",
                "summary" : "On pace | Expected 29% used | Runs out in 4d 16h",
                "willLastToReset" : false
              }
            },
            "provider" : "opencode",
            "rateWindowLabels" : {
              "secondary" : "Weekly"
            },
            "source" : "fixture",
            "usage" : {
              "primary" : null,
              "secondary" : {
                "resetsAt" : 1700432000,
                "usedPercent" : 30,
                "windowMinutes" : 10080
              },
              "tertiary" : null,
              "updatedAt" : 1700000000
            }
          },
          {
            "pace" : {
              "secondary" : {
                "deltaPercent" : -9,
                "expectedUsedPercent" : 29,
                "stage" : "behind",
                "summary" : "9% in reserve | Expected 29% used | Lasts until reset",
                "willLastToReset" : true
              }
            },
            "provider" : "ollama",
            "rateWindowLabels" : {
              "primary" : "Session",
              "secondary" : "Weekly"
            },
            "source" : "fixture",
            "usage" : {
              "primary" : {
                "resetsAt" : 1700014400,
                "usedPercent" : 10
              },
              "secondary" : {
                "resetsAt" : 1700432000,
                "usedPercent" : 20,
                "windowMinutes" : 10080
              },
              "tertiary" : null,
              "updatedAt" : 1700000000
            }
          },
          {
            "pace" : {
              "primary" : {
                "deltaPercent" : -13,
                "expectedUsedPercent" : 43,
                "stage" : "farBehind",
                "summary" : "13% in reserve | Expected 43% used | Lasts until reset",
                "willLastToReset" : true
              },
              "secondary" : {
                "deltaPercent" : -10,
                "expectedUsedPercent" : 20,
                "stage" : "behind",
                "summary" : "10% in reserve | Expected 20% used | Lasts until reset",
                "willLastToReset" : true
              }
            },
            "provider" : "kimi",
            "rateWindowLabels" : {
              "primary" : "7-day usage",
              "secondary" : "5-hour usage"
            },
            "source" : "fixture",
            "usage" : {
              "primary" : {
                "resetsAt" : 1700345600,
                "usedPercent" : 30,
                "windowMinutes" : 10080
              },
              "secondary" : {
                "resetsAt" : 1700014400,
                "usedPercent" : 10,
                "windowMinutes" : 300
              },
              "tertiary" : null,
              "updatedAt" : 1700000000
            }
          },
          {
            "pace" : {
              "primary" : {
                "deltaPercent" : 3,
                "etaSeconds" : 14400,
                "expectedUsedPercent" : 17,
                "stage" : "slightlyAhead",
                "summary" : "3% in deficit | Expected 17% used | Projected empty in 4h",
                "willLastToReset" : false
              }
            },
            "provider" : "notion",
            "rateWindowLabels" : {
              "primary" : "Rolling"
            },
            "source" : "fixture",
            "usage" : {
              "primary" : {
                "resetsAt" : 1700018000,
                "usedPercent" : 20,
                "windowMinutes" : 360
              },
              "secondary" : null,
              "tertiary" : null,
              "updatedAt" : 1700000000
            }
          }
        ]
        """
        #expect(output == expected)
    }

    // swiftlint:enable function_body_length

    private struct Fixture {
        let provider: UsageProvider
        let snapshot: UsageSnapshot
    }

    private static var textFixtures: [Fixture] {
        [
            Fixture(provider: .factory, snapshot: snapshot(
                primary: window(used: 10, minutes: 300),
                secondary: window(used: 20, minutes: 10080),
                tertiary: window(used: 30, minutes: 43200))),
            Fixture(provider: .grok, snapshot: snapshot(
                primary: window(used: 11, minutes: 120))),
            Fixture(provider: .sub2api, snapshot: snapshot(
                primary: window(used: 13, minutes: 1440),
                secondary: window(used: 14, minutes: 10080))),
            Fixture(provider: .amp, snapshot: snapshot(
                primary: window(used: 15, minutes: 43200),
                secondary: window(used: 16, minutes: 43200))),
            Fixture(provider: .kilo, snapshot: snapshot(
                primary: RateWindow(
                    usedPercent: 17,
                    windowMinutes: nil,
                    resetsAt: nil,
                    resetDescription: "Renews after top-up"),
                loginMethod: "Kilo Pass · Auto top-up: enabled")),
            Fixture(provider: .qoder, snapshot: snapshot(
                primary: RateWindow(
                    usedPercent: 18,
                    windowMinutes: nil,
                    resetsAt: nil,
                    resetDescription: "500 weighted tokens"))),
            Fixture(provider: .clawrouter, snapshot: costSnapshot(
                used: 1,
                limit: 10,
                period: "Monthly")),
            Fixture(provider: .devin, snapshot: costSnapshot(
                used: 25,
                limit: 0,
                period: "Extra usage balance")),
            Fixture(provider: .claude, snapshot: costSnapshot(
                used: 0,
                limit: 0,
                period: "Extra usage",
                balance: 40)),
            Fixture(provider: .xai, snapshot: costSnapshot(
                used: 30,
                limit: 0,
                period: "Prepaid credits")),
        ] + paceFixtures
    }

    private static var cardFixtures: [Fixture] {
        Array(textFixtures.prefix(6))
    }

    private static var paceFixtures: [Fixture] {
        [
            Fixture(provider: .codex, snapshot: snapshot(
                primary: window(used: 5, minutes: 300, resetAfter: 4 * 60 * 60),
                secondary: window(used: 25, minutes: 10080, resetAfter: 5 * 24 * 60 * 60))),
            Fixture(provider: .claude, snapshot: snapshot(
                primary: window(used: 40, minutes: 300, resetAfter: 4 * 60 * 60),
                secondary: window(used: 50, minutes: 10080, resetAfter: 5 * 24 * 60 * 60))),
            Fixture(provider: .opencode, snapshot: snapshot(
                secondary: window(used: 30, minutes: 10080, resetAfter: 5 * 24 * 60 * 60))),
            Fixture(provider: .ollama, snapshot: snapshot(
                primary: window(used: 10, minutes: nil, resetAfter: 4 * 60 * 60),
                secondary: window(used: 20, minutes: 10080, resetAfter: 5 * 24 * 60 * 60))),
            Fixture(provider: .kimi, snapshot: snapshot(
                primary: window(
                    used: 30,
                    minutes: KimiProviderDescriptor.weeklyWindowMinutes,
                    resetAfter: 4 * 24 * 60 * 60),
                secondary: window(
                    used: 10,
                    minutes: KimiProviderDescriptor.sessionWindowMinutes,
                    resetAfter: 4 * 60 * 60))),
            Fixture(provider: .notion, snapshot: snapshot(
                primary: window(
                    used: 20,
                    minutes: NotionProviderDescriptor.rollingWindowMaxMinutes,
                    resetAfter: 5 * 60 * 60))),
        ]
    }

    private static func window(used: Double, minutes: Int?, resetAfter: TimeInterval? = nil) -> RateWindow {
        RateWindow(
            usedPercent: used,
            windowMinutes: minutes,
            resetsAt: resetAfter.map { Self.now.addingTimeInterval($0) },
            resetDescription: nil)
    }

    private static func snapshot(
        primary: RateWindow? = nil,
        secondary: RateWindow? = nil,
        tertiary: RateWindow? = nil,
        loginMethod: String? = nil) -> UsageSnapshot
    {
        UsageSnapshot(
            primary: primary,
            secondary: secondary,
            tertiary: tertiary,
            updatedAt: self.now,
            identity: loginMethod.map {
                ProviderIdentitySnapshot(
                    providerID: .kilo,
                    accountEmail: nil,
                    accountOrganization: nil,
                    loginMethod: $0)
            })
    }

    private static func costSnapshot(
        used: Double,
        limit: Double,
        period: String,
        balance: Double? = nil) -> UsageSnapshot
    {
        UsageSnapshot(
            primary: nil,
            secondary: nil,
            providerCost: ProviderCostSnapshot(
                used: used,
                limit: limit,
                currencyCode: "USD",
                period: period,
                balance: balance,
                updatedAt: self.now),
            updatedAt: self.now)
    }
}
