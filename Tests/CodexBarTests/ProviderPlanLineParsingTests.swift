import Testing
@testable import CodexBarCore

struct ProviderPlanLineParsingTests {
    @Test
    func `Claude plan matching does not bridge usage lines`() throws {
        let usageText = """
        Current session
        3% used
        Skills, subagents, plugins, and MCP servers
        Noattributiondatayet·accumulatesasyouuseClaude

        dtoday·wtoweek

        Usagecredits
        Usagecreditsareoff·/usage-creditstoturnthemon
        """

        let identity = try ClaudeStatusProbe.parse(text: usageText)

        #expect(identity.loginMethod == nil)
    }

    @Test
    func `Claude plan matching keeps single line phrases`() throws {
        let identity = try ClaudeStatusProbe.parse(
            text: "Current session\n3% used",
            statusText: "Sonnet 4.6 · Claude Max · you@example.com")

        #expect(identity.loginMethod == "Max")
    }

    @Test
    func `Kiro legacy plan matching does not bridge lines`() throws {
        let output = """
        |
        KIRO FREE
        ████████████████████████████████████████████████████ 25%
        (12.50 of 50 covered in plan), resets on 01/15
        """

        let snapshot = try KiroStatusProbe().parse(output: output)

        #expect(snapshot.planName == "Kiro")
    }

    @Test
    func `Kiro estimated usage plan matching does not bridge lines`() throws {
        let output = """
        Estimated Usage | resets on 2026-06-01 |
        KIRO FREE
        ████████████████████████████████████████████████████ 25%
        (12.50 of 50 covered in plan), resets on 01/15
        """

        let snapshot = try KiroStatusProbe().parse(output: output)

        #expect(snapshot.planName == "Kiro")
    }

    @Test
    func `Kiro labeled plan matching does not bridge lines`() throws {
        let output = """
        Plan:
        Q Developer Pro
        ████████████████████████████████████████████████████ 25%
        (12.50 of 50 covered in plan), resets on 01/15
        """

        let snapshot = try KiroStatusProbe().parse(output: output)

        #expect(snapshot.planName == "Kiro")
    }
}
