import CodexBarCore
import Testing
@testable import CodexBar

struct ClaudeSwapMenuPrecedenceTests {
    @Test(arguments: [
        (UsageProvider.claude, 2, false, true),
        (.claude, 1, false, false),
        (.claude, 1, true, true),
        (.claude, 0, true, false),
        (.openai, 2, true, false),
    ])
    func `swap precedence requires Claude and multiple accounts or single account opt in`(
        provider: UsageProvider,
        count: Int,
        showSingle: Bool,
        expected: Bool)
    {
        #expect(ClaudeSwapMenuPrecedence.prefersClaudeSwap(
            provider: provider, accountCount: count, showSingleAccount: showSingle) == expected)
    }
}
