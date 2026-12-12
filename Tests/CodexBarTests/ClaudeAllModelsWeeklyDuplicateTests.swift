import CodexBarCore
import Foundation
import Testing

struct ClaudeAllModelsWeeklyDuplicateTests {
    @Test(arguments: [
        (
            "garbled all-models copy does not duplicate the weekly row",
            """
            Settings:  Status   Config   Usage  (tab to cycle)

             Current session
             ▌                                                  0% used
             Resets 1:10pm (Asia/Seoul)

             Current week (all models)
             █████████████████████████████████▌                66% used
             Resets Jul 24 at 2pm (Asia/Seoul)

             Current week (all modls)
             █████████████████████████████████▌                67% used
             Resets Jul 24 at 1:59pm (Asia/Seoul)

             Current week (Fable)
             ████████████████████████████████████              71% used
             Resets Jul 24 at 2pm (Asia/Seoul)
            """,
            (34, ["Fable only"], false)),
        (
            "exact all-models row wins over an earlier garbled duplicate",
            """
            Settings:  Status   Config   Usage  (tab to cycle)

             Current session
             ▌                                                  0% used
             Resets 1:10pm (Asia/Seoul)

             Current week (all modls)
             █████████████████████████████████▌                67% used
             Resets Jul 24 at 1:59pm (Asia/Seoul)

             Current week (all models)
             █████████████████████████████████▌                66% used
             Resets Jul 24 at 2pm (Asia/Seoul)
            """,
            (34, [], true)),
        (
            "garbled all-models line still populates the weekly limit",
            """
            Settings:  Status   Config   Usage  (tab to cycle)

             Current session
             ▌                                                  0% used
             Resets 1:10pm (Asia/Seoul)

             Current week (all modls)
             █████████████████████████████████▌                66% used
             Resets Jul 24 at 2pm (Asia/Seoul)

             Current week (Fable)
             ████████████████████████████████████              71% used
             Resets Jul 24 at 2pm (Asia/Seoul)
            """,
            (34, ["Fable only"], true)),
        (
            "single-character insertion is treated as all-models",
            """
             Current session
             ▌                                                  0% used
             Resets 1:10pm (Asia/Seoul)

             Current week (all modelss)
             █████████████████████████████████▌                66% used
             Resets Jul 24 at 2pm (Asia/Seoul)

             Current week (Fable)
             ████████████████████████████████████              71% used
             Resets Jul 24 at 2pm (Asia/Seoul)
            """,
            (34, ["Fable only"], false)),
        (
            "genuine scoped model is preserved and leaves the weekly limit unset",
            """
             Current session
             ▌                                                  0% used
             Resets 1:10pm (Asia/Seoul)

             Current week (Haiku)
             █▌                                                 10% used
             Resets Jul 24 at 2pm (Asia/Seoul)
            """,
            (nil, ["Haiku only"], false)),
        (
            "heavier corruption stays a visible scoped row",
            """
             Current session
             ▌                                                  0% used
             Resets 1:10pm (Asia/Seoul)

             Current week (almdls)
             █████████████████████████████████▌                66% used
             Resets Jul 24 at 2pm (Asia/Seoul)
            """,
            (nil, ["almdls only"], false)),
    ] as [(String, String, (Int?, [String], Bool))])
    func `weekly aggregate matching preserves exact rows and scoped corruption boundaries`(
        scenario: String,
        text: String,
        expected: (weekly: Int?, titles: [String], checksReset: Bool)) throws
    {
        let snapshot = try ClaudeStatusProbe.parse(text: text)
        #expect(snapshot.weeklyPercentLeft == expected.weekly, "\(scenario)")
        #expect(snapshot.extraRateWindows.map(\.title) == expected.titles, "\(scenario)")
        if expected.checksReset {
            #expect(snapshot.secondaryResetDescription == "Resets Jul 24 at 2pm (Asia/Seoul)")
        }
    }
}
